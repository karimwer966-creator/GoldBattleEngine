//+------------------------------------------------------------------+
//| AnalysisTypes.mqh                                                |
//| GoldBattleEngine - Analysis layer: types shared by every module  |
//|                                                                  |
//| ANALYSIS ONLY. Nothing in this file is included by the execution |
//| path, and nothing here may reference CTradeExecutor, OrderIntent |
//| or CGBE_Gateway.                                                 |
//|                                                                  |
//| Every numeric enum value below is written to CSV and compared in |
//| tests, so values are APPEND ONLY. Insert a name in the middle and |
//| every historical CSV changes meaning.                            |
//+------------------------------------------------------------------+
#ifndef GBE_ANALYSIS_TYPES_MQH
#define GBE_ANALYSIS_TYPES_MQH

#include "../Core/Types.mqh"

// ---------------------------------------------------------------------------
// Zone kinds. Append only.
// ---------------------------------------------------------------------------
enum ENUM_GBE_ZONE_KIND
{
   GBE_ZONE_NONE       = 0,
   GBE_ZONE_FVG_BULL   = 1,
   GBE_ZONE_FVG_BEAR   = 2,
   GBE_ZONE_OB_BULL    = 3,
   GBE_ZONE_OB_BEAR    = 4,
   GBE_ZONE_SWING_HIGH = 5,
   GBE_ZONE_SWING_LOW  = 6,
   GBE_ZONE_EQ_HIGH    = 7,    // equal highs: a liquidity pool above
   GBE_ZONE_EQ_LOW     = 8,
   GBE_ZONE_PDH        = 9,    // previous day high
   GBE_ZONE_PDL        = 10,
   GBE_ZONE_SESSION_HIGH = 11,
   GBE_ZONE_SESSION_LOW  = 12
};

// ---------------------------------------------------------------------------
// Zone state. One enum across all kinds, because the renderer and the CSV need
// a single uniform column. The meaning differs per kind, and Plan §3.3 pins the
// difference per kind; the transitions are asserted per kind in the tests.
// Append only.
// ---------------------------------------------------------------------------
enum ENUM_GBE_ZONE_STATE
{
   GBE_ZS_FRESH       = 0,   // untouched since creation
   GBE_ZS_TOUCHED     = 1,   // price entered; zone still valid
   GBE_ZS_MITIGATED   = 2,   // the reaction the zone predicted has happened
   GBE_ZS_SWEPT       = 3,   // liquidity taken: wick beyond, close back inside
   GBE_ZS_INVALIDATED = 4,   // closed fully through; the zone is dead
   GBE_ZS_EXPIRED     = 5    // older than cfg.max_age_bars
};

// Primary drawing timeframe. The plan restricts the choice to these two: the
// higher timeframes only vote in confluence, they are never drawn.
enum ENUM_GBE_ANALYSIS_TF_MODE
{
   GBE_ATF_M5  = 0,
   GBE_ATF_M15 = 1
};

// Session, for the liquidity module. Append only.
enum ENUM_GBE_SESSION
{
   GBE_SESS_NONE    = 0,
   GBE_SESS_ASIA    = 1,
   GBE_SESS_LONDON  = 2,
   GBE_SESS_NEWYORK = 3,
   GBE_SESS_CLOSED  = 4        // outside all configured windows
};

// Structure events. BOS and CHoCH are the only two that matter for Phase 1;
// NONE is the default and must never be confused with a zero-initialised value.
enum ENUM_GBE_STRUCTURE_EVENT
{
   GBE_SE_NONE  = 0,   // no break
   GBE_SE_BOS   = 1,   // break of structure: break WITH the trend
   GBE_SE_CHOCH = 2    // change of character: break AGAINST the trend
};

// Trend direction used by structure classification and confluence voting.
enum ENUM_GBE_TREND
{
   GBE_TREND_NONE = 0,
   GBE_TREND_UP   = 1,
   GBE_TREND_DOWN = 2
};

