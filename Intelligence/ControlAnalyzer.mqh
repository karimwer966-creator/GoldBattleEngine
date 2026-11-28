//+------------------------------------------------------------------+
//| ControlAnalyzer.mqh                                              |
//| GoldBattleEngine - Control Analyzer                               |
//|                                                                  |
//| Reads ONLY recorded battle events (Attack/Defense/Break/Rejection|
//| ). No raw candles, no indicators. Everything is recomputable from |
//| EventStore.                                                       |
//|                                                                  |
//| Per-event contribution:                                           |
//|   c = side_sign * type_weight * tf_weight * strength              |
//| side_sign: +1 BUY / -1 SELL (side is the actor; see BattleTracker)|
//| Score = sum(c) / sum(|c|) in [-1, +1]; 0 when window is empty.    |
//|                                                                  |
//| Window (logic version 2): the last `window_bars` CLOSED M5 bars,  |
//| counted by OnBar calls (not by seconds). Weekend gaps therefore   |
//| do not empty the window. An event is stamped with the bar being   |
//| closed at the moment OnEvent is called (m_bar + 1); e.time is only|
//| recorded for window_start. Contract: feed the events of a bar     |
//| BEFORE calling OnBar for that bar. The classification is          |
//| path-dependent (hysteresis), so reproduction must call OnBar once |
//| per bar in the same order.                                        |
//| Version 1 (time-based window N*300 s) is superseded.              |
//| No dynamic allocation in the per-bar path (fixed ring).           |
//|                                                                  |
//| Per-timeframe output (diagnostic, does not feed the decision):    |
//|   score_tf[k] = sum(c) / sum(|c|) over events of timeframe k only |
//|   count_tf[k] = events of timeframe k inside the window           |
//|   k: 0=D1 1=H4 2=H1 3=M15 4=M5. Note: w_tf cancels inside         |
//|   score_tf (it scales numerator and denominator equally); type    |
//|   weights do not cancel. Added without changing the logic version:|
//|   score/control are unchanged.                                    |
//|                                                                  |
//| Classification (input threshold + hysteresis):                     |
//|   BUYERS: score >=  threshold + hysteresis                        |
//|   SELLERS: score <= -threshold - hysteresis                       |
//|   exit to CONTESTED when score falls inside threshold - hysteresis|
//|                                                                  |
//| ALL weights and thresholds are technical placeholders. They are   |
//| NOT calibrated on gold and are inputs by design.                  |
//|                                                                  |
//| Output carries: score, classification, event_count, the ids of    |
//| the (up to GBE_CONTROL_MAX_IDS most recent) contributing events,  |
//| first_id/last_id of ALL events in the window, and per-tf values.  |
//+------------------------------------------------------------------+
#ifndef GBE_CONTROL_ANALYZER_MQH
#define GBE_CONTROL_ANALYZER_MQH
#include "../Core/Types.mqh"
#define GBE_CONTROL_CAPACITY 1024
#define GBE_CONTROL_MAX_IDS    32
#define GBE_CONTROL_NTF         5   // 0=D1 1=H4 2=H1 3=M15 4=M5
// Must be raised whenever the Control logic changes its results.
// 1 = time-based window, 2 = bar-count window + first_id/last_id.
// (per-tf fields were added under version 2 without changing results)
#define GBE_CONTROL_LOGIC_VERSION 2
enum ENUM_GBE_CONTROL
  {
   GBE_CONTROL_CONTESTED = 0,
   GBE_CONTROL_BUYERS    = 1,
   GBE_CONTROL_SELLERS   = -1
  };
struct ControlParams
  {
   int      window_bars;
   double   w_attack;
   double   w_defense;
   double   w_break;
   double   w_rejection;
   double   w_d1;
   double   w_h4;
   double   w_h1;
   double   w_m15;
   double   w_m5;
   double   contested_threshold;
   double   hysteresis;
   void Reset()
     {
      window_bars = 0;
      w_attack = w_defense = w_break = w_rejection = 0.0;
      w_d1 = w_h4 = w_h1 = w_m15 = w_m5 = 0.0;
      contested_threshold = 0.0;
      hysteresis = 0.0;
     }
   bool Valid() const
     {
      if(window_bars < 1) return false;
      if(!(w_attack >= 0.0) || !(w_defense >= 0.0) || !(w_break >= 0.0) || !(w_rejection >= 0.0)) return false;
      if(!(w_d1 >= 0.0) || !(w_h4 >= 0.0) || !(w_h1 >= 0.0) || !(w_m15 >= 0.0) || !(w_m5 >= 0.0)) return false;
      if(!(contested_threshold >= 0.0) || !(hysteresis >= 0.0)) return false;
      return true;
     }
  };
