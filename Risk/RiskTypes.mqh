//+------------------------------------------------------------------+
//| RiskTypes.mqh                                                    |
//| GoldBattleEngine - Stage D (risk layer): data contract only.     |
//|                                                                  |
//| POD structures only: no string, no dynamic array, so every one   |
//| of them can be copied by value and compared field by field.      |
//|                                                                  |
//| This file contains NO trading rule and NO default that could     |
//| trade: every financial field starts at 0 / false, which the      |
//| manager treats as "not configured" and answers with a refusal.   |
//+------------------------------------------------------------------+
#ifndef GBE_RISK_TYPES_MQH
#define GBE_RISK_TYPES_MQH

#include "../Core/Types.mqh"
#include "../Intelligence/BattleCommon.mqh"   // GBE_LEVEL_RESISTANCE / GBE_LEVEL_SUPPORT, GBE_NTF

// Raised whenever Risk changes its RESULTS (not its logs).
// 1 = first version.
// 2 = v1.20.4: live account snapshot option.
// 3 = configured live spread boundary in risk evaluation.
// 4 = enforce minimum configured take-profit / stop-distance ratio.
// 5 = reject invalid executable or source-level prices explicitly.
// 6 = enforce configured daily equity-loss ceiling.
// 7 = include adverse entry-drift buffer in stop risk and reward/risk tests.
// 8 = reject unknown open exposure unconditionally; position ownership is symbol+magic.
// 9 = reject non-finite symbol specs, prices, account equity and computed cash risk.
// 10 = validate daily-deal cash classification and reject changing account totals during snapshot.
// 11 = use the most conservative valid generic/profit/loss tick value supplied by symbol metadata.
// 12 = reject inconsistency between owned position count and open-risk sum.
#define GBE_RISK_LOGIC_VERSION   12
#define GBE_RISK_MAX_EVIDENCE    8      // capacity, not a tunable
#define GBE_RISK_MAX_REASONS    25     // number of ENUM_GBE_RISK_REASON values

// F-01: what a refusal MEANS, as opposed to which guard produced it.
//
// The single rejection counter mixed four unrelated things, so a run reported
// 31,658 "risk rejections" when Risk had refused nothing at all -- every one of
// them was NO_REQUEST, i.e. no candidate ever reached the layer. A refusal
// figure is only actionable if it says which of these it is.
enum ENUM_GBE_RISK_BUCKET
{
   GBE_RB_GENUINE  = 0,   // Risk looked at a real candidate and said no
   GBE_RB_SILENCE  = 1,   // nothing to judge: the layer was never asked
   GBE_RB_INVALID  = 2,   // the request could not be evaluated at all
   GBE_RB_UNKNOWN  = 3    // evaluation blocked by missing environment data
};

// Every value of ENUM_GBE_RISK_REASON maps to exactly one bucket. Anything
// outside the table falls to SILENCE, which keeps the four buckets summing to
// the reason table even if a code is added and this function is not updated.
// GBE_RB_GENUINE deliberately lists the 13 codes the mission names; the four
// omissions it does not mention (VOLUME_ABOVE_MAX, DUPLICATE_LEVEL,
// EXPOSURE_OVER, MARGIN_OVER) are genuine refusals by the same reasoning and
// are classified as such rather than being silently dropped.
ENUM_GBE_RISK_BUCKET RiskBucketOf(const int r)
{
   switch(r)
   {
      // --- genuine: a candidate existed and a limit refused it
      case GBE_RISK_R_VOLUME_BELOW_MIN:
      case GBE_RISK_R_VOLUME_ABOVE_MAX:
      case GBE_RISK_R_VOLUME_NOT_STEP:
      case GBE_RISK_R_STOP_TOO_CLOSE:
      case GBE_RISK_R_MIN_RR:
      case GBE_RISK_R_COOLDOWN:
      case GBE_RISK_R_DUPLICATE_LEVEL:
      case GBE_RISK_R_RISK_OVER_BUDGET:
      case GBE_RISK_R_EXPOSURE_OVER:
      case GBE_RISK_R_MAX_POSITIONS:
      case GBE_RISK_R_MARGIN_OVER:
      case GBE_RISK_R_SPREAD_OVER:
      case GBE_RISK_R_DAILY_LOSS_LIMIT:
         return GBE_RB_GENUINE;

      // --- silence: the layer was never given anything to decide
      case GBE_RISK_R_OK:          // an approval is not a refusal
      case GBE_RISK_R_NO_REQUEST:
      case GBE_RISK_R_DISABLED:
         return GBE_RB_SILENCE;

      // --- invalid: the request itself is unusable
      case GBE_RISK_R_BAD_PRICE:
      case GBE_RISK_R_NOT_CONFIGURED:
      case GBE_RISK_R_NO_STOP:
      case GBE_RISK_R_BAD_SPEC:
      case GBE_RISK_R_ACCOUNT_INVALID:
         return GBE_RB_INVALID;

      // --- unknown: fail-closed on data the layer could not obtain
      case GBE_RISK_R_EXPOSURE_UNKNOWN:
      case GBE_RISK_R_DAILY_LOSS_UNKNOWN:
      case GBE_RISK_R_SPREAD_UNKNOWN:
      case GBE_RISK_R_MARGIN_UNKNOWN:
         return GBE_RB_UNKNOWN;
   }
   return GBE_RB_SILENCE;
}

