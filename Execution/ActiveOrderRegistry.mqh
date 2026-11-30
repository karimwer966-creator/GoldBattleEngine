//+------------------------------------------------------------------+
//| ActiveOrderRegistry.mqh                                          |
//| GoldBattleEngine - Stage F: authoritative active-order registry.  |
//|                                                                  |
//| Two different responsibilities, deliberately separate:            |
//|                                                                  |
//|   CTradeExecutor journal (GBE_EXEC_JOURNAL_CAP = 64)              |
//|     diagnostic history of the last transactions. It MAY be        |
//|     overwritten. It is never the authority for matching a live    |
//|     order, and nothing here depends on it surviving a wrap.       |
//|                                                                  |
//|   CActiveOrderRegistry (GBE_EXEC_REGISTRY_CAP = 128)              |
//|     the authoritative record of every execution intent whose      |
//|     broker outcome is not settled. A slot is reserved BEFORE the   |
//|     gateway is called, and it is never overwritten while it is     |
//|     held: when the registry is full the submission is refused.    |
//|                                                                  |
//| Release rules (no age, no guessing):                              |
//|   - REJECTED / EXPIRED           -> terminal, releasable           |
//|   - FILLED, reconciled volume    -> terminal, releasable           |
//|   - FILLED with deal_overflow    -> NOT releasable (volume unknown)|
//|   - PARTIAL / UNKNOWN            -> never released automatically   |
//|   - PENDING / SENT / ACCEPTED    -> still live, never released     |
//| An entry that is not releasable keeps its capacity. There is no    |
//| automatic age-based eviction, on purpose.                         |
//+------------------------------------------------------------------+
#ifndef GBE_ACTIVE_ORDER_REGISTRY_MQH
#define GBE_ACTIVE_ORDER_REGISTRY_MQH

#include "ExecTypes.mqh"

#define GBE_EXEC_REGISTRY_CAP  128   // > GBE_EXEC_JOURNAL_CAP by design

// One reserved execution intent. The order ticket is the broker identity of
// the order this intent produced; the deal tickets are the broker identities of
// the fills already applied to it. They are never mixed.
struct ActiveOrder
{
   bool                used;             // slot holds a reservation
   ulong               seq;              // unique per reservation, never reused
   ulong               txn_id;           // Transaction.id this entry tracks (0 = not linked yet)
   int                 jslot;            // journal mirror slot (-1 = none)
   ulong               identity;         // decision identity of the intent
   ulong               ticket;           // broker ORDER ticket, 0 = not reported yet
   ulong               symbol_hash;      // provenance of the symbol, as elsewhere in exec
   ulong               magic;            // gateway magic (0 = the gateway has none)
   int                 direction;        // ENUM_GBE_DECISION
   int                 gw_kind;          // ENUM_GBE_GATEWAY_KIND that produced it
   double              volume;           // requested volume (intent.volume)
   double              filled_volume;    // reconciled volume, never above volume
   double              overfill_volume;  // volume reported beyond the intent
   double              fill_price;       // last usable fill price (0 = none)
   ENUM_GBE_TXN_STATE  state;
   int                 reason;           // ENUM_GBE_EXEC_REASON
   uint                retcode;          // last broker retcode seen (0 = none)
   long                bar_index;        // executor bar the reservation was made on
   datetime            created;          // creation time
   datetime            updated;          // last change
   ulong               deals[GBE_EXEC_DEAL_CAP]; // deal tickets already applied
   int                 deal_n;
   bool                deal_overflow;    // a deal could not be keyed: refused, not applied
   bool                volume_from_deals; // at least one positive deal volume was accounted

   void Reset()
   {
      used = false;
      seq = 0;
      txn_id = 0;
      jslot = -1;
      identity = 0;
      ticket = 0;
      symbol_hash = 0;
      magic = 0;
      direction = 0;
      gw_kind = GBE_GW_NONE;
      volume = 0.0;
      filled_volume = 0.0;
      overfill_volume = 0.0;
      fill_price = 0.0;
      state = GBE_TXN_NONE;
      reason = GBE_EXEC_R_OK;
      retcode = 0;
      bar_index = -1;
      created = 0;
      updated = 0;
      ArrayInitialize(deals, 0);
      deal_n = 0;
      deal_overflow = false;
      volume_from_deals = false;
   }
};

class CActiveOrderRegistry
{
private:
   ActiveOrder m_e[GBE_EXEC_REGISTRY_CAP];
   ulong       m_seq;
   long        m_reserved;    // reservations ever made
   long        m_released;    // entries released after a confirmed terminal state
   long        m_full;        // reservations refused because the registry was full
   long        m_duplicate;   // reservations refused because the identity is already held
   long        m_active;      // live reservations (maintained, not recomputed)
   long        m_peak;        // highest live count ever reached

public:
   CActiveOrderRegistry() { Reset(); }