struct ControlResult
  {
   double            score;        // [-1, +1]
   ENUM_GBE_CONTROL  control;      // CONTESTED / BUYERS / SELLERS
   int               event_count;  // events inside the window
   int               ids_count;    // carried ids (<= GBE_CONTROL_MAX_IDS)
   ulong             ids[GBE_CONTROL_MAX_IDS];
   ulong             first_id;     // oldest event id in the window (0 when empty)
   ulong             last_id;      // newest event id in the window (0 when empty)
   datetime          window_start; // time of oldest event still inside (0 when empty)
   double            score_tf[GBE_CONTROL_NTF]; // per-timeframe score (diagnostic)
   int               count_tf[GBE_CONTROL_NTF]; // per-timeframe event count
   void Reset()
     {
      score = 0.0;
      control = GBE_CONTROL_CONTESTED;
      event_count = 0;
      ids_count = 0;
      ArrayInitialize(ids, 0);
      first_id = 0;
      last_id = 0;
      window_start = 0;
      ArrayInitialize(score_tf, 0.0);
      ArrayInitialize(count_tf, 0);
     }
  };
struct GBE_ControlPoint
  {
   ulong    id;
   datetime t;       // event time (informational)
   long     bar;     // bar stamp used by the window
   int      tfi;     // timeframe index 0..GBE_CONTROL_NTF-1
   double   contrib;
   double   abs_c;
  };
