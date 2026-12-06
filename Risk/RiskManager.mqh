//+------------------------------------------------------------------+
//| RiskManager.mqh                                                  |
//| GoldBattleEngine - Stage D (risk layer), pure logic.             |
//|                                                                  |
//| One call per closed bar, AFTER the decision of that bar.         |
//| Reads nothing but its inputs: a RiskRequest (copied out of       |
//| DecisionResult by the caller), a SymbolSpec and an               |
//| AccountSnapshot. No terminal call, no clock, no allocation,      |
//| no event written, no id consumed.                                |
//|                                                                  |
//| The layer answers two things only: APPROVED (with the exact      |
//| numbers the owner's inputs imply) or REFUSED (with one reason    |
//| code). It never invents a volume, a stop, a budget or a cap:     |
//| a missing input is a refusal, not a default.                     |
//|                                                                  |
//| Fixed check order (see docs/DESIGN_STAGE_D.md section 3); any    |
//| change to it changes results and must raise the logic version.   |
//+------------------------------------------------------------------+
#ifndef GBE_RISK_MANAGER_MQH
#define GBE_RISK_MANAGER_MQH

#include "RiskTypes.mqh"

class CRiskManager
{
private:
   RiskParams   m_p;
   RiskResult   m_result;
   long         m_bars;
   long         m_approved;
   long         m_rejected;                  // legacy sum; see Rejected()
   // F-01: the four buckets. Total, so every EndBar() lands in exactly one.
   long         m_genuine;
   long         m_silence;
   long         m_invalid;
   long         m_unknown;
   long         m_counted;                   // refusals actually counted (bars - approved)
   long         m_double_count;              // refused second EndBar() for one bar (must stay 0)
   long         m_reason[GBE_RISK_MAX_REASONS];
   long         m_last_ok_bar;      // -1 = none yet
   ulong        m_fp;

   // Duplicate-level registry: fixed array, oldest dropped when full.
   ENUM_TIMEFRAMES m_reg_tf[GBE_RISK_REG_CAP];
   int             m_reg_kind[GBE_RISK_REG_CAP];
   double          m_reg_price[GBE_RISK_REG_CAP];
   long            m_reg_bar[GBE_RISK_REG_CAP];
   int             m_reg_n;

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

   void MixU(const ulong v)
   {
      m_fp ^= v;
      m_fp *= (ulong)1099511628211;
   }

   void MixBar()
   {
      MixU((ulong)(uint)GBE_RISK_LOGIC_VERSION);
      MixU(m_result.approved ? (ulong)1 : (ulong)0);
      MixU((ulong)(uint)m_result.reason);
      MixU((ulong)(uint)(m_result.direction + 1));
      MixU((ulong)(uint)(TfIndex(m_result.tf) + 1));
      MixU((ulong)(uint)(m_result.kind + 2));
      MixU((ulong)(long)MathRound(m_result.volume * 1000000.0));
      MixU((ulong)(long)MathRound(m_result.risk_money * 100.0));
      MixU((ulong)m_approved);
      MixU((ulong)m_bars);
   }

   void ResetHash()
   {
      m_fp = (((ulong)0xCBF29CE4) << 32) | (ulong)0x84222325;   // FNV-1a 64 basis
      MixU((ulong)(uint)GBE_RISK_LOGIC_VERSION);
      MixU(m_p.enabled ? (ulong)1 : (ulong)0);
      MixU((ulong)(long)MathRound(m_p.volume_lots * 1000000.0));
      MixU((ulong)(uint)m_p.sl_points);
      MixU((ulong)(uint)m_p.tp_points);
      MixU((ulong)(long)MathRound(m_p.max_risk_money * 100.0));
      MixU((ulong)(long)MathRound(m_p.max_open_risk_money * 100.0));
      MixU((ulong)(uint)m_p.max_positions);
      MixU((ulong)(long)MathRound(m_p.max_margin_pct * 1000000.0));
      MixU((ulong)(long)MathRound(m_p.max_spread_points * 1000.0));
      MixU((ulong)(long)MathRound(m_p.min_rr * 1000000.0));
      MixU((ulong)(long)MathRound(m_p.max_daily_loss_money * 100.0));
      MixU((ulong)(uint)m_p.entry_slippage_buffer_points);
      MixU((ulong)(uint)m_p.dup_window_bars);
      MixU((ulong)(uint)m_p.cooldown_bars);
   }