string RiskBucketName(const ENUM_GBE_RISK_BUCKET b)
{
   switch(b)
   {
      case GBE_RB_GENUINE: return "refusals_genuine";
      case GBE_RB_SILENCE: return "upstream_silence";
      case GBE_RB_INVALID: return "request_invalid";
      case GBE_RB_UNKNOWN: return "env_unknown";
   }
   return "unknown_bucket";
}
#define GBE_RISK_REG_CAP        16      // duplicate-level registry capacity (fixed)

// Append-only: these numbers are printed in the log and in tests.
// Never reorder, never reuse, never change the meaning of an existing value.
enum ENUM_GBE_RISK_REASON
{
   GBE_RISK_R_OK               = 0,   // approved
   GBE_RISK_R_DISABLED         = 1,   // layer switched off
   GBE_RISK_R_NO_REQUEST       = 2,   // no candidate / not a directional one
   GBE_RISK_R_NOT_CONFIGURED   = 3,   // volume, budget or position cap left at 0
   GBE_RISK_R_NO_STOP          = 4,   // sl_points <= 0: risk cannot be measured
   GBE_RISK_R_BAD_SPEC         = 5,   // symbol specification unusable
   GBE_RISK_R_ACCOUNT_INVALID  = 6,   // equity <= 0
   GBE_RISK_R_VOLUME_BELOW_MIN = 7,
   GBE_RISK_R_VOLUME_ABOVE_MAX = 8,
   GBE_RISK_R_VOLUME_NOT_STEP  = 9,
   GBE_RISK_R_STOP_TOO_CLOSE   = 10,  // sl_points < broker stops level
   GBE_RISK_R_COOLDOWN         = 11,
   GBE_RISK_R_DUPLICATE_LEVEL  = 12,
   GBE_RISK_R_RISK_OVER_BUDGET = 13,
   GBE_RISK_R_MAX_POSITIONS    = 14,
   GBE_RISK_R_MARGIN_UNKNOWN   = 15,  // margin check on, margin required unknown
   GBE_RISK_R_MARGIN_OVER      = 16,
   GBE_RISK_R_EXPOSURE_OVER    = 17,  // optional cumulative budget exceeded
   GBE_RISK_R_EXPOSURE_UNKNOWN = 18,  // open exposure not safely known
   GBE_RISK_R_SPREAD_UNKNOWN   = 19,  // configured spread gate, quote unavailable
   GBE_RISK_R_SPREAD_OVER      = 20,  // current spread exceeds configured maximum
   GBE_RISK_R_MIN_RR           = 21,  // configured minimum reward/risk not met
   GBE_RISK_R_BAD_PRICE        = 22,  // executable or source level price is invalid
   GBE_RISK_R_DAILY_LOSS_UNKNOWN = 23, // configured daily loss gate, snapshot unavailable
   GBE_RISK_R_DAILY_LOSS_LIMIT   = 24  // daily equity drawdown reached configured limit
};

