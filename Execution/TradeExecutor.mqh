//+------------------------------------------------------------------+
//| TradeExecutor.mqh                                                |
//| GoldBattleEngine - Stage E (execution layer).                    |
//|                                                                  |
//| Consumes RiskResult only. It copies volume / price / stop /       |
//| target verbatim, checks that they are usable, and hands ONE       |
//| intent per bar to a gateway. It never computes a size, never      |
//| re-evaluates risk, never retries, never modifies a live order.    |
//|                                                                  |
//| Journal: fixed 64-slot ring of the last transactions (diagnostic; |
//| the oldest is overwritten and the overwrite is counted and mixed  |
//| into the state fingerprint, so nothing disappears silently).      |
//+------------------------------------------------------------------+
#ifndef GBE_TRADE_EXECUTOR_MQH
#define GBE_TRADE_EXECUTOR_MQH

#include "ExecTypes.mqh"
#include "Gateway.mqh"
#include "ExecLedger.mqh"

class CTradeExecutor
{
private:
   ExecParams  m_p;
   Transaction m_j[GBE_EXEC_JOURNAL_CAP];
   int         m_jn;            // slots ever written (<= capacity)
   int         m_jhead;         // next write slot
   long        m_overwritten;   // writes that replaced an older slot
   long        m_bars;
   long        m_bar_base;      // offset so a resumed session keeps counting
   long        m_intents;       // intents handed to a gateway
   long        m_filled;
   long        m_rejected;
   long        m_expired;
   long        m_reason[GBE_EXEC_MAX_REASONS];
   ulong       m_seq;           // transaction id sequence
   int         m_last;          // journal slot written this bar, -1 = none
   int         m_last_reason;
   ulong       m_fp;
   CExecLedger m_ledger;        // idempotency protection (not the diagnostic ring)
   long        m_partial;
   long        m_unknown;
   long        m_filled_mock;   // fills produced by an in-memory gateway
   long        m_filled_demo;   // fills reported by a real (demo) gateway

   void MixU(const ulong v)
   {
      m_fp ^= v;
      m_fp *= (ulong)1099511628211;
   }

   void MixBar()
   {
      const int     st  = (m_last >= 0) ? (int)m_j[m_last].state : 0;
      const int     dir = (m_last >= 0) ? (int)(m_j[m_last].intent.direction + 1) : 0;
      const int     tf  = (m_last >= 0) ? (int)(m_j[m_last].intent.tf + 1) : 0;
      const double  px  = (m_last >= 0) ? m_j[m_last].intent.price : 0.0;
      const double  vol = (m_last >= 0) ? m_j[m_last].intent.volume : 0.0;
      const ulong   tk  = (m_last >= 0) ? m_j[m_last].ticket : 0;
      MixU((ulong)(uint)GBE_EXEC_LOGIC_VERSION);
      MixU((ulong)(uint)m_last_reason);
      MixU((ulong)(uint)st);
      MixU((ulong)(uint)dir);
      MixU((ulong)(uint)tf);
      MixU((ulong)(long)MathRound(px * 100.0));
      MixU((ulong)(long)MathRound(vol * 1000000.0));
      MixU(tk);
      MixU((ulong)m_intents);
      MixU((ulong)m_filled);
      MixU((ulong)m_rejected);
      MixU((ulong)m_expired);
      MixU((ulong)m_overwritten);
      MixU((ulong)m_partial);
      MixU((ulong)m_unknown);
      MixU((ulong)m_filled_mock);
      MixU((ulong)m_filled_demo);
      MixU((ulong)m_bars);
   }

