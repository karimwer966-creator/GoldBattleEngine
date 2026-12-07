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
//|                                                                  |
//| Active orders are NOT tracked in the journal: they live in        |
//| CActiveOrderRegistry, which is reserved before the gateway is     |
//| called, never rotates, and refuses new work when it is full. The  |
//| journal keeps a mirror of each reservation for diagnostics, and   |
//| the mirror is simply skipped once the ring has moved on.          |
//+------------------------------------------------------------------+
#ifndef GBE_TRADE_EXECUTOR_MQH
#define GBE_TRADE_EXECUTOR_MQH

#include "ExecTypes.mqh"
#include "Gateway.mqh"
#include "ExecLedger.mqh"
#include "ActiveOrderRegistry.mqh"

class CTradeExecutor
{
private:
   ExecParams  m_p;
   Transaction m_j[GBE_EXEC_JOURNAL_CAP];
   int         m_jn;            // slots ever written (<= capacity)
   int         m_jhead;         // next write slot
   long        m_overwritten;   // writes that replaced an older slot
   long        m_bars;
   // Phase 3 close-path accounting. A closed position is not a transaction
   // state, so it is counted separately from Filled/Rejected.
   long        m_closed;
   long        m_close_sl;
   long        m_close_tp;
   long        m_close_timeout;
   long        m_close_failed;