// Everything the risk maths needs from the symbol. Filled by CRiskAdapter
// (platform reads) or by a test. valid=false means "unknown" -> refusal.
struct SymbolSpec
{
   double point;          // SYMBOL_POINT
   double tick_size;      // SYMBOL_TRADE_TICK_SIZE
   double tick_value;     // max(generic, profit, loss) tick value, account currency per lot
   double contract_size;  // SYMBOL_TRADE_CONTRACT_SIZE (diagnostic here)
   double volume_min;     // SYMBOL_VOLUME_MIN
   double volume_max;     // SYMBOL_VOLUME_MAX
   double volume_step;    // SYMBOL_VOLUME_STEP
   int    digits;         // SYMBOL_DIGITS
   int    stops_level;    // SYMBOL_TRADE_STOPS_LEVEL (points)
   int    freeze_level;   // SYMBOL_TRADE_FREEZE_LEVEL (points, diagnostic)
   double spread_points;  // refreshed bid/ask spread for gating; symbol property otherwise
   bool   valid;

   void Reset()
   {
      point = 0.0; tick_size = 0.0; tick_value = 0.0; contract_size = 0.0;
      volume_min = 0.0; volume_max = 0.0; volume_step = 0.0;
      digits = 0; stops_level = 0; freeze_level = 0;
      spread_points = 0.0; valid = false;
   }

   // Structural usability of the specification, nothing else.
   bool Ok() const
   {
      return valid && MathIsValidNumber(point) && MathIsValidNumber(tick_size) &&
             MathIsValidNumber(tick_value) && MathIsValidNumber(volume_min) &&
             MathIsValidNumber(volume_max) && MathIsValidNumber(volume_step) &&
             point > 0.0 && tick_size > 0.0 && tick_value > 0.0 &&
             volume_min > 0.0 && volume_max >= volume_min && volume_step > 0.0;
   }
};

// A snapshot, not a live account: the manager never asks the terminal.
struct AccountSnapshot
{
   double   equity;
   double   balance;
   double   margin_free;
   double   margin_required;   // 0 = unknown (only used when max_margin_pct > 0)
   int      open_positions;
   double   open_risk_money;   // -1 = unknown; sum of the open stops' risk
   int      open_risk_unknown; // positions whose risk could not be computed
   double   daily_loss_money;  // current-day net loss; overnight floating gains never offset losses
   bool     daily_loss_valid;  // false if server clock/history could not establish the value
   datetime server_time;       // informational and freshness evidence

   void Reset()
   {
      equity = 0.0; balance = 0.0; margin_free = 0.0; margin_required = 0.0;
      open_positions = 0;
      open_risk_money = -1.0;
      open_risk_unknown = 0;
      daily_loss_money = 0.0;
      daily_loss_valid = false;
      server_time = 0;
   }
};

// What the integration layer copies out of DecisionResult. Risk does not
// include DecisionEngine.mqh: the dependency direction is Decision -> Risk.
struct RiskRequest
{
   bool              has_candidate;
   ENUM_GBE_DECISION direction;    // GBE_BUY / GBE_SELL only
   ENUM_TIMEFRAMES   tf;
   int               kind;         // GBE_LEVEL_RESISTANCE / GBE_LEVEL_SUPPORT
   double            price;        // executable entry estimate
   double            level_price;  // source battle level, retained for duplicate detection
   datetime          bar_time;
   ulong             story_first_id;
   ulong             story_last_id;
   int               evidence_count;
   ulong             evidence[GBE_RISK_MAX_EVIDENCE];

   void Reset()
   {
      has_candidate = false;
      direction = GBE_WATCH;
      tf = PERIOD_CURRENT;
      kind = 0;
      price = 0.0;
      level_price = 0.0;
      bar_time = 0;
      story_first_id = 0;
      story_last_id = 0;
      evidence_count = 0;
      ArrayInitialize(evidence, 0);
   }
};