   void ResetHash()
   {
      m_fp = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;   // FNV-1a 64 basis
      MixU((ulong)(uint)GBE_EXEC_LOGIC_VERSION);
      MixU(m_p.enabled ? (ulong)1 : (ulong)0);
      MixU((ulong)(uint)m_p.gateway);
      MixU((ulong)(uint)m_p.max_open);
      MixU((ulong)(uint)m_p.timeout_bars);
      MixU((ulong)(uint)m_p.dedup_bars);
      MixU(m_p.kill_switch ? (ulong)1 : (ulong)0);
      MixU((ulong)(long)m_ledger.FloorBar());
      MixU(m_ledger.FloorIdentity());
   }

   void EndBar(const int reason)
   {
      m_last_reason = reason;
      m_reason[reason]++;
      MixBar();
   }

   // Aging out a transaction tries to cancel it, but never ASSUMES the cancel
   // worked: a confirmed cancel is EXPIRED/TIMEOUT, a failed one is an UNKNOWN
   // outcome (the order may still be alive at the broker). Nothing is retried
   // either way; MAX_OPEN keeps protecting the account.
   void ExpireOld(const long bar, CGBE_Gateway &gw)
   {
      if(m_p.timeout_bars <= 0) return;
      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].state != GBE_TXN_PENDING && m_j[i].state != GBE_TXN_SENT &&
            m_j[i].state != GBE_TXN_ACCEPTED) continue;
         if((bar - m_j[i].bar_index) < (long)m_p.timeout_bars) continue;

         bool cancelled = (m_j[i].ticket == 0);        // nothing was ever placed
         if(!cancelled)
         {
            GatewayAck c;
            c.Reset();
            cancelled = gw.Cancel(m_j[i].ticket, c);
         }
         if(cancelled)
         {
            m_j[i].state  = GBE_TXN_EXPIRED;
            m_j[i].reason = GBE_EXEC_R_TIMEOUT;
            m_expired++;
            m_reason[GBE_EXEC_R_TIMEOUT]++;
         }
         else
         {
            m_j[i].state  = GBE_TXN_UNKNOWN;
            m_j[i].reason = GBE_EXEC_R_UNKNOWN_OUTCOME;
            m_unknown++;
            m_reason[GBE_EXEC_R_UNKNOWN_OUTCOME]++;
         }
      }
   }

   // Same level + same direction inside the dedup window blocks a repeat.
   bool DuplicateFound(const OrderIntent &in, const long bar) const
   {
      if(m_p.dedup_bars <= 0) return false;
      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].state == GBE_TXN_REJECTED) continue;   // a refusal never blocks a retry
         if(m_j[i].intent.direction != in.direction) continue;
         if(m_j[i].intent.tf != in.tf) continue;
         if(m_j[i].intent.kind != in.kind) continue;
         if(m_j[i].intent.price != in.price) continue;    // exact: copied from the same story
         if((bar - m_j[i].bar_index) < (long)m_p.dedup_bars) return true;
      }
      return false;
   }

   int Store(const OrderIntent &in, const ENUM_GBE_TXN_STATE st, const int reason,
             const ulong ticket, const double fill, const long bar, const int gw_kind)
   {
      const int idx = m_jhead;
      if(m_jn >= GBE_EXEC_JOURNAL_CAP) m_overwritten++;
      m_j[idx].Reset();
      m_j[idx].id = ++m_seq;
      m_j[idx].identity = in.identity;
      m_j[idx].intent = in;
      m_j[idx].state = st;
      m_j[idx].reason = reason;
      m_j[idx].ticket = ticket;
      m_j[idx].fill_price = fill;
      m_j[idx].bar_time = in.bar_time;
      m_j[idx].bar_index = bar;
      m_j[idx].gw_kind = gw_kind;
      m_jhead = (m_jhead + 1) % GBE_EXEC_JOURNAL_CAP;
      if(m_jn < GBE_EXEC_JOURNAL_CAP) m_jn++;
      return idx;
   }

   // Stable, reproducible identity of one decision. Derived from the decision
   // itself, never from a market-event id (those are never consumed here).
   ulong MakeIdentity(const OrderIntent &in) const
   {
      ulong h = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;
      const ulong parts[6] =
      {
         (ulong)in.bar_time,
         (ulong)(uint)(in.tf + 1),
         (ulong)(uint)(in.kind + 2),
         (ulong)(long)MathRound(in.price * 100.0),
         (ulong)(uint)(in.direction + 1),
         in.symbol_hash
      };
      for(int i = 0; i < 6; i++)
      {
         h ^= parts[i];
         h *= (ulong)1099511628211;
      }
      return h;
   }

