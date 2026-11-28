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

class CTradeExecutor
{
private:
   ExecParams  m_p;
   Transaction m_j[GBE_EXEC_JOURNAL_CAP];
   int         m_jn;            // slots ever written (<= capacity)
   int         m_jhead;         // next write slot
   long        m_overwritten;   // writes that replaced an older slot
   long        m_bars;
   long        m_intents;       // intents handed to a gateway
   long        m_filled;
   long        m_rejected;
   long        m_expired;
   long        m_reason[GBE_EXEC_MAX_REASONS];
   ulong       m_seq;           // transaction id sequence
   int         m_last;          // journal slot written this bar, -1 = none
   int         m_last_reason;
   ulong       m_fp;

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
   }

   void EndBar(const int reason)
   {
      m_last_reason = reason;
      m_reason[reason]++;
      MixBar();
   }

   // Aging out a transaction also releases it at the gateway; a failed cancel
   // is ignored on purpose (the transaction is already expired and MAX_OPEN
   // keeps protecting us).
   void ExpireOld(const long bar, CGBE_Gateway &gw)
   {
      if(m_p.timeout_bars <= 0) return;
      for(int i = 0; i < m_jn; i++)
      {
         if(m_j[i].state != GBE_TXN_PENDING && m_j[i].state != GBE_TXN_SENT &&
            m_j[i].state != GBE_TXN_ACCEPTED) continue;
         if((bar - m_j[i].bar_index) < (long)m_p.timeout_bars) continue;
         if(m_j[i].ticket != 0)
         {
            GatewayAck c;
            c.Reset();
            gw.Cancel(m_j[i].ticket, c);
         }
         m_j[i].state = GBE_TXN_EXPIRED;
         m_j[i].reason = GBE_EXEC_R_TIMEOUT;
         m_expired++;
         m_reason[GBE_EXEC_R_TIMEOUT]++;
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
             const ulong ticket, const double fill, const long bar)
   {
      const int idx = m_jhead;
      if(m_jn >= GBE_EXEC_JOURNAL_CAP) m_overwritten++;
      m_j[idx].Reset();
      m_j[idx].id = ++m_seq;
      m_j[idx].intent = in;
      m_j[idx].state = st;
      m_j[idx].reason = reason;
      m_j[idx].ticket = ticket;
      m_j[idx].fill_price = fill;
      m_j[idx].bar_time = in.bar_time;
      m_j[idx].bar_index = bar;
      m_jhead = (m_jhead + 1) % GBE_EXEC_JOURNAL_CAP;
      if(m_jn < GBE_EXEC_JOURNAL_CAP) m_jn++;
      return idx;
   }

public:
   CTradeExecutor() { m_p.Reset(); Reset(); }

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
      m_intents = 0;
      m_filled = 0;
      m_rejected = 0;
      m_expired = 0;
      ArrayInitialize(m_reason, 0);
      m_seq = 0;
      m_last = -1;
      m_last_reason = GBE_EXEC_R_OK;
      ResetHash();
   }

   // One call per closed bar, after CRiskManager::Evaluate for the same bar.
   void OnBar(const RiskResult &risk, CGBE_Gateway &gw, const ulong symbol_hash)
   {
      m_bars++;
      const long bar = m_bars - 1;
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

      if(!m_p.enabled)                                  { EndBar(GBE_EXEC_R_DISABLED); return; }
      if(!risk.approved)                                { EndBar(GBE_EXEC_R_NO_APPROVAL); return; }
      if(m_p.max_open <= 0 || m_p.timeout_bars <= 0 || m_p.gateway == GBE_GW_NONE)
                                                        { EndBar(GBE_EXEC_R_NOT_CONFIGURED); return; }
      if(gw.Kind() != m_p.gateway)                      { EndBar(GBE_EXEC_R_GATEWAY_MISMATCH); return; }
      if(in.direction != GBE_BUY && in.direction != GBE_SELL)
                                                        { EndBar(GBE_EXEC_R_BAD_INTENT); return; }
      if(!(in.volume > 0.0) || !(in.price > 0.0) || !(in.sl_price > 0.0))
                                                        { EndBar(GBE_EXEC_R_BAD_INTENT); return; }
      if(gw.OpenCount() >= m_p.max_open)                { EndBar(GBE_EXEC_R_MAX_OPEN); return; }
      if(DuplicateFound(in, bar))                       { EndBar(GBE_EXEC_R_DUPLICATE_INTENT); return; }

      m_intents++;
      GatewayAck ack;
      ack.Reset();
      if(!gw.Send(in, ack))
      {
         const int why = (ack.reason == GBE_EXEC_R_OK) ? GBE_EXEC_R_GATEWAY_REFUSED : ack.reason;
         m_rejected++;
         m_last = Store(in, GBE_TXN_REJECTED, why, ack.ticket, 0.0, bar);
         EndBar(why);                                  // counts the reason and mixes the bar
         return;
      }

      ENUM_GBE_TXN_STATE st = GBE_TXN_ACCEPTED;
      if(ack.fill_price > 0.0)
      {
         st = GBE_TXN_FILLED;
         m_filled++;
      }
      m_last = Store(in, st, GBE_EXEC_R_OK, ack.ticket, ack.fill_price, bar);
      m_last_reason = GBE_EXEC_R_OK;
      m_reason[GBE_EXEC_R_OK]++;
      MixBar();
   }

   ExecParams Params() const { return m_p; }
   ulong Fp()        const { return m_fp; }
   long  Bars()      const { return m_bars; }
   long  Intents()   const { return m_intents; }
   long  Filled()    const { return m_filled; }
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