   // F1: a close REQUESTED but not yet CONFIRMED.
   //
   // Empty by construction on dryrun: ClosePosition is synchronous and Settle()
   // releases the slot before CloseAt() returns. On the real path a close is
   // asynchronous -- ClosePosition returns as soon as the order is SENT, and the
   // position stays on the broker's book until OnTradeTransaction confirms the
   // closing deal. During that window OpenCount() still says 1, so without this
   // guard a new intent could be approved against capacity about to be freed:
   // an effective max_open of 2.
   //
   // inflight_ticket is the idempotency key (a ticket is recorded once);
   // inflight_until is a deadline so a confirmation that never arrives cannot
   // block the executor forever.
   ulong       m_inflight_ticket[GBE_EXEC_REGISTRY_CAP];
   long        m_inflight_until[GBE_EXEC_REGISTRY_CAP];
   long        m_close_unconfirmed;   // in-flight closes that expired unconfirmed
   // 4b-3: a broker position on our magic/symbol without SL/TP cannot be adopted
   // and cannot be told apart from a foreign one. While it exists, no new intent
   // is allowed. Automation must not race a human who is managing it by hand.
   bool        m_orphan_blocking;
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
   CActiveOrderRegistry m_reg;  // authoritative active orders (own capacity, no rotation)
   long        m_partial;
   long        m_unknown;
   long        m_filled_mock;   // fills produced by an in-memory gateway
   long        m_filled_demo;   // fills reported by a real (demo) gateway
   long        m_deal_applied;  // deals that moved a transaction
   long        m_deal_duplicate; // repeated notifications of a deal already applied
   long        m_deal_refused;  // matched but not applied (capacity full / rejected intent)
   long        m_deal_unmatched; // deal whose order ticket is held by no reservation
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
      MixU((ulong)m_reg.Count());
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
      // A reason outside the table must never index it: this is the one write
      // that was unguarded (ApplyState and ReasonCount already check). A gateway
      // or a future caller handing back an unset/foreign code would otherwise
      // corrupt memory adjacent to the counters. Counted as UNKNOWN_OUTCOME so
      // the bar is still accounted for and the anomaly is visible.
      const int r = (reason >= 0 && reason < GBE_EXEC_MAX_REASONS) ? reason : GBE_EXEC_R_UNKNOWN_OUTCOME;
      m_reason[r]++;
      MixBar();
   }

   // Journal slot that still mirrors this reservation, or -1 when the ring has
   // already moved on (the reservation keeps working either way).
   int JournalSlotOf(const ActiveOrder &e) const
   {
      if(e.jslot < 0 || e.jslot >= GBE_EXEC_JOURNAL_CAP) return -1;
      if(m_j[e.jslot].id != e.txn_id) return -1;
      return e.jslot;
   }

   // Copies the authoritative registry state into the diagnostic journal slot.
   // The journal is never the authority: when it has rotated the copy is simply
   // skipped, and the reservation stays matchable through the registry.
   void Mirror(const int i)
   {
      ActiveOrder e;
      if(!m_reg.Get(i, e)) return;
      const int js = JournalSlotOf(e);
      if(js < 0) return;
      m_j[js].state          = e.state;
      m_j[js].reason         = e.reason;
      m_j[js].ticket         = e.ticket;
      m_j[js].fill_price     = e.fill_price;
      m_j[js].retcode        = e.retcode;
      m_j[js].filled_volume  = e.filled_volume;
      m_j[js].overfill_volume = e.overfill_volume;
      m_j[js].deal_n         = e.deal_n;
      m_j[js].deal_overflow  = e.deal_overflow;
   }

   // The ONE place where a reserved order changes state. It removes the
   // classification the reservation already carried before adding the new one,
   // and it moves the reason count with it, so a reservation is never counted
   // in two buckets and the invariant "sum(reason counts) == bars" survives a
   // late fact. A completed reservation is never demoted: FILLED is final.
   // The caller owns MixBar()/m_last, exactly like before.
   bool ApplyState(const int i, const ENUM_GBE_TXN_STATE st, const int reason,
                   const double price, const bool broker_fact)
   {
      ActiveOrder e;
      if(!m_reg.Get(i, e)) return false;
      if(e.state == st) return false;
      if(e.state == GBE_TXN_FILLED) return false;   // a filled order stays filled

      // Leave the state the reservation was counted in, if it was counted.
      switch(e.state)
      {
         case GBE_TXN_PARTIAL:  m_partial--;  break;
         case GBE_TXN_REJECTED: m_rejected--; break;
         case GBE_TXN_EXPIRED:  m_expired--;  break;
         case GBE_TXN_UNKNOWN:  m_unknown--;  break;
         default: break;                     // PENDING/SENT/ACCEPTED/NONE are never counted
      }
      const int old_reason = e.reason;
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
            if(broker_fact || e.gw_kind == GBE_GW_REAL) m_filled_demo++;
            else                                        m_filled_mock++;
            break;
         case GBE_TXN_PARTIAL:  m_partial++;  break;
         case GBE_TXN_REJECTED: m_rejected++; break;
         case GBE_TXN_EXPIRED:  m_expired++;  break;
         case GBE_TXN_UNKNOWN:  m_unknown++;  break;
         default: break;
      }

      if(price > 0.0) e.fill_price = price;
      e.state   = st;
      e.reason  = reason;
      e.updated = TimeCurrent();
      m_reg.Put(i, e);            // single-threaded: the slot cannot vanish here
      Mirror(i);
      return true;
   }

   // Aging out a transaction tries to cancel it, but never ASSUMES the cancel
   // worked: a confirmed cancel is EXPIRED/TIMEOUT, a failed one is an UNKNOWN
   // outcome (the order may still be alive at the broker). Nothing is retried
   // either way; MAX_OPEN keeps protecting the account.
   void ExpireOld(const long bar, CGBE_Gateway &gw)
   {
      if(m_p.timeout_bars <= 0) return;
      for(int i = 0; i < m_reg.Capacity(); i++)
      {
         ActiveOrder e;
         if(!m_reg.Get(i, e)) continue;
         if(e.state != GBE_TXN_PENDING && e.state != GBE_TXN_SENT &&
            e.state != GBE_TXN_ACCEPTED) continue;
         if((bar - e.bar_index) < (long)m_p.timeout_bars) continue;

         // No ticket ever existed: nothing was placed, so nothing was cancelled
         // and nothing times out at the broker. That is NEVER_SENT, not TIMEOUT
         // (audit CB-09). Only a confirmed cancel of a real ticket is EXPIRED.
         if(e.ticket == 0)
         {
            ApplyState(i, GBE_TXN_EXPIRED, GBE_EXEC_R_NEVER_SENT, 0.0, false);
            continue;
         }
         GatewayAck c;
         c.Reset();
         const bool cancelled = gw.Cancel(e.ticket, c);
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

   // ABSOLUTE index of the bar most recently processed, in the same units the
   // restart floor is persisted in (m_bar_base already includes the seed offset).
   // Persist THIS value, never "Bars() - 1": Bars() restarts at 0 every session,
   // so persisting it makes the floor regress to a bar range already used and
   // the cross-restart guard collapses to the single remembered identity.
   long  BarAbs()      const { return m_bar_base + (m_bars - 1); }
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
      m_closed = 0;
      m_close_sl = 0;
      m_close_tp = 0;
      m_close_timeout = 0;
      m_close_failed = 0;
      m_reg.Reset();
      m_ledger.Reset();
      ResetHash();
   }

   // ---------------------------------------------------------------------
   // F1: the in-flight close ledger.
   //
   // MarkInflight() is idempotent: a ticket already recorded (same ticket in any
   // slot) is NOT added twice, so a second close request for the same ticket
   // cannot inflate the count the MAX_OPEN gate reads.
   //
   // ClearInflight() removes exactly one entry, and only that ticket.
   // ---------------------------------------------------------------------
   void MarkInflight(const ulong ticket, const long bar)
   {
      if(ticket == 0) return;
      // already recorded? then this is a repeat request for the same ticket:
      // extend nothing, count nothing.
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(m_inflight_ticket[i] == ticket) return;

      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      {
         if(m_inflight_ticket[i] != 0) continue;
         m_inflight_ticket[i] = ticket;
         // A2: the deadline is an OWNER INPUT, not an invented multiplier.
         // close_confirm_bars == 0 means "same as the trade timeout" (x1
         // symmetry); a positive value is used verbatim. An earlier version
         // hard-coded x3, which was a guess dressed as a constant.
         const long span = (long)m_p.CloseConfirmBars();
         m_inflight_until[i] = bar + ((span > 0) ? span : 1);
         return;
      }
      // Ledger full: fail closed. Do NOT silently skip the mark, or capacity
      // would be under-counted. The registry cap is the same size, so this can
      // only happen if every slot is already in flight.
      m_close_unconfirmed++;
   }

   bool ClearInflight(const ulong ticket)
   {
      if(ticket == 0) return false;
      bool cleared = false;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      {
         if(m_inflight_ticket[i] != ticket) continue;
         m_inflight_ticket[i] = 0;
         m_inflight_until[i] = 0;
         cleared = true;
         break;
      }
      return cleared;
   }

   int InflightCount() const
   {
      int n = 0;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++) if(m_inflight_ticket[i] != 0) n++;
      return n;
   }

   bool IsInflight(const ulong ticket) const
   {
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
         if(m_inflight_ticket[i] == ticket) return true;
      return false;
   }

   // A deadline that has passed releases the slot WITHOUT claiming the position
   // is closed: the count is adjusted but m_close_unconfirmed records that the
   // broker never answered. Expiring is not the same as confirming.
   int ExpireInflight(const long bar)
   {
      int n = 0;
      for(int i = 0; i < GBE_EXEC_REGISTRY_CAP; i++)
      {
         if(m_inflight_ticket[i] == 0) continue;
         if(m_inflight_until[i] > bar) continue;
         m_inflight_ticket[i] = 0;
         m_inflight_until[i] = 0;
         m_close_unconfirmed++;
         n++;
      }
      return n;
   }

   // ---------------------------------------------------------------------
   // Phase 3 / F-03: close management. The gap this fills.
   //
   // ExpireOld() above only ages UNFILLED reservations (PENDING/SENT/ACCEPTED).
   // A position that FILLED was never revisited by anything, so with a mock
   // gateway that fills instantly every trade lived until Cancel() -- forever.
   // InpExecTimeoutBars had no effect on a filled position at all.
   //
   // This pass runs BEFORE the new-intent gates on purpose: capacity freed here
   // is available to this same bar's decision, which is what makes the MAX_OPEN
   // latch stop mattering after the first trade.
   //
   // Price: the caller supplies the bar's quote. 0 = no quote was available,
   // in which case SL/TP is skipped rather than guessed and only the bar-based
   // timeout can still act.
   // ---------------------------------------------------------------------
   void ManageOpenPositions(const long bar, CGBE_Gateway &gw,
                            const double bid, const double ask)
   {
      if(m_p.timeout_bars <= 0) return;

      ulong tickets[];
      const int n = gw.OpenTickets(tickets, GBE_EXEC_REGISTRY_CAP);
      for(int i = 0; i < n; i++)
      {
         const ulong tk = tickets[i];

         int    dir = 0;
         double sl = 0.0, tp = 0.0, px = 0.0;
         long   opened_bar = -1;
         if(!gw.OpenPositionOf(tk, dir, sl, tp, px, opened_bar)) continue;

         // --- SL/TP first: a level hit is a stronger fact than elapsed time ---
         // The same free function serves both gateways; there is no second copy
         // of the side logic anywhere.
         if(bid > 0.0 || ask > 0.0)
         {
            const ENUM_GBE_CLOSE_REASON hit =
               GBE_LevelHit((ENUM_GBE_DECISION)dir, sl, tp, bid, ask);
            if(hit != GBE_CLOSE_NONE)
            {
               if(CloseAt(tk, hit, gw)) continue;     // closed; do not also time it out
            }
         }

         // --- then the timeout, measured from the bar the position opened on ---
         //
         // B1: an anchor is now ALWAYS available for a managed position. Recovery
         // computes it from POSITION_TIME (GBE_ComputeOpenBar) or falls back to
         // the recovery bar, so `opened_bar` is never -1 here. The old
         // `if(opened_bar < 0) continue;` silently disabled the timeout for every
         // recovered position, which reproduced F-02 on the live path: one
         // distant-SL trade would hold the single max_open slot forever.
         //
         // A negative opened_bar is legal and is NOT a missing anchor: when a
         // position is older than this session, opened_bar = current_bar - shift
         // is negative, and (bar - opened_bar) is then an age LARGER than the
         // session length -- exactly right, and it closes on the first bar.
         if((bar - opened_bar) < (long)m_p.timeout_bars) continue;

         CloseAt(tk, GBE_CLOSE_TIMEOUT, gw);
      }
   }

   // One close attempt, with the accounting. Returns true when the gateway
   // confirms the position is no longer open.
   bool CloseAt(const ulong ticket, const ENUM_GBE_CLOSE_REASON why, CGBE_Gateway &gw)
   {
      // Marked BEFORE the call, because on the real path the position is still
      // open when ClosePosition returns. MarkInflight is idempotent, so a
      // repeated attempt for the same ticket does not inflate the count.
      MarkInflight(ticket, m_bars > 0 ? (m_bar_base + m_bars - 1) : 0);

      GatewayAck ack;
      ack.Reset();
      const bool ok = gw.ClosePosition(ticket, why, ack);
      if(ok)
      {
         // Synchronous confirmation (the dryrun gateway releases the slot inside
         // ClosePosition, and CRealGateway's Preflight path would have sent a
         // real order whose confirmation arrives later). If the gateway no longer
         // reports the position as open, the release already happened -- clear
         // the mark here so a synchronous close never lingers as in-flight.
         int d = 0; double sl2 = 0.0, tp2 = 0.0, px2 = 0.0; long ob = -1;
         if(!gw.OpenPositionOf(ticket, d, sl2, tp2, px2, ob)) ClearInflight(ticket);
      }
      if(ok)
      {
         m_closed++;
         if(why == GBE_CLOSE_SL)      m_close_sl++;
         if(why == GBE_CLOSE_TP)      m_close_tp++;
         if(why == GBE_CLOSE_TIMEOUT) m_close_timeout++;
         return true;
      }
      // A close the gateway refused (already closed, not ours, locked) is NOT
      // retried: the next bar re-evaluates from live state, so a transient
      // refusal resolves itself and a permanent one stays visible as a refusal.
      m_close_failed++;
      return false;
   }

   // One call per closed bar, after CRiskManager::Evaluate for the same bar.
   //
   // Three-argument form: unchanged behaviour, no close management. Kept because
   // 92 existing call sites and every existing test use it, and none of them has
   // a quote to judge SL/TP against. It does NOT silently skip closes that the
   // five-argument form would make -- it simply cannot make them, which is why
   // the EA always calls the five-argument form.
   void OnBar(const RiskResult &risk, CGBE_Gateway &gw, const ulong symbol_hash)
   {
      OnBar(risk, gw, symbol_hash, 0.0, 0.0);
   }

   // Five-argument form: same pipeline, plus SL/TP/timeout closure for positions
   // the gateway reports as open. bid/ask are the bar's executable quote; 0/0
   // means "no quote", which closes nothing rather than guessing.
   void OnBar(const RiskResult &risk, CGBE_Gateway &gw, const ulong symbol_hash,
              const double bid, const double ask)
   {
      m_bars++;
      const long bar = m_bar_base + (m_bars - 1);
      m_last = -1;
      m_reg.ReleaseTerminal();     // only reservations that are provably finished
      ExpireOld(bar, gw);
      ExpireInflight(bar);                       // F1: a lost confirmation must not block forever
      ManageOpenPositions(bar, gw, bid, ask);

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
      in.bar_index = bar;                 // so the gateway can date the position
      in.tf = risk.tf;
      in.kind = risk.kind;
      in.story_first_id = risk.story_first_id;
      in.story_last_id = risk.story_last_id;
      const int n = (risk.evidence_count < GBE_EXEC_MAX_EVIDENCE) ? risk.evidence_count : GBE_EXEC_MAX_EVIDENCE;
      in.evidence_count = n;
      for(int i = 0; i < n; i++) in.evidence[i] = risk.evidence[i];

      in.identity = MakeIdentity(in);

      if(m_p.kill_switch)                               { EndBar(GBE_EXEC_R_KILL_SWITCH); return; }
      // 4b-3: checked immediately after the kill switch, before any other gate,
      // so an unprotected orphan can never coexist with a new intent (Q16: rule
      // is (c) -- refuse to trade until the orphan is gone, not retry adoption).
      if(m_orphan_blocking)                             { EndBar(GBE_EXEC_R_ORPHAN_BLOCKED); return; }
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

      // MAX_OPEN counts the LARGER of the broker's own view and the registry's
      // unresolved reservations. The diagnostic journal is never consulted, and
      // the gateway keeps its own independent check as a second layer.
      // F1: an in-flight close still occupies capacity. Without this term a
      // close requested on this bar would free a slot in the broker's view
      // before the broker confirmed it, allowing an effective max_open+1.
      const int reg_open = m_reg.OpenCount();
      const int gw_open  = gw.OpenCount();
      const int inflight = InflightCount();
      const int open_now = ((reg_open > gw_open) ? reg_open : gw_open) + inflight;
      if(open_now >= m_p.max_open)                      { EndBar(GBE_EXEC_R_MAX_OPEN); return; }
      if(DuplicateFound(in, bar))                       { EndBar(GBE_EXEC_R_DUPLICATE_INTENT); return; }
      if(m_reg.FindByIdentity(in.identity) >= 0)        { EndBar(GBE_EXEC_R_DUPLICATE_INTENT); return; }

      // Reserve the authority record BEFORE the gateway is called: an order we
      // could not track must never exist, and a full registry refuses here,
      // before anything leaves the terminal. Reserve() is the single capacity
      // gate: it refuses (and counts the refusal) when no slot is free, so the
      // registry's own full_refusals counter matches what the log reports.
      const int slot = m_reg.Reserve(in.identity, symbol_hash, gw.Magic(), (int)in.direction,
                                     in.volume, gw.Kind(), bar, TimeCurrent());
      if(slot < 0)                                      { EndBar(GBE_EXEC_R_REGISTRY_FULL); return; }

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
         // A refusal that came with a ticket keeps it only when no other live
         // reservation owns it: two reservations never share one ticket.
         const ulong tk = (ack.ticket != 0 && !m_reg.TicketHeld(ack.ticket, slot)) ? ack.ticket : (ulong)0;
         // A refused attempt is remembered too: a gateway that already saw this
         // intent (a preflight refusal included) must never see it again.
         m_ledger.Remember(in.identity, bar);
         m_last = Store(in, stf, why, tk, 0.0, bar, gw.Kind());
         m_reg.SetOutcome(slot, tk, stf, why, 0.0, m_last, m_j[m_last].id);
         Mirror(slot);
         EndBar(why);                                  // counts the reason and mixes the bar
         return;
      }

      // The broker's own retcode decides the state whenever there is one; the
      // gateway's fill price is only the fallback for gateways without retcodes.
      ENUM_GBE_TXN_STATE st = GBE_TXN_ACCEPTED;
      if(ack.code != 0)                    st = GBE_ExecStateFromRetcode((uint)ack.code);
      else if(ack.fill_price > 0.0)        st = GBE_TXN_FILLED;
      if(ack.ok && st == GBE_TXN_REJECTED) st = GBE_TXN_ACCEPTED;

      // An accepted send we cannot identify is NOT a refusal and NOT a fill: it
      // is an UNKNOWN outcome that is never retried. This covers a missing order
      // ticket and a ticket another live reservation already owns.
      ulong tk     = ack.ticket;
      int   why_ok = GBE_EXEC_R_OK;
      if(tk == 0 || m_reg.TicketHeld(tk, slot))
      {
         tk     = 0;
         st     = GBE_TXN_UNKNOWN;
         why_ok = GBE_EXEC_R_UNKNOWN_OUTCOME;
      }
      if(st == GBE_TXN_FILLED)
      {
         m_filled++;
         if(gw.Kind() == GBE_GW_REAL) m_filled_demo++;   // a broker said so
         else                         m_filled_mock++;   // in-memory only
      }
      else if(st == GBE_TXN_PARTIAL) m_partial++;
      else if(st == GBE_TXN_UNKNOWN) m_unknown++;
      m_ledger.Remember(in.identity, bar);      // protection survives a ring wrap
      m_last = Store(in, st, why_ok, tk, ack.fill_price, bar, gw.Kind());
      m_reg.SetOutcome(slot, tk, st, why_ok, ack.fill_price, m_last, m_j[m_last].id);
      Mirror(slot);
      m_last_reason = why_ok;
      m_reason[why_ok]++;
      MixBar();
   }

   // Broker answer, routed by the EA's OnTradeTransaction. Pure mapping: no
   // I/O, no retry, no assumption that a timeout means cancelled.
   // Returns true only when the order actually changed. A ticket nobody reserved
   // is not ours to touch: no journal record and no reservation is modified.
   bool OnTradeResult(const ulong ticket, const uint retcode, const double price)
   {
      if(ticket == 0) return false;
      if(retcode == 0) return false;          // no answer in this notification: change nothing
      const int i = m_reg.FindByTicket(ticket);
      if(i < 0) return false;                 // no live reservation for this order
      ActiveOrder e;
      if(!m_reg.Get(i, e)) return false;

      e.retcode = retcode;
      const ENUM_GBE_TXN_STATE st = GBE_ExecStateFromRetcode(retcode);
      const bool same = (st == e.state);
      const bool blocked = GBE_ExecStateIsFinal(e.state) && st != GBE_TXN_FILLED && st != GBE_TXN_PARTIAL;
      m_reg.Put(i, e);
      Mirror(i);                              // the retcode itself is a diagnostic fact
      if(same || blocked) return false;

      const int why = (st == GBE_TXN_FILLED || st == GBE_TXN_PARTIAL) ? GBE_EXEC_R_OK
                    : (st == GBE_TXN_UNKNOWN) ? GBE_EXEC_R_UNKNOWN_OUTCOME
                    : GBE_EXEC_R_GATEWAY_REFUSED;
      if(!ApplyState(i, st, why, price, false))
      {
         // F1: even when the state was already final, a retcode that proves the
         // position is done releases the in-flight mark. ClearInflight removes
         // exactly one entry and only for this ticket, so a duplicate
         // notification clears nothing extra.
         if(st == GBE_TXN_FILLED || st == GBE_TXN_REJECTED || st == GBE_TXN_EXPIRED)
            ClearInflight(ticket);
         return false;
      }
      // F1: a broker confirmation for this ticket releases the in-flight mark.
      if(st == GBE_TXN_FILLED || st == GBE_TXN_REJECTED || st == GBE_TXN_EXPIRED)
         ClearInflight(ticket);
      m_last = JournalSlotOf(e);
      m_last_reason = why;
      MixBar();
      return true;
   }

   // A deal that belongs to our order is a fill FACT, not a retcode. The EA calls
   // this on TRADE_TRANSACTION_DEAL_ADD, where the notification usually carries
   // retcode 0.
   //
   // ORDER ticket vs DEAL ticket: the ORDER ticket (trans.order) selects the
   // reservation; the DEAL ticket (trans.deal) only proves the notification is
   // new. The deal ticket is checked BEFORE any volume or state is touched, and
   // the store lives in the registry, so a journal rotation cannot lose it.
   //
   // Volume: the deals are accumulated against the requested volume and the total
   // is clamped there. Anything the broker reports beyond it goes to
   // overfill_volume and is counted, never added to filled_volume.
   // A volume <= 0 cannot be accounted for: the deal is refused, not guessed.
   // A deal for a rejected order changes nothing.
   // When the per-order deal memory is full the deal is refused (never silently
   // applied) and the reservation is flagged.
   ENUM_GBE_DEAL_RESULT OnDealFill(const ulong order_ticket, const ulong deal_ticket,
                                   const double price, const double volume)
   {
      if(order_ticket == 0) { m_deal_no_order++; return GBE_DEAL_NONE; }

      const int i = m_reg.FindByTicket(order_ticket);
      if(i < 0) { m_deal_unmatched++; return GBE_DEAL_NONE; }
      ActiveOrder e;
      if(!m_reg.Get(i, e)) { m_deal_unmatched++; return GBE_DEAL_NONE; }

      // 1. duplicate first: a repeated notification never touches volume or state
      if(m_reg.SeenDeal(i, deal_ticket)) { m_deal_duplicate++; return GBE_DEAL_DUPLICATE; }

      // 2. no room to key the deal: refuse it and flag the reservation
      if(e.deal_n >= GBE_EXEC_DEAL_CAP)
      {
         e.deal_overflow = true;
         e.updated = TimeCurrent();
         m_reg.Put(i, e);
         Mirror(i);
         m_deal_refused++;
         return GBE_DEAL_REFUSED;
      }
      // A missing deal ticket is stored as 0: it still dedups a repeated
      // notification, and two distinct ticketless deals collapse into one
      // (an undercount, never an overcount). It is counted so it is visible.
      if(deal_ticket == 0) m_deal_no_ticket++;
      e.deals[e.deal_n] = deal_ticket;
      e.deal_n++;

      // 3. a refusal is not undone by a deal notification
      if(e.state == GBE_TXN_REJECTED)
      {
         m_reg.Put(i, e);
         Mirror(i);
         m_deal_refused++;
         return GBE_DEAL_REFUSED;
      }

      // 4. a volume we cannot read is not a fill
      if(!(volume > 0.0))
      {
         if(price > 0.0) e.fill_price = price;
         e.updated = TimeCurrent();
         m_reg.Put(i, e);
         Mirror(i);
         m_deal_no_volume++;
         return GBE_DEAL_REFUSED;
      }

      // 5. accumulate, clamping at the requested volume
      const double want   = e.volume;
      const double before = e.filled_volume;
      const double room   = (want > before) ? (want - before) : 0.0;
      const double take   = (volume < room) ? volume : room;
      const double excess = volume - take;

      m_deal_applied++;
      e.volume_from_deals = true;
      if(take > 0.0)
      {
         e.filled_volume = before + take;
         if(e.filled_volume > want) e.filled_volume = want;   // never above the request
      }
      if(excess > 0.0)
      {
         if(e.overfill_volume <= 0.0) m_overfilled++;         // once per reservation
         e.overfill_volume += excess;
         m_overfill_volume += excess;
      }

      const bool full = (want > 0.0) && ((e.filled_volume + 1e-8) >= want);
      const ENUM_GBE_TXN_STATE st = full ? GBE_TXN_FILLED : GBE_TXN_PARTIAL;
      const bool changed = (e.state != st);

      if(price > 0.0) e.fill_price = price;
      e.updated = TimeCurrent();
      m_reg.Put(i, e);
      if(!changed)
      {
         Mirror(i);                           // same stage: volume and price only
      }
      else if(ApplyState(i, st, GBE_EXEC_R_OK, price, true))   // a deal is a broker fact
      {
         m_last_reason = GBE_EXEC_R_OK;
      }
      m_last = JournalSlotOf(e);
      MixBar();
      return GBE_DEAL_APPLIED;
   }

   ExecParams Params() const { return m_p; }
   ulong Fp()        const { return m_fp; }
   long  Bars()      const { return m_bars; }
   long  Intents()   const { return m_intents; }
   long  Filled()    const { return m_filled; }
   long  FilledMock() const { return m_filled_mock; }
   long  FilledDemo() const { return m_filled_demo; }
   long  Closed()          const { return m_closed; }
   long  ClosedBySl()      const { return m_close_sl; }
   long  ClosedByTp()      const { return m_close_tp; }
   long  ClosedByTimeout() const { return m_close_timeout; }
   long  CloseFailed()     const { return m_close_failed; }
   int   CloseInflight()   const { return InflightCount(); }
   long  CloseUnconfirmed() const { return m_close_unconfirmed; }
   bool  OrphanBlocking()   const { return m_orphan_blocking; }
   void  SetOrphanBlocking(const bool on) { m_orphan_blocking = on; }
   // G1 as a predicate rather than a printed opinion: the gateway must hold no
   // position at the end of a run.
   bool  NoDanglingPositions(CGBE_Gateway &gw) const { return gw.OpenCount() == 0; }
   long  Rejected()  const { return m_rejected; }
   long  Expired()   const { return m_expired; }
   long  Overwritten() const { return m_overwritten; }
   int   JournalCount() const { return m_jn; }
   long  LedgerFloorBar() const { return m_ledger.FloorBar(); }
   long  DealApplied()   const { return m_deal_applied; }
   long  DealDuplicate() const { return m_deal_duplicate; }
   long  DealRefused()   const { return m_deal_refused; }
   long  DealUnmatched() const { return m_deal_unmatched; }
   long  DealNoOrder()   const { return m_deal_no_order; }
   long  DealNoTicket()  const { return m_deal_no_ticket; }
   long  DealNoVolume()  const { return m_deal_no_volume; }
   long  Overfilled()    const { return m_overfilled; }
   double OverfillVolume() const { return m_overfill_volume; }

   // ---- active order registry (authoritative; the journal is only a mirror) ----
   int  RegistryCapacity() const { return m_reg.Capacity(); }
   int  RegistryCount()    const { return m_reg.Count(); }
   int  RegistryOpen()     const { return m_reg.OpenCount(); }
   long RegistryReserved() const { return m_reg.Reserved(); }
   long RegistryReleased() const { return m_reg.Released(); }
   long RegistryFullRefusals() const { return m_reg.Full(); }
   long RegistryDuplicates()   const { return m_reg.Duplicate(); }
   long RegistryPeak()     const { return m_reg.Peak(); }
   int  RegistrySlotOfTicket(const ulong ticket) const { return m_reg.FindByTicket(ticket); }
   int  RegistrySlotOfIdentity(const ulong identity) const { return m_reg.FindByIdentity(identity); }
   bool RegistryAt(const int slot, ActiveOrder &out) const { return m_reg.Get(slot, out); }
   bool RegistryEntry(const ulong ticket, ActiveOrder &out) const
   {
      const int i = m_reg.FindByTicket(ticket);
      return (i >= 0) ? m_reg.Get(i, out) : false;
   }
   bool RegistryReleasable(const int slot) const { return m_reg.Releasable(slot); }
   int  RegistryReleaseTerminal() { return m_reg.ReleaseTerminal(); }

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