   void Reset()
   {
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++) m_e[i].Reset();
      m_seq = 0;
      m_reserved = 0;
      m_released = 0;
      m_full = 0;
      m_duplicate = 0;
      m_active = 0;
      m_peak = 0;
   }

   int  Capacity()  const { return GBE_EXEC_REGISTRY_CAP; }
   int  Count()     const { return (int)m_active; }
   bool HasRoom()   const { return m_active < GBE_EXEC_REGISTRY_CAP; }
   long Reserved()  const { return m_reserved; }
   long Released()  const { return m_released; }
   long Full()      const { return m_full; }
   long Duplicate() const { return m_duplicate; }
   long Peak()      const { return m_peak; }

   bool IsUsed(const int i) const
   {
      return (i >= 0 && i < GBE_EXEC_REGISTRY_CAP && m_e[i].used);
   }

   bool Get(const int i, ActiveOrder &out) const
   {
      if(!IsUsed(i)) return false;
      out = m_e[i];
      return true;
   }

   // Writing back never resurrects a slot that was released in the meantime and
   // never takes over a slot that another reservation holds.
   bool Put(const int i, const ActiveOrder &in)
   {
      if(i < 0 || i >= GBE_EXEC_REGISTRY_CAP) return false;
      if(!in.used) return false;
      if(!m_e[i].used) return false;              // released: refuse, do not recreate
      if(m_e[i].seq != in.seq) return false;      // the slot now holds another reservation
      m_e[i] = in;
      return true;
   }

   // Records the gateway answer on a reservation and links it to the journal
   // mirror that will carry the diagnostic copy.
   bool SetOutcome(const int i, const ulong ticket, const ENUM_GBE_TXN_STATE st,
                   const int reason, const double price, const int jslot, const ulong txn_id)
   {
      if(!IsUsed(i)) return false;
      m_e[i].ticket  = ticket;
      m_e[i].state   = st;
      m_e[i].reason  = reason;
      if(price > 0.0) m_e[i].fill_price = price;
      m_e[i].jslot   = jslot;
      m_e[i].txn_id  = txn_id;
      m_e[i].updated = TimeCurrent();
      return true;
   }

   int FindByTicket(const ulong ticket) const
   {
      if(ticket == 0) return -1;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(m_e[i].used && m_e[i].ticket == ticket) return i;
      return -1;
   }

   int FindByIdentity(const ulong identity) const
   {
      if(identity == 0) return -1;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(m_e[i].used && m_e[i].identity == identity) return i;
      return -1;
   }

   // Another live reservation already owns this order ticket.
   bool TicketHeld(const ulong ticket, const int except_slot) const
   {
      if(ticket == 0) return false;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      {
         if(i == except_slot) continue;
         if(m_e[i].used && m_e[i].ticket == ticket) return true;
      }
      return false;
   }

   // Reserve BEFORE the gateway is called. Returns -1 when the registry is full
   // (counted) or when the same identity is already held (counted separately).
   // Nothing is ever overwritten to make room.
   int Reserve(const ulong identity, const ulong symbol_hash, const ulong magic,
               const int direction, const double volume, const int gw_kind,
               const long bar_index, const datetime now)
   {
      if(identity != 0 && FindByIdentity(identity) >= 0) { m_duplicate++; return -1; }
      int slot = -1;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(!m_e[i].used) { slot = i; break; }
      if(slot < 0) { m_full++; return -1; }

      m_e[slot].Reset();
      m_seq++;
      m_e[slot].used = true;
      m_e[slot].seq = m_seq;
      m_e[slot].identity = identity;
      m_e[slot].symbol_hash = symbol_hash;
      m_e[slot].magic = magic;
      m_e[slot].direction = direction;
      m_e[slot].volume = volume;
      m_e[slot].gw_kind = gw_kind;
      m_e[slot].bar_index = bar_index;
      m_e[slot].created = now;
      m_e[slot].updated = now;
      m_e[slot].state = GBE_TXN_PENDING;          // reserved, not yet answered
      m_reserved++;
      m_active++;
      if(m_active > m_peak) m_peak = m_active;
      return slot;
   }

   bool SeenDeal(const int i, const ulong deal_ticket) const
   {
      if(!IsUsed(i)) return false;
      for(int k = 0; k < m_e[i].deal_n; k++)
         if(m_e[i].deals[k] == deal_ticket) return true;
      return false;
   }

   // A record may be released only when nothing about it is still open.
   bool Releasable(const int i) const
   {
      if(!IsUsed(i)) return false;
      // Read the fields in place: this runs for every slot on every bar, so it
      // must not copy the record.
      const ENUM_GBE_TXN_STATE st = m_e[i].state;
      if(st == GBE_TXN_PENDING || st == GBE_TXN_SENT ||
         st == GBE_TXN_ACCEPTED || st == GBE_TXN_NONE) return false;
      if(st == GBE_TXN_PARTIAL || st == GBE_TXN_UNKNOWN) return false;   // unresolved
      if(st == GBE_TXN_FILLED)
      {
         if(m_e[i].deal_overflow) return false;                  // volume not fully attributed
         // A real-gateway acknowledgement is not proof that deal callbacks were
         // reconciled. Keep the slot until broker deal volume confirms completion.
         if(m_e[i].gw_kind == GBE_GW_REAL && !m_e[i].volume_from_deals) return false;
         if(m_e[i].volume_from_deals && !(m_e[i].filled_volume + 1e-8 >= m_e[i].volume)) return false;
         return true;
      }
      return (st == GBE_TXN_REJECTED || st == GBE_TXN_EXPIRED);
   }

   bool Release(const int i)
   {
      if(!Releasable(i)) return false;
      m_e[i].Reset();
      m_active--;
      m_released++;
      return true;
   }

   // Called once per bar. Releases only entries that are provably finished.
   int ReleaseTerminal()
   {
      int n = 0;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(IsUsed(i) && Release(i)) n++;
      return n;
   }

   // Live reservations that are not terminally answered: the conservative count
   // MAX_OPEN uses (never the diagnostic journal).
   int OpenCount() const
   {
      int n = 0;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(m_e[i].used && !Releasable(i)) n++;
      return n;
   }
};

#endif