   // One refusal: no partial result is left behind.
   //
   // F-01: this is the ONLY place a bar is counted, and it counts into exactly
   // one bucket derived from the reason code. Classifying here rather than at
   // the 26 call sites is what makes "no site increments two counters" true by
   // construction instead of by review.
   //
   // Double-count guard: the guard chain is exit-on-first-refusal, so a second
   // EndBar() for the same bar means a future edit dropped a `return`. That
   // would be double counting -- the exact defect the mission warns about
   // (BAD_SPEC and EXPOSURE_UNKNOWN are each reachable from two guards). It is
   // counted and refused rather than silently inflating the buckets.
   void EndBar(const int reason)
   {
      m_result.approved = false;
      m_result.reason = reason;
      m_result.volume = 0.0;
      m_result.sl_price = 0.0;
      m_result.tp_price = 0.0;
      m_result.risk_money = 0.0;
      m_result.risk_pct = 0.0;
      m_result.margin_required = 0.0;

      if(m_counted >= m_bars)
      {
         m_double_count++;
         MixBar();
         return;                               // this bar was already counted
      }
      m_reason[reason]++;
      m_rejected++;
      m_counted++;
      switch(RiskBucketOf(reason))
      {
         case GBE_RB_GENUINE: m_genuine++; break;
         case GBE_RB_SILENCE: m_silence++; break;
         case GBE_RB_INVALID: m_invalid++; break;
         case GBE_RB_UNKNOWN: m_unknown++; break;
      }
      MixBar();
   }

   void CopyEvidence(const RiskRequest &req)
   {
      const int n = (req.evidence_count < GBE_RISK_MAX_EVIDENCE) ? req.evidence_count : GBE_RISK_MAX_EVIDENCE;
      m_result.evidence_count = n;
      for(int i = 0; i < n; i++) m_result.evidence[i] = req.evidence[i];
   }


   // Nominal loss if the stop is hit. Pure arithmetic on owner inputs.
   double MoneyRisk(const double volume, const double sl_points, const SymbolSpec &spec) const
   {
      const double distance = sl_points * spec.point;
      const double ticks    = distance / spec.tick_size;
      return ticks * spec.tick_value * volume;
   }

   bool DuplicateFound(const ENUM_TIMEFRAMES tf, const int kind, const double price, const long bar) const
   {
      if(m_p.dup_window_bars <= 0) return false;
      for(int i = 0; i < m_reg_n; i++)
      {
         if(m_reg_tf[i] != tf) continue;
         if(m_reg_kind[i] != kind) continue;
         if(m_reg_price[i] != price) continue;    // exact: copied from the same story
         if(bar - m_reg_bar[i] < (long)m_p.dup_window_bars) return true;
      }
      return false;
   }

   void Register(const ENUM_TIMEFRAMES tf, const int kind, const double price, const long bar)
   {
      int idx = 0;
      if(m_reg_n < GBE_RISK_REG_CAP)
      {
         idx = m_reg_n;
         m_reg_n++;
      }
      else
      {
         for(int i = 1; i < GBE_RISK_REG_CAP; i++)
         {
            m_reg_tf[i - 1] = m_reg_tf[i];
            m_reg_kind[i - 1] = m_reg_kind[i];
            m_reg_price[i - 1] = m_reg_price[i];
            m_reg_bar[i - 1] = m_reg_bar[i];
         }
         idx = GBE_RISK_REG_CAP - 1;
      }
      m_reg_tf[idx] = tf;
      m_reg_kind[idx] = kind;
      m_reg_price[idx] = price;
      m_reg_bar[idx] = bar;
   }

public:
   CRiskManager() { m_p.Reset(); Reset(); }

   // Volume normalisation: the requested size must sit inside the broker grid
   // and on its step. It is REFUSED, never clamped. The tolerance only absorbs
   // floating-point representation (0.3 / 0.1 is not 3 exactly); it is not a
   // trading threshold and it is used nowhere else.
   static bool NormalizeVolume(const double v, const SymbolSpec &spec, double &out)
   {
      out = 0.0;
      if(!spec.Ok()) return false;
      if(!(v >= spec.volume_min) || v > spec.volume_max) return false;
      const long steps = (long)MathRound(v / spec.volume_step);
      if(steps < 1) return false;
      out = (double)steps * spec.volume_step;
      return (MathAbs(v - out) <= spec.volume_step * 1e-9);
   }

   bool Init(const RiskParams &p)
   {
      if(!p.Valid()) return false;
      m_p = p;
      Reset();
      return true;
   }

   void Reset()
   {
      m_result.Reset();
      m_bars = 0;
      m_approved = 0;
      m_rejected = 0;
      m_genuine = 0;
      m_silence = 0;
      m_invalid = 0;
      m_unknown = 0;
      m_counted = 0;
      m_double_count = 0;
      ArrayInitialize(m_reason, 0);
      m_last_ok_bar = -1;
      m_reg_n = 0;
      for(int i = 0; i < GBE_RISK_REG_CAP; i++)
      {
         m_reg_tf[i] = PERIOD_CURRENT;
         m_reg_kind[i] = 0;
         m_reg_price[i] = 0.0;
         m_reg_bar[i] = -1;
      }
      ResetHash();
   }

