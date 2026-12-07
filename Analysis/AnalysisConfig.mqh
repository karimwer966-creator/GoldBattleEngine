//+------------------------------------------------------------------+
//| AnalysisConfig.mqh                                               |
//| GoldBattleEngine - Analysis layer: configuration + fingerprint    |
//|                                                                  |
//| ANALYSIS ONLY. This file does NOT modify GBE_ConfigFingerprint()  |
//| and does not touch its golden value. It adds a SEPARATE           |
//| fingerprint, because GBE_ConfigFingerprint's own comment states   |
//| that every existing default configuration -- including the 64-bit |
//| golden value asserted by TestFingerprint.mq5 -- must stay         |
//| byte-identical. Analysis parameters must not move it.             |
//+------------------------------------------------------------------+
#ifndef GBE_ANALYSIS_CONFIG_MQH
#define GBE_ANALYSIS_CONFIG_MQH

#include "AnalysisTypes.mqh"
#include "../Core/ConfigFingerprint.mqh"

// Bump when a change alters the zones produced for identical inputs.
// 1 = Phase 1 (structure, FVG, OB, liquidity)
#define GBE_ANALYSIS_LOGIC_VERSION 1

// Sentinel for "no manual override": use the runtime server offset instead.
// Any value below -840 (i.e. outside the real-world range of UTC offsets)
// means "unset", so a nonsense offset can never be mistaken for a real one.
#define GBE_ANALYSIS_OFFSET_UNSET (-841)

// ---------------------------------------------------------------------------
// Weights for the 0..100 confluence score. The values are the plan's:
//   40% impulse size in ATR, 25% higher-timeframe alignment,
//   20% freshness and touch count, 15% link to a liquidity sweep.
// Stored in a struct so they enter the fingerprint: two runs that differ only
// in weighting must not share a fingerprint.
// ---------------------------------------------------------------------------
struct AnalysisWeights
{
   double impulse;
   double htf;
   double freshness;
   double sweep;

   void Defaults()
   {
      impulse = 0.40;
      htf = 0.25;
      freshness = 0.20;
      sweep = 0.15;
   }

   void Reset() { impulse = 0.0; htf = 0.0; freshness = 0.0; sweep = 0.0; }

   double Sum() const { return impulse + htf + freshness + sweep; }

   // Weights must sum to 1.0 within 1e-3. They are NOT silently normalised:
   // a misconfigured weight is a configuration error, not something to paper
   // over, because a normalised typo is invisible forever after.
   bool Valid() const
   {
      if(impulse < 0.0 || htf < 0.0 || freshness < 0.0 || sweep < 0.0) return false;
      return MathAbs(Sum() - 1.0) <= 0.001;
   }
};

// ---------------------------------------------------------------------------
// Every threshold is an input, none is hardcoded in the detection modules.
// ---------------------------------------------------------------------------
struct AnalysisConfig
{
   bool                      enabled;
   ENUM_GBE_ANALYSIS_TF_MODE tf_mode;          // M15 default, M5 selectable

   // Structure
   int                       swing_k;          // bars required each side of a swing
   int                       max_age_bars;     // > this age => EXPIRED
   int                       max_zones;        // hard cap; eviction per plan §4.7

   // Fair value gaps
   double                    fvg_fill_tol;     // 0..1, fraction filled => MITIGATED

   // Order blocks
   int                       ob_lookback;      // bars to search back for the opposing candle
   double                    impulse_atr_ref;  // displacement of 1.0 score, in ATR
   double                    ob_mitigation_atr;// mitigation tolerance, in ATR

   // Liquidity
   double                    eq_tol_atr;       // equal highs/lows tolerance, in ATR

   // Sessions: minutes from midnight in SERVER time, and an offset override.
   int                       server_offset_override;   // GBE_ANALYSIS_OFFSET_UNSET = runtime
   int                       asia_start_min;           // 0    = 00:00
   int                       london_start_min;         // 420  = 07:00
   int                       ny_start_min;             // 720  = 12:00
   int                       session_len_min;          // 480  = 8 hours

   // Rendering budget (used in Batch 4; declared here so the fingerprint is
   // stable from the first compiled version).
   int                       max_objects;
   double                    alert_min_score;

   AnalysisWeights           weights;