// ---------------------------------------------------------------------------
// One detected zone.
//
// low/high are the price band in the symbol's own units (XAUUSD: dollars).
// `side` follows the existing project convention ENUM_GBE_SIDE from Types.mqh:
//   GBE_SIDE_BUY  (+1) = bullish zone, the level below price
//   GBE_SIDE_SELL (-1) = bearish zone, the level above price
// ---------------------------------------------------------------------------
struct AnalysisZone
{
   ulong               id;            // monotonic per engine instance; ties broken by this
   ENUM_GBE_ZONE_KIND  kind;
   ENUM_GBE_ZONE_STATE state;
   ENUM_GBE_SIDE       side;
   double              low;
   double              high;
   double              strength;      // 0..100, see GBE_ConfluenceScore
   int                 touches;       // how many bars entered the band
   int                 created_bar;   // primary-TF bar index at creation
   datetime            created_time;
   int                 swept_by;      // bar index of the sweep, -1 if none
   double              fill_ratio;    // FVG only: 0.0 open .. 1.0 fully filled
   bool                from_sweep;    // this zone is linked to a liquidity sweep

   void Reset()
   {
      id = 0;
      kind = GBE_ZONE_NONE;
      state = GBE_ZS_FRESH;
      side = GBE_SIDE_NONE;
      low = 0.0;
      high = 0.0;
      strength = 0.0;
      touches = 0;
      created_bar = -1;
      created_time = 0;
      swept_by = -1;
      fill_ratio = 0.0;
      from_sweep = false;
   }

   // A zone is usable only if its band is ordered and non-degenerate. Enforced
   // everywhere rather than trusted, because a low > high band silently breaks
   // every containment test downstream.
   bool Valid() const
   {
      return low < high && high > 0.0 && created_bar >= 0;
   }

   double Width() const { return high - low; }

   bool Contains(const double price) const
   {
      return price >= low && price <= high;
   }
};

// ---------------------------------------------------------------------------
// Names, for the log and the CSV. Never used for logic.
// ---------------------------------------------------------------------------
string GBE_ZoneKindName(const ENUM_GBE_ZONE_KIND k)
{
   switch(k)
   {
      case GBE_ZONE_FVG_BULL:      return "FVG_BULL";
      case GBE_ZONE_FVG_BEAR:      return "FVG_BEAR";
      case GBE_ZONE_OB_BULL:       return "OB_BULL";
      case GBE_ZONE_OB_BEAR:       return "OB_BEAR";
      case GBE_ZONE_SWING_HIGH:    return "SWING_HIGH";
      case GBE_ZONE_SWING_LOW:     return "SWING_LOW";
      case GBE_ZONE_EQ_HIGH:       return "EQ_HIGH";
      case GBE_ZONE_EQ_LOW:        return "EQ_LOW";
      case GBE_ZONE_PDH:           return "PDH";
      case GBE_ZONE_PDL:           return "PDL";
      case GBE_ZONE_SESSION_HIGH:  return "SESSION_HIGH";
      case GBE_ZONE_SESSION_LOW:   return "SESSION_LOW";
      default:                     return "NONE";
   }
}

string GBE_ZoneStateName(const ENUM_GBE_ZONE_STATE s)
{
   switch(s)
   {
      case GBE_ZS_FRESH:       return "FRESH";
      case GBE_ZS_TOUCHED:     return "TOUCHED";
      case GBE_ZS_MITIGATED:   return "MITIGATED";
      case GBE_ZS_SWEPT:       return "SWEPT";
      case GBE_ZS_INVALIDATED: return "INVALIDATED";
      case GBE_ZS_EXPIRED:     return "EXPIRED";
      default:                 return "UNKNOWN";
   }
}

string GBE_SessionName(const ENUM_GBE_SESSION s)
{
   switch(s)
   {
      case GBE_SESS_ASIA:    return "ASIA";
      case GBE_SESS_LONDON:  return "LONDON";
      case GBE_SESS_NEWYORK: return "NEWYORK";
      case GBE_SESS_CLOSED:  return "CLOSED";
      default:               return "NONE";
   }
}

string GBE_StructureEventName(const ENUM_GBE_STRUCTURE_EVENT e)
{
   switch(e)
   {
      case GBE_SE_BOS:   return "BOS";
      case GBE_SE_CHOCH: return "CHOCH";
      default:           return "NONE";
   }
}

#endif