   // Called once per closed bar, after that bar's decision.
   void Evaluate(const RiskRequest &req, const SymbolSpec &spec, const AccountSnapshot &acct)
   {
      m_bars++;
      const long bar = m_bars - 1;

      m_result.Reset();
      m_result.bar_time = req.bar_time;
      m_result.direction = req.direction;
      m_result.tf = req.tf;
      m_result.kind = req.kind;
      m_result.price = req.price;
      m_result.level_price = req.level_price;
      m_result.story_first_id = req.story_first_id;
      m_result.story_last_id = req.story_last_id;
      CopyEvidence(req);

      // 1..2: is there anything to measure at all
      if(!m_p.enabled)                       { EndBar(GBE_RISK_R_DISABLED); return; }
      if(!req.has_candidate ||
         (req.direction != GBE_BUY && req.direction != GBE_SELL))
                                             { EndBar(GBE_RISK_R_NO_REQUEST); return; }
      if(!(req.price > 0.0) || !(req.level_price > 0.0) ||
         !MathIsValidNumber(req.price) || !MathIsValidNumber(req.level_price))
                                             { EndBar(GBE_RISK_R_BAD_PRICE); return; }
      // 3..4: the owner's own numbers must exist, a stop is mandatory
      if(m_p.volume_lots <= 0.0 || m_p.max_risk_money <= 0.0 || m_p.max_positions <= 0)
                                             { EndBar(GBE_RISK_R_NOT_CONFIGURED); return; }
      if(m_p.sl_points <= 0)                 { EndBar(GBE_RISK_R_NO_STOP); return; }
      // 5..6: the environment must be usable
      if(!spec.Ok())                         { EndBar(GBE_RISK_R_BAD_SPEC); return; }
      if(!(acct.equity > 0.0) || !MathIsValidNumber(acct.equity) || acct.open_positions < 0)
                                             { EndBar(GBE_RISK_R_ACCOUNT_INVALID); return; }
      // Unknown or internally inconsistent position exposure is never treated
      // as zero, even when the optional cumulative cash-risk ceiling is disabled.
      if(acct.open_risk_unknown != 0 || !(acct.open_risk_money >= 0.0) ||
         !MathIsValidNumber(acct.open_risk_money) ||
         (acct.open_positions == 0 && acct.open_risk_money != 0.0) ||
         (acct.open_positions > 0 && !(acct.open_risk_money > 0.0)))
                                             { EndBar(GBE_RISK_R_EXPOSURE_UNKNOWN); return; }
      if(m_p.max_daily_loss_money > 0.0)
      {
         if(!acct.daily_loss_valid || !(acct.daily_loss_money >= 0.0))
                                             { EndBar(GBE_RISK_R_DAILY_LOSS_UNKNOWN); return; }
         if(acct.daily_loss_money >= m_p.max_daily_loss_money)
                                             { EndBar(GBE_RISK_R_DAILY_LOSS_LIMIT); return; }
      }
      // A configured spread gate requires a current, usable quote on this bar.
      if(m_p.max_spread_points > 0.0)
      {
         if(!(spec.spread_points >= 0.0))     { EndBar(GBE_RISK_R_SPREAD_UNKNOWN); return; }
         if(spec.spread_points > m_p.max_spread_points)
                                                { EndBar(GBE_RISK_R_SPREAD_OVER); return; }
      }
      // 7..9: volume validity (no clamping: a wrong volume is refused, never adjusted)
      if(m_p.volume_lots < spec.volume_min)  { EndBar(GBE_RISK_R_VOLUME_BELOW_MIN); return; }
      if(m_p.volume_lots > spec.volume_max)  { EndBar(GBE_RISK_R_VOLUME_ABOVE_MAX); return; }
      double vol = 0.0;
      if(!NormalizeVolume(m_p.volume_lots, spec, vol))
                                             { EndBar(GBE_RISK_R_VOLUME_NOT_STEP); return; }
      // 10: broker distance rules
      if((long)m_p.sl_points < (long)spec.stops_level)
                                             { EndBar(GBE_RISK_R_STOP_TOO_CLOSE); return; }
      if(m_p.min_rr > 0.0)
      {
         const double adverse = (double)m_p.entry_slippage_buffer_points;
         const double effective_reward = (double)m_p.tp_points - adverse;
         const double effective_risk = (double)m_p.sl_points + adverse;
         if(m_p.tp_points <= 0 || effective_reward <= 0.0 ||
            effective_reward / effective_risk + 1e-12 < m_p.min_rr)
                                             { EndBar(GBE_RISK_R_MIN_RR); return; }
      }
      // 11..12: frequency rules, both off by default
      if(m_p.cooldown_bars > 0 && m_last_ok_bar >= 0 &&
         (bar - m_last_ok_bar) < (long)m_p.cooldown_bars)
                                             { EndBar(GBE_RISK_R_COOLDOWN); return; }
      if(DuplicateFound(req.tf, req.kind, req.level_price, bar))
                                             { EndBar(GBE_RISK_R_DUPLICATE_LEVEL); return; }
      // 13: the owner's money budget, exact comparison (equal is accepted)
      const double risk = MoneyRisk(vol,
                                    (double)m_p.sl_points + (double)m_p.entry_slippage_buffer_points,
                                    spec);
      if(!(risk > 0.0) || !MathIsValidNumber(risk))
                                             { EndBar(GBE_RISK_R_BAD_SPEC); return; }
      if(risk > m_p.max_risk_money)          { EndBar(GBE_RISK_R_RISK_OVER_BUDGET); return; }
      // 13b: optional cumulative budget (off by default, refuses when unknown)
      if(m_p.max_open_risk_money > 0.0)
      {
         if(acct.open_risk_unknown > 0 || !(acct.open_risk_money >= 0.0))
                                             { EndBar(GBE_RISK_R_EXPOSURE_UNKNOWN); return; }
         if((acct.open_risk_money + risk) > m_p.max_open_risk_money)
                                             { EndBar(GBE_RISK_R_EXPOSURE_OVER); return; }
      }
      // 14: position cap
      if(acct.open_positions >= m_p.max_positions)
                                             { EndBar(GBE_RISK_R_MAX_POSITIONS); return; }
      // 15..16: margin, only when the owner switched it on
      if(m_p.max_margin_pct > 0.0)
      {
         if(!(acct.margin_required > 0.0))   { EndBar(GBE_RISK_R_MARGIN_UNKNOWN); return; }
         if(acct.margin_required > acct.equity * m_p.max_margin_pct)
                                             { EndBar(GBE_RISK_R_MARGIN_OVER); return; }
      }

      // Approved: every number below is a function of the inputs above.
      m_result.approved = true;
      m_result.reason = GBE_RISK_R_OK;
      m_result.volume = vol;
      m_result.risk_money = risk;
      m_result.risk_pct = risk / acct.equity;
      m_result.margin_required = acct.margin_required;
      const double dist  = (double)m_p.sl_points * spec.point;
      const double tdist = (double)m_p.tp_points * spec.point;
      if(req.direction == GBE_BUY)
      {
         m_result.sl_price = req.price - dist;
         m_result.tp_price = (m_p.tp_points > 0) ? (req.price + tdist) : 0.0;
      }
      else
      {
         m_result.sl_price = req.price + dist;
         m_result.tp_price = (m_p.tp_points > 0) ? (req.price - tdist) : 0.0;
      }
      m_approved++;
      m_reason[GBE_RISK_R_OK]++;
      m_last_ok_bar = bar;
      Register(req.tf, req.kind, req.level_price, bar);
      MixBar();
   }