   void Reset()
   {
      enabled = false;
      tf_mode = GBE_ATF_M15;
      swing_k = 0;
      max_age_bars = 0;
      max_zones = 0;
      fvg_fill_tol = 0.0;
      ob_lookback = 0;
      impulse_atr_ref = 0.0;
      ob_mitigation_atr = 0.0;
      eq_tol_atr = 0.0;
      server_offset_override = GBE_ANALYSIS_OFFSET_UNSET;
      asia_start_min = 0;
      london_start_min = 0;
      ny_start_min = 0;
      session_len_min = 0;
      max_objects = 0;
      alert_min_score = 0.0;
      weights.Reset();
   }

   // The accepted defaults. All of these are inputs at the EA level; this is
   // the value a fresh chart starts with, not a constant the code relies on.
   void Defaults()
   {
      enabled = true;
      tf_mode = GBE_ATF_M15;
      swing_k = 2;
      max_age_bars = 500;
      max_zones = 2000;
      fvg_fill_tol = 0.5;
      ob_lookback = 12;
      impulse_atr_ref = 1.5;
      ob_mitigation_atr = 0.25;
      eq_tol_atr = 0.2;
      server_offset_override = GBE_ANALYSIS_OFFSET_UNSET;
      asia_start_min = 0;         // 00:00
      london_start_min = 420;     // 07:00
      ny_start_min = 720;         // 12:00
      session_len_min = 480;      // 8 hours
      max_objects = 300;
      alert_min_score = 75.0;
      weights.Defaults();
   }

   // A config that is not Valid() must stop the engine at init with an explicit
   // log line. It is never repaired silently.
   bool Valid() const
   {
      if(swing_k < 1) return false;
      if(max_age_bars < 1) return false;
      if(max_zones < 1) return false;
      if(fvg_fill_tol < 0.0 || fvg_fill_tol > 1.0) return false;
      if(ob_lookback < 1) return false;
      if(impulse_atr_ref <= 0.0) return false;
      if(ob_mitigation_atr < 0.0) return false;
      if(eq_tol_atr < 0.0) return false;
      if(session_len_min < 1 || session_len_min > 1440) return false;
      if(asia_start_min < 0 || asia_start_min >= 1440) return false;
      if(london_start_min < 0 || london_start_min >= 1440) return false;
      if(ny_start_min < 0 || ny_start_min >= 1440) return false;
      if(max_objects < 1) return false;
      if(alert_min_score < 0.0 || alert_min_score > 100.0) return false;
      // An override must be either the sentinel or a plausible UTC offset.
      if(server_offset_override != GBE_ANALYSIS_OFFSET_UNSET &&
         (server_offset_override < -840 || server_offset_override > 840)) return false;
      if(!weights.Valid()) return false;
      return true;
   }
};

// ---------------------------------------------------------------------------
// SEPARATE fingerprint. See the file header: GBE_ConfigFingerprint() and its
// golden value are deliberately untouched.
//
// Every field that can change an emitted zone takes part. Two of them were
// added during review for exactly that reason: ob_mitigation_atr decides when a
// zone dies, and max_zones decides whether it exists at all.
// ---------------------------------------------------------------------------
ulong GBE_AnalysisFingerprint(const AnalysisConfig &c)
{
   CFingerprint f;
   f.AddInt("an_logic", GBE_ANALYSIS_LOGIC_VERSION);
   f.AddInt("an_tf", (int)c.tf_mode);
   f.AddInt("an_swing_k", c.swing_k);
   f.AddInt("an_max_age", c.max_age_bars);
   f.AddInt("an_max_zones", c.max_zones);
   f.AddDouble("an_fvg_tol", c.fvg_fill_tol);
   f.AddInt("an_ob_lookback", c.ob_lookback);
   f.AddDouble("an_impulse_atr", c.impulse_atr_ref);
   f.AddDouble("an_ob_mit_atr", c.ob_mitigation_atr);
   f.AddDouble("an_eq_tol", c.eq_tol_atr);
   f.AddInt("an_srv_off", c.server_offset_override);
   f.AddInt("an_asia", c.asia_start_min);
   f.AddInt("an_london", c.london_start_min);
   f.AddInt("an_ny", c.ny_start_min);
   f.AddInt("an_sess_len", c.session_len_min);
   f.AddInt("an_max_objs", c.max_objects);
   f.AddDouble("an_alert", c.alert_min_score);
   f.AddDouble("an_w_imp", c.weights.impulse);
   f.AddDouble("an_w_htf", c.weights.htf);
   f.AddDouble("an_w_fresh", c.weights.freshness);
   f.AddDouble("an_w_sweep", c.weights.sweep);
   return f.Value();
}

#endif