public:
   CTradeExecutor() { m_p.Reset(); Reset(); }

   // Restart path: the previous session's last processed bar is the floor.
   void SeedRestart(const long last_bar, const ulong last_identity)
   {
      m_ledger.SeedRestart(last_bar, last_identity);
      m_bar_base = (last_bar >= 0) ? (last_bar + 1) : 0;
      ResetHash();
   }

   long  FloorBar()    const { return m_ledger.FloorBar(); }
   int   LedgerCount() const { return m_ledger.Count(); }
   long  Partial()     const { return m_partial; }
   long  Unknown()     const { return m_unknown; }

   bool Init(const ExecParams &p)
   {
      if(!p.Valid()) return false;
      m_p = p;
      Reset();
      return true;
   }

   void Reset()
   {
      for(int i = 0; i < GBE_EXEC_JOURNAL_CAP; i++) m_j[i].Reset();
      m_jn = 0;
      m_jhead = 0;
      m_overwritten = 0;
      m_bars = 0;
      m_bar_base = 0;
      m_intents = 0;
      m_filled = 0;
      m_rejected = 0;
      m_expired = 0;
      ArrayInitialize(m_reason, 0);
      m_seq = 0;
      m_last = -1;
      m_last_reason = GBE_EXEC_R_OK;
      m_partial = 0;
      m_unknown = 0;
      m_filled_mock = 0;
      m_filled_demo = 0;
      m_ledger.Reset();
      ResetHash();
   }

   // One call per closed bar, after CRiskManager::Evaluate for the same bar.
   void OnBar(const RiskResult &risk, CGBE_Gateway &gw, const ulong symbol_hash)
   {
      m_bars++;
      const long bar = m_bar_base + (m_bars - 1);
      m_last = -1;
      ExpireOld(bar, gw);

      // The intent is a byte-for-byte copy of the approved risk result.
      OrderIntent in;
      in.Reset();
      in.symbol_hash = symbol_hash;
      in.direction = risk.direction;
      in.volume = risk.volume;
      in.price = risk.price;
      in.sl_price = risk.sl_price;
      in.tp_price = risk.tp_price;
      in.bar_time = risk.bar_time;
      in.tf = risk.tf;
      in.kind = risk.kind;
      in.story_first_id = risk.story_first_id;
      in.story_last_id = risk.story_last_id;
      const int n = (risk.evidence_count < GBE_EXEC_MAX_EVIDENCE) ? risk.evidence_count : GBE_EXEC_MAX_EVIDENCE;
      in.evidence_count = n;
      for(int i = 0; i < n; i++) in.evidence[i] = risk.evidence[i];

      in.identity = MakeIdentity(in);

      if(m_p.kill_switch)                               { EndBar(GBE_EXEC_R_KILL_SWITCH); return; }
      if(!m_p.enabled)                                  { EndBar(GBE_EXEC_R_DISABLED); return; }
      if(!risk.approved)                                { EndBar(GBE_EXEC_R_NO_APPROVAL); return; }
      if(m_p.max_open <= 0 || m_p.timeout_bars <= 0 || m_p.gateway == GBE_GW_NONE)
                                                        { EndBar(GBE_EXEC_R_NOT_CONFIGURED); return; }
      if(gw.Kind() != m_p.gateway)                      { EndBar(GBE_EXEC_R_GATEWAY_MISMATCH); return; }
      if(in.direction != GBE_BUY && in.direction != GBE_SELL)
                                                        { EndBar(GBE_EXEC_R_BAD_INTENT); return; }
      if(!(in.volume > 0.0) || !(in.price > 0.0) || !(in.sl_price > 0.0))
                                                        { EndBar(GBE_EXEC_R_BAD_INTENT); return; }
      if(!m_ledger.Allow(in.identity, bar))              { EndBar(GBE_EXEC_R_IDENTITY_REPLAY); return; }
      if(gw.OpenCount() >= m_p.max_open)                { EndBar(GBE_EXEC_R_MAX_OPEN); return; }
      if(DuplicateFound(in, bar))                       { EndBar(GBE_EXEC_R_DUPLICATE_INTENT); return; }

      m_intents++;
      GatewayAck ack;
      ack.Reset();
      if(!gw.Send(in, ack))
      {
         const int why0 = (ack.reason == GBE_EXEC_R_OK) ? GBE_EXEC_R_GATEWAY_REFUSED : ack.reason;
         // A failure that is not a clean "no" (requote, timeout, connection) is an
         // UNKNOWN outcome: recorded as such, never retried, never assumed cancelled.
         ENUM_GBE_TXN_STATE stf = GBE_TXN_REJECTED;
         if(ack.code != 0 && GBE_ExecStateFromRetcode((uint)ack.code) == GBE_TXN_UNKNOWN)
            stf = GBE_TXN_UNKNOWN;
         if(stf == GBE_TXN_UNKNOWN) { m_unknown++; }
         else                       { m_rejected++; }
         const int why = (stf == GBE_TXN_UNKNOWN) ? GBE_EXEC_R_UNKNOWN_OUTCOME : why0;
         // A refused attempt is remembered too: a gateway that already saw this
         // intent (a preflight refusal included) must never see it again.
         m_ledger.Remember(in.identity, bar);
         m_last = Store(in, stf, why, ack.ticket, 0.0, bar, gw.Kind());
         EndBar(why);                                  // counts the reason and mixes the bar
         return;
      }

      // The broker's own retcode decides the state whenever there is one; the
      // gateway's fill price is only the fallback for gateways without retcodes.
      ENUM_GBE_TXN_STATE st = GBE_TXN_ACCEPTED;
      if(ack.code != 0)                    st = GBE_ExecStateFromRetcode((uint)ack.code);
      else if(ack.fill_price > 0.0)        st = GBE_TXN_FILLED;
      if(ack.ok && st == GBE_TXN_REJECTED) st = GBE_TXN_ACCEPTED;
      if(st == GBE_TXN_FILLED)
      {
         m_filled++;
         if(gw.Kind() == GBE_GW_REAL) m_filled_demo++;   // a broker said so
         else                         m_filled_mock++;   // in-memory only
      }
      else if(st == GBE_TXN_PARTIAL) m_partial++;
      else if(st == GBE_TXN_UNKNOWN) m_unknown++;
      m_ledger.Remember(in.identity, bar);      // protection survives a ring wrap
      m_last = Store(in, st, GBE_EXEC_R_OK, ack.ticket, ack.fill_price, bar, gw.Kind());
      m_last_reason = GBE_EXEC_R_OK;
      m_reason[GBE_EXEC_R_OK]++;
      MixBar();
   }

   // Broker answer, routed by the EA's OnTradeTransaction. Pure mapping: no
   // I/O, no retry, no assumption that a timeout means cancelled.
   void OnTradeResult(const ulong ticket, const uint retcode, const double price)
   {
      if(ticket == 0) return;
      if(retcode == 0) return;          // no answer in this notification: change nothing
      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].ticket != ticket) continue;
         m_j[i].retcode = retcode;
         const ENUM_GBE_TXN_STATE st = GBE_ExecStateFromRetcode(retcode);
         if(st == m_j[i].state) return;                      // same answer twice
         if(GBE_ExecStateIsFinal(m_j[i].state) &&
            st != GBE_TXN_FILLED && st != GBE_TXN_PARTIAL) return;
         if(st == GBE_TXN_FILLED)       { m_filled++;  m_j[i].reason = GBE_EXEC_R_OK; }
         else if(st == GBE_TXN_PARTIAL) { m_partial++; m_j[i].reason = GBE_EXEC_R_OK; }
         else if(st == GBE_TXN_UNKNOWN) { m_unknown++; m_j[i].reason = GBE_EXEC_R_UNKNOWN_OUTCOME; }
         else if(st == GBE_TXN_REJECTED){ m_rejected++; m_j[i].reason = GBE_EXEC_R_GATEWAY_REFUSED; }
         if(price > 0.0) m_j[i].fill_price = price;
         m_j[i].state = st;
         m_last = i;
         m_last_reason = m_j[i].reason;
         MixBar();
         return;
      }
   }

   // A deal that belongs to our order is a fill FACT, not a retcode. The EA calls
   // this on TRADE_TRANSACTION_DEAL_ADD, where the notification usually carries
   // retcode 0. Volume 0 means "unknown" and is treated as a full fill; otherwise
   // the deal volumes are accumulated against the intent volume.
   // Only a real broker produces deals, so the fill is counted as demo-broker.
   void OnDealFill(const ulong order_ticket, const double price, const double volume)
   {
      if(order_ticket == 0) return;
      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].ticket != order_ticket) continue;

         if(volume > 0.0) m_j[i].filled_volume += volume;
         const bool full = (m_j[i].filled_volume <= 0.0) ||
                           ((m_j[i].filled_volume + 1e-8) >= m_j[i].intent.volume);
         const ENUM_GBE_TXN_STATE st = full ? GBE_TXN_FILLED : GBE_TXN_PARTIAL;

         if(m_j[i].state == st)                       // same answer twice
         {
            if(price > 0.0) m_j[i].fill_price = price;
            return;
         }
         if(m_j[i].state == GBE_TXN_FILLED) return;   // already fully filled

         if(m_j[i].state == GBE_TXN_PARTIAL && st == GBE_TXN_FILLED)
         {
            m_partial--;                              // the intent is now complete
            m_filled++;
            m_filled_demo++;
         }
         else if(st == GBE_TXN_PARTIAL) m_partial++;
         else
         {
            m_filled++;
            m_filled_demo++;
         }

         if(price > 0.0) m_j[i].fill_price = price;
         m_j[i].state  = st;
         m_j[i].reason = GBE_EXEC_R_OK;
         m_last = i;
         m_last_reason = GBE_EXEC_R_OK;
         MixBar();
         return;
      }
   }

   ExecParams Params() const { return m_p; }
   ulong Fp()        const { return m_fp; }
   long  Bars()      const { return m_bars; }
   long  Intents()   const { return m_intents; }
   long  Filled()    const { return m_filled; }
   long  FilledMock() const { return m_filled_mock; }
   long  FilledDemo() const { return m_filled_demo; }
   long  Rejected()  const { return m_rejected; }
   long  Expired()   const { return m_expired; }
   long  Overwritten() const { return m_overwritten; }
   int   LastReason() const { return m_last_reason; }
   bool  HasLast()    const { return m_last >= 0; }
   long  ReasonCount(const int r) const
   {
      if(r < 0 || r >= GBE_EXEC_MAX_REASONS) return 0;
      return m_reason[r];
   }

   // back = 0 is the most recent stored transaction.
   bool JournalAt(const int back, Transaction &out) const
   {
      if(back < 0 || back >= m_jn) return false;
      int idx = (m_jhead - 1 - back) % GBE_EXEC_JOURNAL_CAP;
      if(idx < 0) idx += GBE_EXEC_JOURNAL_CAP;
      out = m_j[idx];
      return true;
   }

   Transaction Last()
   {
      Transaction t;
      t.Reset();
      if(m_last >= 0) t = m_j[m_last];
      return t;
   }
};

#endif