   RiskResult Result() const { return m_result; }
   RiskParams Params() const { return m_p; }
   ulong Fp()    const { return m_fp; }
   long  Bars()  const { return m_bars; }
   long  Approved() const { return m_approved; }
   // Legacy accessor, kept because 12 external call sites depend on it (the
   // replay self-check at GoldBattleEngine.mq5:1234 compares it field by field,
   // TestRisk:639 asserts Approved()+Rejected()==Bars()). It is now the exact
   // sum of the four buckets, not an independent tally, so it can never drift
   // from them. For a new report use the buckets.
   long  Rejected() const { return m_genuine + m_silence + m_invalid + m_unknown; }
   long  RefusalsGenuine()  const { return m_genuine; }
   long  UpstreamSilence()  const { return m_silence; }
   long  RequestInvalid()   const { return m_invalid; }
   long  EnvUnknown()       const { return m_unknown; }
   long  DoubleCount()      const { return m_double_count; }

   // G4, as a predicate rather than a printed opinion: the four buckets must
   // account for every bar that was not approved, and nothing more.
   bool  CountersReconcile() const
   {
      if(m_double_count != 0) return false;
      if(m_genuine + m_silence + m_invalid + m_unknown != m_bars - m_approved) return false;
      return (m_bars - m_approved == m_rejected);
   }
   // G4 second half: NO_REQUEST must never be counted as a risk refusal.
   bool  NoRequestExcludedFromRefusals() const
   {
      return (m_reason[GBE_RISK_R_NO_REQUEST] <= m_silence);
   }
   long  LastOkBar() const { return m_last_ok_bar; }
   bool  Enabled() const { return m_p.enabled; }
   long  ReasonCount(const int r) const
   {
      if(r < 0 || r >= GBE_RISK_MAX_REASONS) return 0;
      return m_reason[r];
   }
};

#endif