class CControlAnalyzer
  {
   ControlParams    m_p;
   GBE_ControlPoint m_pts[GBE_CONTROL_CAPACITY];
   int              m_head;
   int              m_count;
   double           m_sum;
   double           m_sum_abs;
   double           m_sum_tf[GBE_CONTROL_NTF];
   double           m_sum_abs_tf[GBE_CONTROL_NTF];
   int              m_cnt_tf[GBE_CONTROL_NTF];
   int              m_overflow;
   int              m_skipped;
   int              m_expired;     // always 0 since logic version 2 (kept for API compatibility)
   long             m_bar;         // number of OnBar calls so far
   datetime         m_last_time;   // last time passed by the caller (diagnostic only)
   ENUM_GBE_CONTROL m_state;
   ControlResult    m_result;
   double TypeWeight(const ENUM_GBE_EVENT_TYPE type) const
     {
      switch(type)
        {
         case GBE_EVT_ATTACK:    return m_p.w_attack;
         case GBE_EVT_DEFENSE:   return m_p.w_defense;
         case GBE_EVT_BREAK:     return m_p.w_break;
         case GBE_EVT_REJECTION: return m_p.w_rejection;
         default:                return -1.0;
        }
     }
   double TfWeight(const ENUM_TIMEFRAMES tf) const
     {
      switch(tf)
        {
         case PERIOD_D1:  return m_p.w_d1;
         case PERIOD_H4:  return m_p.w_h4;
         case PERIOD_H1:  return m_p.w_h1;
         case PERIOD_M15: return m_p.w_m15;
         case PERIOD_M5:  return m_p.w_m5;
         default:         return -1.0;
        }
     }
   int TfIndex(const ENUM_TIMEFRAMES tf) const
     {
      switch(tf)
        {
         case PERIOD_D1:  return 0;
         case PERIOD_H4:  return 1;
         case PERIOD_H1:  return 2;
         case PERIOD_M15: return 3;
         case PERIOD_M5:  return 4;
         default:         return -1;
        }
     }
   void DropOldest()
     {
      const int k = m_pts[m_head].tfi;
      m_sum     -= m_pts[m_head].contrib;
      m_sum_abs -= m_pts[m_head].abs_c;
      m_sum_tf[k]     -= m_pts[m_head].contrib;
      m_sum_abs_tf[k] -= m_pts[m_head].abs_c;
      m_cnt_tf[k]--;
      if(m_cnt_tf[k] == 0) { m_sum_tf[k] = 0.0; m_sum_abs_tf[k] = 0.0; }   // no float drift on an empty timeframe
      m_head     = (m_head + 1) % GBE_CONTROL_CAPACITY;
      m_count--;
     }
   // drop every event whose bar stamp is <= cutoff_bar
   void EvictUpTo(const long cutoff_bar)
     {
      while(m_count > 0 && m_pts[m_head].bar <= cutoff_bar) DropOldest();
     }
  public:
   CControlAnalyzer() { Reset(); }
   bool Init(const ControlParams &p) { if(!p.Valid()) return false; m_p = p; Reset(); return true; }
   void Reset()
     {
      m_head = 0; m_count = 0; m_sum = 0.0; m_sum_abs = 0.0;
      ArrayInitialize(m_sum_tf, 0.0);
      ArrayInitialize(m_sum_abs_tf, 0.0);
      ArrayInitialize(m_cnt_tf, 0);
      m_overflow = 0; m_skipped = 0; m_expired = 0;
      m_bar = 0; m_last_time = 0;
      m_state = GBE_CONTROL_CONTESTED;
      m_result.Reset();
     }
   // Feed an event of the bar that is about to be closed (call BEFORE OnBar).
   bool OnEvent(const MarketEvent &e, const datetime now)
     {
      m_last_time = now;
      const double tw = TypeWeight(e.type);
      const double fw = TfWeight(e.tf);
      if(tw < 0.0 || fw < 0.0) { m_skipped++; return false; }
      if(e.side != GBE_SIDE_BUY && e.side != GBE_SIDE_SELL) { m_skipped++; return false; }
      if(e.strength < 0.0) { m_skipped++; return false; }
      const long cur = m_bar + 1;
      EvictUpTo(cur - (long)m_p.window_bars);
      if(m_count == GBE_CONTROL_CAPACITY) { DropOldest(); m_overflow++; }
      const int idx = (m_head + m_count) % GBE_CONTROL_CAPACITY;
      const int k = TfIndex(e.tf);   // valid: fw >= 0 above guarantees a known timeframe
      m_pts[idx].id      = e.id;
      m_pts[idx].t       = e.time;
      m_pts[idx].bar     = cur;
      m_pts[idx].tfi     = k;
      m_pts[idx].contrib = ((e.side == GBE_SIDE_BUY) ? 1.0 : -1.0) * tw * fw * e.strength;
      m_pts[idx].abs_c   = MathAbs(m_pts[idx].contrib);
      m_count++;
      m_sum     += m_pts[idx].contrib;
      m_sum_abs += m_pts[idx].abs_c;
      m_sum_tf[k]     += m_pts[idx].contrib;
      m_sum_abs_tf[k] += m_pts[idx].abs_c;
      m_cnt_tf[k]++;
      return true;
     }
   // Close one bar: advance the bar counter, evict, classify.
   void OnBar(const datetime now)
     {
      m_bar++;
      m_last_time = now;
      EvictUpTo(m_bar - (long)m_p.window_bars);
      double s = 0.0;
      if(m_sum_abs > 1e-12) s = m_sum / m_sum_abs;
      const double th = m_p.contested_threshold;
      const double hy = m_p.hysteresis;
      ENUM_GBE_CONTROL st = m_state;
      if(st == GBE_CONTROL_BUYERS)
        {
         if(s <= -(th + hy)) st = GBE_CONTROL_SELLERS;
         else if(s < (th - hy)) st = GBE_CONTROL_CONTESTED;
        }
      else if(st == GBE_CONTROL_SELLERS)
        {
         if(s >= (th + hy)) st = GBE_CONTROL_BUYERS;
         else if(s > -(th - hy)) st = GBE_CONTROL_CONTESTED;
        }
      else
        {
         if(s >= (th + hy)) st = GBE_CONTROL_BUYERS;
         else if(s <= -(th + hy)) st = GBE_CONTROL_SELLERS;
        }
      m_state = st;
      m_result.control = st;
      m_result.score = s;
      m_result.event_count = m_count;
      m_result.window_start = (m_count > 0) ? m_pts[m_head].t : 0;
      m_result.first_id = (m_count > 0) ? m_pts[m_head].id : 0;
      m_result.last_id  = (m_count > 0) ? m_pts[(m_head + m_count - 1) % GBE_CONTROL_CAPACITY].id : 0;
      for(int k = 0; k < GBE_CONTROL_NTF; k++)
        {
         m_result.count_tf[k] = m_cnt_tf[k];
         m_result.score_tf[k] = (m_sum_abs_tf[k] > 1e-12) ? (m_sum_tf[k] / m_sum_abs_tf[k]) : 0.0;
        }
      int cnt = 0;
      for(int i = m_count - 1; i >= 0 && cnt < GBE_CONTROL_MAX_IDS; i--)
        {
         const int idx = (m_head + i) % GBE_CONTROL_CAPACITY;
         m_result.ids[cnt++] = m_pts[idx].id;
        }
      for(int i = 0; i < cnt / 2; i++)
        {
         const ulong tmp = m_result.ids[i];
         m_result.ids[i] = m_result.ids[cnt - 1 - i];
         m_result.ids[cnt - 1 - i] = tmp;
        }
      for(int i = cnt; i < GBE_CONTROL_MAX_IDS; i++) m_result.ids[i] = 0;
      m_result.ids_count = cnt;
     }
   ControlResult Result() const { return m_result; }
   int  Count()    const { return m_count; }
   int  Overflow() const { return m_overflow; }
   int  Skipped()  const { return m_skipped; }
   int  Expired()  const { return m_expired; }   // always 0 (logic version >= 2)
   long Bars()     const { return m_bar; }
   datetime LastTime() const { return m_last_time; }
   ENUM_GBE_CONTROL State() const { return m_state; }
   // Direct recomputation, no ring and no incremental eviction.
   // bars[i] = bar stamp of events[i] (1-based, same convention as the
   // incremental path); now_bar = bar index being closed.
   // Window = bars in (now_bar - window_bars, now_bar].
   // control is classified in ONE step starting from CONTESTED, so it equals
   // the incremental result only when hysteresis history does not matter.
   static bool Recompute(const ControlParams &p, const MarketEvent &events[], const long &bars[],
                         const long now_bar, ControlResult &out)
     {
      CControlAnalyzer a;
      if(!a.Init(p)) return false;
      const int n = ArraySize(events);
      if(ArraySize(bars) != n) return false;
      const long lo = now_bar - (long)p.window_bars;
      bool ok[];
      ArrayResize(ok, n);
      int m = 0;
      for(int i = 0; i < n; i++)
        {
         ok[i] = false;
         const double tw = a.TypeWeight(events[i].type);
         const double fw = a.TfWeight(events[i].tf);
         if(tw < 0.0 || fw < 0.0) continue;
         if(events[i].side != GBE_SIDE_BUY && events[i].side != GBE_SIDE_SELL) continue;
         if(events[i].strength < 0.0) continue;
         if(bars[i] <= lo || bars[i] > now_bar) continue;
         ok[i] = true;
         m++;
        }
      int skip = (m > GBE_CONTROL_CAPACITY) ? (m - GBE_CONTROL_CAPACITY) : 0;
      out.Reset();
      ulong kept_ids[];
      ArrayResize(kept_ids, m - skip);
      double sum = 0.0, sum_abs = 0.0;
      double sum_tf[GBE_CONTROL_NTF], sabs_tf[GBE_CONTROL_NTF];
      ArrayInitialize(sum_tf, 0.0);
      ArrayInitialize(sabs_tf, 0.0);
      int kept = 0;
      for(int i = 0; i < n; i++)
        {
         if(!ok[i]) continue;
         if(skip > 0) { skip--; continue; }
         const double c = ((events[i].side == GBE_SIDE_BUY) ? 1.0 : -1.0)
                          * a.TypeWeight(events[i].type) * a.TfWeight(events[i].tf) * events[i].strength;
         sum += c;
         sum_abs += MathAbs(c);
         const int k = a.TfIndex(events[i].tf);
         sum_tf[k]  += c;
         sabs_tf[k] += MathAbs(c);
         out.count_tf[k]++;
         if(kept == 0) { out.window_start = events[i].time; out.first_id = events[i].id; }
         kept_ids[kept++] = events[i].id;
        }
      out.event_count = kept;
      out.score = (sum_abs > 1e-12) ? sum / sum_abs : 0.0;
      for(int k = 0; k < GBE_CONTROL_NTF; k++)
         out.score_tf[k] = (sabs_tf[k] > 1e-12) ? sum_tf[k] / sabs_tf[k] : 0.0;
      const int cnt = (kept < GBE_CONTROL_MAX_IDS) ? kept : GBE_CONTROL_MAX_IDS;
      for(int j = 0; j < cnt; j++) out.ids[j] = kept_ids[kept - cnt + j];
      out.ids_count = cnt;
      if(kept > 0) out.last_id = kept_ids[kept - 1];
      const double th = p.contested_threshold;
      const double hy = p.hysteresis;
      if(out.score >= th + hy)       out.control = GBE_CONTROL_BUYERS;
      else if(out.score <= -(th + hy)) out.control = GBE_CONTROL_SELLERS;
      else                             out.control = GBE_CONTROL_CONTESTED;
      return true;
     }
  };
#endif