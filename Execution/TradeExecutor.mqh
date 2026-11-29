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
   long        m_deal_applied;  // deals that moved a transaction
   long        m_deal_duplicate; // repeated notifications of a deal already applied
   long        m_deal_refused;  // matched but not applied (capacity full / rejected intent)
   long        m_deal_unmatched; // deal whose order ticket is not in the journal
   long        m_deal_no_order; // deal notification without an order ticket
   long        m_deal_no_ticket; // deal applied without a deal ticket (no way to dedup later)
   long        m_deal_no_volume; // deal without a usable volume: not counted as a fill
   long        m_overfilled;    // transactions whose deals exceeded the intent volume
   double      m_overfill_volume; // total volume reported beyond the intents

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
      MixU((ulong)m_deal_applied);
      MixU((ulong)m_deal_duplicate);
      MixU((ulong)m_deal_refused);
      MixU((ulong)m_deal_unmatched);
      MixU((ulong)m_deal_no_order);
      MixU((ulong)m_deal_no_ticket);
      MixU((ulong)m_deal_no_volume);
      MixU((ulong)m_overfilled);
      MixU((ulong)(long)MathRound(m_overfill_volume * 1000000.0));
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

   // The ONE place where a stored transaction changes state after it was
   // created. It removes the classification the transaction already carried
   // before adding the new one, and it moves the reason count with it, so a
   // transaction is never counted in two buckets and the invariant
   // "sum(reason counts) == bars" survives a late fact.
   // A completed intent is never demoted: FILLED is final here.
   // The caller owns MixBar()/m_last, exactly like before.
   bool ApplyState(const int i, const ENUM_GBE_TXN_STATE st, const int reason,
                   const double price, const bool broker_fact)
   {
      if(i < 0 || i >= m_jn) return false;
      if(m_j[i].state == st) return false;
      if(m_j[i].state == GBE_TXN_FILLED) return false;   // a filled intent stays filled

      // Leave the state the transaction was counted in, if it was counted.
      switch(m_j[i].state)
      {
         case GBE_TXN_PARTIAL:  m_partial--;  break;
         case GBE_TXN_REJECTED: m_rejected--; break;
         case GBE_TXN_EXPIRED:  m_expired--;  break;
         case GBE_TXN_UNKNOWN:  m_unknown--;  break;
         default: break;                     // PENDING/SENT/ACCEPTED/NONE are never counted
      }
      const int old_reason = m_j[i].reason;
      if(old_reason != reason)
      {
         if(old_reason >= 0 && old_reason < GBE_EXEC_MAX_REASONS && m_reason[old_reason] > 0)
            m_reason[old_reason]--;
         if(reason >= 0 && reason < GBE_EXEC_MAX_REASONS)
            m_reason[reason]++;
      }

      // Enter the new one, once.
      switch(st)
      {
         case GBE_TXN_FILLED:
            m_filled++;
            if(broker_fact || m_j[i].gw_kind == GBE_GW_REAL) m_filled_demo++;
            else                                            m_filled_mock++;
            break;
         case GBE_TXN_PARTIAL:  m_partial++;  break;
         case GBE_TXN_REJECTED: m_rejected++; break;
         case GBE_TXN_EXPIRED:  m_expired++;  break;
         case GBE_TXN_UNKNOWN:  m_unknown++;  break;
         default: break;
      }

      if(price > 0.0) m_j[i].fill_price = price;
      m_j[i].state  = st;
      m_j[i].reason = reason;
      return true;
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
         if(cancelled) ApplyState(i, GBE_TXN_EXPIRED, GBE_EXEC_R_TIMEOUT, 0.0, false);
         else          ApplyState(i, GBE_TXN_UNKNOWN, GBE_EXEC_R_UNKNOWN_OUTCOME, 0.0, false);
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
      m_deal_applied = 0;
      m_deal_duplicate = 0;
      m_deal_refused = 0;
      m_deal_unmatched = 0;
      m_deal_no_order = 0;
      m_deal_no_ticket = 0;
      m_deal_no_volume = 0;
      m_overfilled = 0;
      m_overfill_volume = 0.0;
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
         // A failure that is not a clean "no" (requote, timeout, connection, or a
         // gateway that says so itself) is an UNKNOWN outcome: recorded as such,
         // never retried, never assumed cancelled.
         ENUM_GBE_TXN_STATE stf = GBE_TXN_REJECTED;
         if(why0 == GBE_EXEC_R_UNKNOWN_OUTCOME)
            stf = GBE_TXN_UNKNOWN;               // the gateway declared the outcome unknown (no usable retcode)
         else if(ack.code != 0 && GBE_ExecStateFromRetcode((uint)ack.code) == GBE_TXN_UNKNOWN)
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
   // Returns true only when the stored transaction actually changed.
   bool OnTradeResult(const ulong ticket, const uint retcode, const double price)
   {
      if(ticket == 0) return false;
      if(retcode == 0) return false;          // no answer in this notification: change nothing
      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].ticket != ticket) continue;
         m_j[i].retcode = retcode;
         const ENUM_GBE_TXN_STATE st = GBE_ExecStateFromRetcode(retcode);
         if(st == m_j[i].state) return false;                     // same answer twice
         if(GBE_ExecStateIsFinal(m_j[i].state) &&
            st != GBE_TXN_FILLED && st != GBE_TXN_PARTIAL) return false;
         const int why = (st == GBE_TXN_FILLED || st == GBE_TXN_PARTIAL) ? GBE_EXEC_R_OK
                       : (st == GBE_TXN_UNKNOWN) ? GBE_EXEC_R_UNKNOWN_OUTCOME
                       : GBE_EXEC_R_GATEWAY_REFUSED;
         if(!ApplyState(i, st, why, price, false)) return false;
         m_last = i;
         m_last_reason = why;
         MixBar();
         return true;
      }
      return false;
   }

   bool DealSeen(const int i, const ulong deal_ticket) const
   {
      for(int k = 0; k < m_j[i].deal_n; k++)
         if(m_j[i].deals[k] == deal_ticket) return true;
      return false;
   }

   // A deal that belongs to our order is a fill FACT, not a retcode. The EA calls
   // this on TRADE_TRANSACTION_DEAL_ADD, where the notification usually carries
   // retcode 0.
   //
   // ORDER ticket vs DEAL ticket: the ORDER ticket (trans.order) selects the
   // journal entry; the DEAL ticket (trans.deal) only proves the notification is
   // new. The deal ticket is checked BEFORE any volume or state is touched.
   //
   // Volume: the deals are accumulated against intent.volume and the total is
   // clamped there. Anything the broker reports beyond the intent goes to
   // overfill_volume and is counted, never added to filled_volume.
   // A volume <= 0 cannot be accounted for: the deal is refused, not guessed.
   // A deal for a rejected intent changes nothing.
   // When the per-intent deal memory is full the deal is refused (never
   // silently applied) and the transaction is flagged.
   ENUM_GBE_DEAL_RESULT OnDealFill(const ulong order_ticket, const ulong deal_ticket,
                                   const double price, const double volume)
   {
      if(order_ticket == 0) { m_deal_no_order++; return GBE_DEAL_NONE; }

      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].ticket != order_ticket) continue;

         // 1. duplicate first: a repeated notification never touches volume or state
         if(DealSeen(i, deal_ticket)) { m_deal_duplicate++; return GBE_DEAL_DUPLICATE; }

         // 2. no room to key the deal: refuse it and flag the transaction
         if(m_j[i].deal_n >= GBE_EXEC_DEAL_CAP)
         {
            m_j[i].deal_overflow = true;
            m_deal_refused++;
            return GBE_DEAL_REFUSED;
         }
         // A missing deal ticket is stored as 0: it still dedups a repeated
         // notification, and two distinct ticketless deals collapse into one
         // (an undercount, never an overcount). It is counted so it is visible.
         if(deal_ticket == 0) m_deal_no_ticket++;
         m_j[i].deals[m_j[i].deal_n] = deal_ticket;
         m_j[i].deal_n++;

         // 3. a refusal is not undone by a deal notification
         if(m_j[i].state == GBE_TXN_REJECTED) { m_deal_refused++; return GBE_DEAL_REFUSED; }

         // 4. a volume we cannot read is not a fill
         if(!(volume > 0.0))
         {
            m_deal_no_volume++;
            if(price > 0.0) m_j[i].fill_price = price;
            return GBE_DEAL_REFUSED;
         }

         // 5. accumulate, clamping at the intent volume
         const double want   = m_j[i].intent.volume;
         const double before = m_j[i].filled_volume;
         const double room   = (want > before) ? (want - before) : 0.0;
         const double take   = (volume < room) ? volume : room;
         const double excess = volume - take;

         m_deal_applied++;
         if(take > 0.0)
         {
            m_j[i].filled_volume = before + take;
            if(m_j[i].filled_volume > want) m_j[i].filled_volume = want;   // never above the intent
         }
         if(excess > 0.0)
         {
            if(m_j[i].overfill_volume <= 0.0) m_overfilled++;              // once per transaction
            m_j[i].overfill_volume += excess;
            m_overfill_volume      += excess;
         }

         const bool full = (want > 0.0) && ((m_j[i].filled_volume + 1e-8) >= want);
         const ENUM_GBE_TXN_STATE st = full ? GBE_TXN_FILLED : GBE_TXN_PARTIAL;

         if(m_j[i].state == st)                        // same stage, new deal: volume only
         {
            if(price > 0.0) m_j[i].fill_price = price;
         }
         else if(ApplyState(i, st, GBE_EXEC_R_OK, price, true))   // a deal is a broker fact
         {
            m_last_reason = GBE_EXEC_R_OK;
         }
         m_last = i;
         MixBar();
         return GBE_DEAL_APPLIED;
      }

      m_deal_unmatched++;
      return GBE_DEAL_NONE;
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
   long  DealApplied()   const { return m_deal_applied; }
   long  DealDuplicate() const { return m_deal_duplicate; }
   long  DealRefused()   const { return m_deal_refused; }
   long  DealUnmatched() const { return m_deal_unmatched; }
   long  DealNoOrder()   const { return m_deal_no_order; }
   long  DealNoTicket()  const { return m_deal_no_ticket; }
   long  DealNoVolume()  const { return m_deal_no_volume; }
   long  Overfilled()    const { return m_overfilled; }
   double OverfillVolume() const { return m_overfill_volume; }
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