// Every financial field is the owner's. Zero means "not set" and is refused,
// never replaced by a "sensible" default.
struct RiskParams
{
   bool   enabled;
   double volume_lots;      // > 0 required
   int    sl_points;        // > 0 required (a stop is mandatory)
   int    tp_points;        // 0 = no target (allowed, never used in the maths)
   double max_risk_money;   // > 0 required, account currency, per trade
   double max_open_risk_money; // 0 = gate off; else cumulative budget
   int    max_positions;    // > 0 required
   double max_margin_pct;   // 0 = margin check off; (0,1] otherwise
   double max_spread_points; // 0 = spread check off; DEMO execution must configure > 0
   double min_rr;            // 0 = RR gate off; DEMO execution must configure > 0
   double max_daily_loss_money; // 0 = daily equity-loss gate off; DEMO execution must configure > 0
   int    entry_slippage_buffer_points; // conservative adverse entry drift used in risk and RR math
   int    dup_window_bars;  // 0 = duplicate filter off
   int    cooldown_bars;    // 0 = no cooldown

   void Reset()
   {
      enabled = false;
      volume_lots = 0.0;
      sl_points = 0;
      tp_points = 0;
      max_risk_money = 0.0;
      max_open_risk_money = 0.0;
      max_positions = 0;
      max_margin_pct = 0.0;
      max_spread_points = 0.0;
      min_rr = 0.0;
      max_daily_loss_money = 0.0;
      entry_slippage_buffer_points = 0;
      dup_window_bars = 0;
      cooldown_bars = 0;
   }

   // Refuses impossible values only. "Zero" is a valid state (it means
   // not configured) and yields an explicit refusal reason, not an Init error.
   bool Valid() const
   {
      if(!MathIsValidNumber(volume_lots) || !(volume_lots >= 0.0)) return false;
      if(!(sl_points >= 0))        return false;
      if(!(tp_points >= 0))        return false;
      if(!MathIsValidNumber(max_risk_money) || !(max_risk_money >= 0.0)) return false;
      if(!MathIsValidNumber(max_open_risk_money) || !(max_open_risk_money >= 0.0)) return false;
      if(!(max_positions >= 0))    return false;
      if(!MathIsValidNumber(max_margin_pct) || !(max_margin_pct >= 0.0) || max_margin_pct > 1.0) return false;
      if(!MathIsValidNumber(max_spread_points) || !(max_spread_points >= 0.0)) return false;
      if(!MathIsValidNumber(min_rr) || !(min_rr >= 0.0)) return false;
      if(!MathIsValidNumber(max_daily_loss_money) || !(max_daily_loss_money >= 0.0)) return false;
      if(!(entry_slippage_buffer_points >= 0)) return false;
      if(!(dup_window_bars >= 0))  return false;
      if(!(cooldown_bars >= 0))    return false;
      return true;
   }
};

// The only output of this layer. No order type, no magic, no broker field:
// turning this into an order is Stage E's job and it must refuse, not guess.
struct RiskResult
{
   bool              approved;
   int               reason;        // ENUM_GBE_RISK_REASON
   ENUM_GBE_DECISION direction;
   ENUM_TIMEFRAMES   tf;
   int               kind;
   double            price;
   double            level_price;
   double            volume;
   double            sl_price;
   double            tp_price;
   double            risk_money;
   double            risk_pct;
   double            margin_required;
   datetime          bar_time;
   ulong             story_first_id;
   ulong             story_last_id;
   int               evidence_count;
   ulong             evidence[GBE_RISK_MAX_EVIDENCE];

   void Reset()
   {
      approved = false;
      reason = GBE_RISK_R_OK;
      direction = GBE_WATCH;
      tf = PERIOD_CURRENT;
      kind = 0;
      price = 0.0;
      level_price = 0.0;
      volume = 0.0;
      sl_price = 0.0;
      tp_price = 0.0;
      risk_money = 0.0;
      risk_pct = 0.0;
      margin_required = 0.0;
      bar_time = 0;
      story_first_id = 0;
      story_last_id = 0;
      evidence_count = 0;
      ArrayInitialize(evidence, 0);
   }
};

#endif
