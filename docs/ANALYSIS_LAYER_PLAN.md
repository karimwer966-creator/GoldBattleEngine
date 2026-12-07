# Analysis Layer — plan

**Status: PLAN ONLY. No code written. Awaiting approval.**

This document designs an analysis-only layer for XAUUSD: structure, FVG, order
blocks, liquidity, and approximate orderflow, rendered as zones on the chart.

## 0. Standing honesty statement

As of this commit the project has **0 executed lines and 0 executed tests**, and
G1–G7 are **CONDITIONAL PASS**.

**Nothing in this plan is compiled, and I cannot compile it.** There is no
MetaEditor in this environment. Every line of Phase 1 code I write will be
static-check level only — the same level of evidence that reported "0 findings"
on a tree which then produced 49 compiler errors.

**The compile belongs to the reviewer.** Phase 1 must be compiled in MetaEditor
by the user, who will send back the compiler output (errors *and* warnings). No
claim that Phase 1 "works", "compiles", or "is correct" will be made before that
output arrives. This is recorded here, at the top, so that no later section of
this document can be read as claiming otherwise.

This plan adds an estimated ~2,400 lines across 9 files on top of ~9,600 that
have never passed a test. That ratio is the single largest risk in this document
and is discussed in §9.

### Wording rule (binding, review item 6)

No surface — chart, panel, CSV column, log line, or code comment — may contain
the words **"buy"**, **"sell"**, or **"signal"** in an advisory sense, and no
surface may state or imply a probability of future direction.

Permitted: past statistics about zones, explicitly labelled as past.
`EQ_HIGH respected 71% of 124 occurrences (2025-01-02..2026-12-05)`.

Forbidden: `buy`, `sell`, `signal`, `long`, `short`, `bullish setup`,
`probability of up`, `expected`, `forecast`, anything conditional on the future.

**Enforcement:** the enum names already avoid this (`GBE_ZONE_FVG_BULL` describes
the gap's direction as a geometric fact, not a recommendation). The test suite
for Batch 4 and 5 includes a scanner over the format strings and CSV headers
that fails on the forbidden tokens. This is testable without a terminal, and it
is the kind of rule that silently rots without one.

## 1. Scope

**In:** closed-bar detection of market structure, fair value gaps, order blocks,
liquidity pools and sweeps; approximate orderflow from M1; a confluence score; a
chart rendering layer; CSV export; alerts.

**Primary timeframe: M15 by default**, because gold on M5 is noisy enough that
swing structure produces frequent, low-quality signals. M5 remains selectable
through `InpAnTf`. Higher timeframes (M15/H1/H4) only contribute votes to the
confluence score and are never drawn separately.

**Out:** order execution of any kind. The analysis layer never calls
`CTradeExecutor`, never constructs an `OrderIntent`, and never reaches
`CGBE_Gateway`. It emits zones and text. Execution code is not modified.

**Safe default:** with the analysis layer enabled, execution must remain
disabled. A dedicated preset will set `InpExecEnabled=false` and
`InpExecMode=GBE_EXEC_DISABLED`. This is a configuration guarantee, not a code
guarantee, and is flagged in §9.

## 2. File layout

```
Analysis/
  AnalysisTypes.mqh        enums, zone struct, config struct, weight struct
  AnalysisConfig.mqh       defaults, validation, fingerprint
  SwingStructure.mqh       swings, BOS, CHoCH            [pure]
  FairValueGap.mqh         FVG detection + fill tracking  [pure]
  OrderBlock.mqh           OB detection + mitigation      [pure]
  Liquidity.mqh            equal highs/lows, PDH/PDL, sessions, sweeps [pure]
  OrderflowApprox.mqh      approx delta, imbalance, absorption [pure]
  Confluence.mqh           score 0-100 from weighted factors [pure]
  ZoneRanking.mqh          "zones of interest" top-N ranking    [pure]
  AnalysisLedger.mqh       per-zone outcome tracking + stats    [pure core]
  AnalysisRender.mqh       chart objects, budget, panel, CSV  [impure: I/O]
  AnalysisEngine.mqh       orchestration only: owns state, calls the above
```

`Analysis/VolatilityAnalyzer.mqh` (`CIncrementalATR`) already exists and is
reused unchanged.

**Rule:** every file marked `[pure]` contains no `ObjectCreate`, no `Print`, no
`iTime`, no global variables. It takes arrays and scalars, returns results. This
is what makes them testable like `GBE_ComputeOpenBar`.

## 3. Data contracts

### 3.1 Enums

```mqh
// What a zone is. Numeric values are written to CSV: append only.
enum ENUM_GBE_ZONE_KIND
{
   GBE_ZONE_NONE = 0,
   GBE_ZONE_FVG_BULL = 1,
   GBE_ZONE_FVG_BEAR = 2,
   GBE_ZONE_OB_BULL  = 3,
   GBE_ZONE_OB_BEAR  = 4,
   GBE_ZONE_SWING_HIGH = 5,
   GBE_ZONE_SWING_LOW  = 6,
   GBE_ZONE_EQ_HIGH  = 7,   // equal highs (liquidity pool)
   GBE_ZONE_EQ_LOW   = 8,
   GBE_ZONE_PDH = 9,        // previous day high
   GBE_ZONE_PDL = 10,
   GBE_ZONE_SESSION_HIGH = 11,
   GBE_ZONE_SESSION_LOW  = 12
};

enum ENUM_GBE_ZONE_STATE
{
   GBE_ZS_FRESH = 0,        // untouched since creation
   GBE_ZS_TOUCHED = 1,      // price entered, zone still valid
   GBE_ZS_MITIGATED = 2,    // the reaction it predicted already happened
   GBE_ZS_SWEPT = 3,        // liquidity taken (wick beyond, close back inside)
   GBE_ZS_INVALIDATED = 4,  // closed fully beyond, zone is dead
   GBE_ZS_EXPIRED = 5       // older than cfg.max_age_bars
};

enum ENUM_GBE_ANALYSIS_TF_MODE { GBE_ATF_M5 = 0, GBE_ATF_M15 = 1 };
```

### 3.2 The zone struct — and why `PriceZone` cannot be reused as-is

`PriceZone` (`DataStructures/ZoneIndex.mqh`) carries
`{id, low, high, strength, side, created}`. It has **no state, no kind, and no
timeframe**. Adding those fields would change a struct that
`Intelligence/LevelBook.mqh` and `CZoneIndex` already depend on, in a layer this
plan is forbidden to touch.

**Correction (review item 2).** An earlier report of mine said `CZoneIndex`
gives "O(log n) add/remove/query". That was wrong, and the source says so:

| Operation | Actual complexity | Evidence |
|---|---|---|
| `Query` | **O(log n + k)** | binary search via `LowerBoundLow`, then a bounded forward scan |
| `Add` | **O(n)** | `LowerBoundLow` is O(log n), then a shift loop `for(i=m_count; i>pos; i--)` moves every later element |
| `RemoveAt` | **O(n)** | same shift loop |
| `RemoveById` | **O(n)** lookup + O(n) shift | linear scan for the id, then `RemoveAt` |

The file's own header comment states this correctly: *"Query: O(log n + k).
Add/Remove: O(n) بسبب الإزاحة"* — **the header was right and my summary was
wrong.** Only the query is logarithmic; every mutation is linear in the number
of zones, because the array is kept sorted by `low` and insertion shifts.

That distinction matters for the decision. A read-mostly use (query by price)
would justify reuse. Zone detection is **write-heavy**: every bar can create or
invalidate several zones, and each mutation is O(n). At a few hundred zones this
is fine; at thousands it is not.

**Decision:** a new `AnalysisZone` is defined in `Analysis/`, and `CZoneIndex`
is **not used in Phase 1** — for two independent reasons: the `PriceZone`
payload is fixed at `{id, low, high, strength, side, created}` with no
state/kind/timeframe, and its O(n) mutation cost is wrong for a write-heavy
producer. Reuse is revisited in Phase 2 only if profiling shows the zone count
stays small enough that O(n) mutation is irrelevant.

```mqh
struct AnalysisZone
{
   ulong               id;          // monotonic per engine instance
   ENUM_GBE_ZONE_KIND  kind;
   ENUM_GBE_ZONE_STATE state;
   // side uses the existing project enum ENUM_GBE_SIDE (Types.mqh).
   // GBE_SIDE_BUY (+1)  = zone sits below price; the gap/OB formed upward
   // GBE_SIDE_SELL (-1) = zone sits above price; the gap/OB formed downward
   // These are the existing enum's identifiers, not advice. Renaming them would
   // touch Types.mqh and every execution-side consumer, so they stay as-is and
   // the renderer never prints the raw enum name.
   ENUM_GBE_SIDE       side;
   double              low;
   double              high;
   double              strength;    // 0..100, see §3.4
   int                 touches;     // how many times price entered
   int                 created_bar; // primary-TF bar index at creation
   datetime            created_time;
   int                 swept_by;    // bar index of the sweep, -1 if none
   double              fill_ratio;  // FVG only: 0.0 open .. 1.0 fully filled
   bool                from_sweep;  // links this zone to a liquidity sweep
   ENUM_GBE_SESSION    session;     // session of CREATION, not of testing
};

// Outcome is deliberately NOT a field on AnalysisZone: it is derived from the
// zone plus the bar history (GBE_ZoneOutcome, §4.8). Storing it would let the
// zone and its own verdict drift apart after a partial update.
```

### 3.3 State transitions

States are **per-kind**, because the same word means different things. This
table is the contract, and each row is a test.

| Kind | FRESH → | → MITIGATED | → INVALIDATED | → SWEPT |
|---|---|---|---|---|
| FVG | price has not re-entered the gap | price filled ≥ `cfg.fvg_fill_tol` (default 0.5) of the gap | price closed fully through the far edge | — |
| OB | price has not returned since the impulse | price returned into the OB and the reaction completed | close beyond the OB's far edge | — |
| EQ_HIGH / EQ_LOW | pool untouched | — | price closed through the level | wick beyond level, close back inside |
| PDH / PDL / SESSION_* | level not yet tested | price touched and held | closed through | wick beyond, close back inside |
| SWING_HIGH / SWING_LOW | not revisited | touched and respected | closed beyond | — |

`EXPIRED` is orthogonal: any zone whose
`current_bar - created_bar > cfg.max_age_bars` moves to `EXPIRED` regardless of
prior state, unless it is already `INVALIDATED`.

### 3.4 Strength formula (0–100)

Exactly the weights specified, in a struct so they enter the fingerprint:

```mqh
struct AnalysisWeights
{
   double impulse;   // 0.40 - impulse size measured in ATR
   double htf;       // 0.25 - higher-timeframe alignment
   double freshness; // 0.20 - freshness and touch count
   double sweep;     // 0.15 - link to a liquidity sweep
};
```

```
strength = 100 * ( w.impulse   * impulse_score
                 + w.htf       * htf_score
                 + w.freshness * fresh_score
                 + w.sweep     * sweep_score )
```

Each sub-score is clamped to `[0,1]` before weighting, so the result cannot
exceed 100 even if the weights are misconfigured:

- `impulse_score = clamp(|move| / (cfg.impulse_atr_ref * atr), 0, 1)` — a move
  of `impulse_atr_ref` ATR or more scores 1.0.
- `htf_score = agreeing_htf_count / htf_count` over M15/H1/H4 direction votes.
- `fresh_score = 1/(1+touches)` decayed by age: `* (1 - min(age/max_age,1))`.
- `sweep_score = 1.0` if `from_sweep`, else `0.0`.

Weights are validated to sum to 1.0 (±0.001) or `Valid()` returns false and the
engine refuses to start with an explicit log line. **They are not silently
normalised** — a misconfigured weight is a configuration error, not something to
paper over.

## 4. Pure functions and what each test asserts

### 4.1 SwingStructure.mqh

```mqh
// A bar is a swing high if its high exceeds every high within `k` bars either
// side. Ties are NOT swings (strict inequality), documented because it halves
// the count on flat gold tape and is the difference between two plausible specs.
bool GBE_IsSwingHigh(const MqlRates &r[], const int n, const int i, const int k);

bool GBE_IsSwingLow(const MqlRates &r[], const int n, const int i, const int k);

// Confirmed swings only: requires k bars to the right, so the newest k bars can
// never be swings. This is what keeps the detector from repainting.
int GBE_CollectSwings(const MqlRates &r[], const int n, const int k,
                      int &highs[], int &lows[]);

// BOS = close beyond the last swing in the direction of the current trend.
// CHoCH = close beyond the last opposing swing. Both are evaluated at bar `i`
// using only bars <= i.
ENUM_GBE_STRUCTURE_EVENT GBE_ClassifyBreak(const double close, const double last_swing_high,
                                           const double last_swing_low, const int trend);
```

**Tests must assert:**
- `GBE_IsSwingHigh` on a hand-built 5-bar series with a clear peak → true at the peak.
- Equal highs → **false** (ties are not swings) — this is the spec decision, not an accident.
- `GBE_CollectSwings` never returns an index in `[n-k, n-1]` — no repaint.
- `GBE_ClassifyBreak`: close between swings → NONE; close above last swing high with trend up → BOS; with trend down → CHoCH.
- Boundary: close exactly equal to the swing level → NONE (strict).

### 4.2 FairValueGap.mqh

```mqh
// Bullish FVG over bars (i, i+1, i+2): the gap between high[i] and low[i+2]
// when low[i+2] > high[i]. Bearish is the mirror.
bool GBE_DetectFVG(const MqlRates &r[], const int n, const int i,
                   ENUM_GBE_ZONE_KIND &kind, double &low, double &high);

// How much of the gap has been filled by bars (i+3 .. j). 0.0 = open,
// 1.0 = fully filled. Clamped.
double GBE_FvgFillRatio(const double gap_low, const double gap_high,
                        const MqlRates &r[], const int from, const int to);
```

**Tests must assert:**
- Three ascending bars forming a gap → bull FVG with the exact expected low/high.
- A gap of width 0 (low[i+2] == high[i]) → **not** an FVG (strict).
- `GBE_FvgFillRatio` on a gap never revisited → 0.0; on a gap fully traversed → 1.0; on a half-traversed gap → within 1e-9 of the expected fraction.
- Fill ratio is monotonic non-decreasing as the window grows.

### 4.3 OrderBlock.mqh

```mqh
// The last opposing candle before an impulse that broke structure at `break_bar`.
// Bullish OB = last bearish candle before a bullish BOS.
bool GBE_FindOrderBlock(const MqlRates &r[], const int n, const int break_bar,
                        const ENUM_GBE_SIDE impulse_dir, const double atr,
                        const double impulse_atr_ref,
                        int &ob_bar, double &ob_low, double &ob_high);

// OB mitigation, defined numerically so it can be asserted (review item B).
// Returns true when the OB has been mitigated at bar j, given that the OB was
// already entered at some bar <= j:
//   entry  : the bar's [low,high] intersects [ob_low, ob_high]
//   exit   : a later bar CLOSES beyond the OB's far edge, on the OB's own side,
//            by at least tol_points = ob_mitigation_atr * atr
// A bullish OB (far edge = ob_low) is mitigated by a close <= ob_low - tol.
// A bearish OB (far edge = ob_high) is mitigated by a close >= ob_high + tol.
// A close merely beyond the edge without the tolerance is NOT mitigation --
// that is noise around the level, and the tolerance is the whole point.
bool GBE_ObMitigated(const MqlRates &r[], const int j, const double ob_low,
                     const double ob_high, const ENUM_GBE_SIDE side,
                     const double atr, const double ob_mitigation_atr,
                     const bool already_entered);
```

**Tests must assert:**
- A synthetic series with one bearish candle, then three strong bullish candles that close above the prior swing high → OB found at the bearish candle with its exact low/high.
- Impulse smaller than `impulse_atr_ref * atr` → **no** OB (the displacement requirement).
- No opposing candle within `cfg.ob_lookback` → false, not a guess.
- **Mitigation (review item B), four cases:**
  - never entered → false (`already_entered == false`)
  - entered, price closes 0.5 × tol beyond the far edge → **false** (below tolerance)
  - entered, price closes exactly 1.0 × tol beyond → **true** (boundary)
  - entered, price closes 3 × tol beyond → true
  - entered, price closes beyond the *near* edge only → false (wrong side)

### 4.4 Liquidity.mqh

```mqh
// Equal highs/lows: two swing points within cfg.eq_tol_atr * atr of each other.
int GBE_FindEqualLevels(const double &points[], const int n, const double tol,
                        double &level, int &first_bar, int &second_bar);

// PDH/PDL from the previous completed day, given day-boundary bars.
bool GBE_PrevDayExtremes(const MqlRates &d1[], const int n, double &pdh, double &pdl);

// Session window, in SERVER time, from a bar time plus an offset that the caller
// supplies. PURE: the offset is a parameter, never read from the terminal here.
// No M1 is needed: the boundary is computed from the timestamp directly.
bool GBE_SessionOf(const datetime bar_time, const int server_offset_min,
                   const int asia_start_min, const int london_start_min,
                   const int ny_start_min, ENUM_GBE_SESSION &which);

// Impure, ONE place only: derive the current server-vs-GMT offset in minutes.
// Brokers shift between GMT+2 and GMT+3 at the US DST changeover, so a constant
// is wrong for roughly half the year. TimeCurrent()-TimeGMT() is the live truth.
int GBE_ServerOffsetMinutes(const datetime server_now, const datetime gmt_now);

// Offset selection: override wins when cfg.server_offset_override >= -840,
// otherwise the runtime value is used. Pure, so the precedence is testable.
int GBE_ResolveOffset(const int override_min, const int runtime_min);

// Sweep: wick beyond `level` but close back on the original side.
bool GBE_IsSweep(const MqlRates &bar, const double level, const ENUM_GBE_SIDE side);
```

**Tests must assert:**
- Two swing highs 0.2 ATR apart → equal level found; 0.9 ATR apart → not.
- `GBE_PrevDayExtremes` ignores the still-forming current day.
- `GBE_SessionOf` with explicit offsets → the boundary the config says, not the one the server happens to use. Cases written in both +2 and +3.
- **DST boundary (review item A):** the same UTC bar time, passed twice with
  `server_offset_min = 120` and then `180`, crosses a session boundary in one
  case and not the other. The test asserts both outcomes explicitly, proving the
  offset is honoured rather than assumed.
- `GBE_ServerOffsetMinutes` with `gmt_now = server_now - 10800` → 180; with
  `- 7200` → 120. Boundary: identical timestamps → 0.
- `GBE_ResolveOffset`: override `-841` (sentinel) → runtime value; override
  `120` with runtime `180` → **120** (override wins). Tested, because silent
  precedence bugs here put every session boundary an hour out.
- `GBE_IsSweep`: high above level but close below → true; high above and close above → false (that is a break, not a sweep).

### 4.5 Confluence.mqh

```mqh
double GBE_ConfluenceScore(const AnalysisZone &z, const AnalysisWeights &w,
                           const double impulse_atr, const double htf_agree_ratio,
                           const int age_bars, const double max_age_bars);
```

**Tests must assert:**
- All sub-scores 1.0 with weights summing to 1.0 → exactly 100.0.
- All sub-scores 0.0 → exactly 0.0.
- Clamping: a sub-score of 5.0 cannot push the result above 100.
- Weights not summing to 1.0 → `Valid()` false, and the score function is never reached (tested at the config layer).

### 4.6 OrderflowApprox.mqh (Phase 2)

```mqh
// Approximate delta from M1 bars. EVERY surface that prints this must carry
// the literal token "delta=APPROX". This is a naming contract, not a comment:
// a test greps the format strings for it.
double GBE_ApproxDelta(const MqlRates &m1[], const int from, const int to);

double GBE_ApproxImbalance(const MqlRates &m1[], const int i);
bool   GBE_AbsorptionAt(const MqlRates &m1[], const int from, const int to,
                        const double zone_low, const double zone_high,
                        const double atr, double &absorbed_ratio);
```

### 4.7 Zone store and eviction contract (review item C)

The in-memory zone array is capped by `cfg.max_zones`. When a new zone would
exceed the cap, exactly one zone is evicted first. The order is a total order,
fully specified, because "evict the weakest" alone is ambiguous when two zones
tie:

```mqh
// Returns the index to evict, or -1 if the store is not full.
// Eviction order (first match wins, evaluated in this sequence):
//   1. state == EXPIRED,            tie-break: oldest created_bar, then lowest id
//   2. state == INVALIDATED,        tie-break: oldest created_bar, then lowest id
//   3. state == MITIGATED,          tie-break: lowest strength, then oldest, then id
//   4. state == SWEPT,              tie-break: lowest strength, then oldest, then id
//   5. state == TOUCHED,            tie-break: lowest strength, then oldest, then id
//   6. state == FRESH,              tie-break: lowest strength, then oldest, then id
// A FRESH zone is evicted only when every other state is absent. That ordering
// is deliberate: an untouched zone is the one still waiting to be traded from.
int GBE_EvictionVictim(const AnalysisZone &z[], const int n, const int cap);
```

Ties are broken by `id` last, and `id` is monotonic, so the ordering is **total**
and the victim is deterministic. Two runs over the same bars evict the same
zones — which is what makes the test meaningful.

**Tests must assert:**
- Under capacity → `-1`.
- Store full with one EXPIRED and one FRESH → the EXPIRED one is evicted,
  regardless of strength (state outranks strength).
- Two EXPIRED zones with different `created_bar` → the older one goes.
- Two EXPIRED zones with the *same* `created_bar` → the lower `id` goes
  (this is the tie-break that makes the order total).
- All six states present → the sequence 1→6 is respected.
- Only FRESH zones → lowest strength is evicted; equal strength → oldest.
- Determinism: running the same input twice returns the same index.

### 4.8 AnalysisLedger.mqh — zone accountability (review item 1)

**Why this exists.** Without it, the 40/25/20/15 weights are numbers we invented
and never checked. The ledger does not tune them — it only measures. A weight
change without ledger data is a guess; with ledger data it is a decision.

Every zone gets exactly one deferred outcome, assigned when it can no longer
change. The rules:

```mqh
enum ENUM_GBE_ZONE_OUTCOME
{
   GBE_OUT_PENDING   = 0,   // still live, nothing decided
   GBE_OUT_RESPECTED = 1,   // price tested the band and moved away from it
   GBE_OUT_BROKEN    = 2,   // price closed through the far edge
   GBE_OUT_ABANDONED = 3    // expired without being tested
};
```

Terminal definition table — this is the contract, and every row is a test:

| Kind | RESPECTED when | BROKEN when | ABANDONED when |
|---|---|---|---|
| FVG | price entered the gap then closed back outside it, toward the origin side | close fully beyond the far edge (fill_ratio == 1.0) | `created_bar + max_age` reached with fill_ratio == 0 |
| OB | price entered the OB band, then closed beyond the OB's **near** edge (the reaction side) | close beyond the far edge by ≥ `ob_mitigation_atr × ATR` | aged out, never entered |
| EQ_HIGH / EQ_LOW | the pool was tapped (swept) within the tolerance and price closed back inside | close beyond by ≥ `eq_tol_atr × ATR` | aged out untouched |
| PDH / PDL / SESSION_* | touched and held (close back inside) | closed through | aged out untouched |
| SWING_HIGH / SWING_LOW | touched and held | closed beyond | aged out untouched |

`RESPECTED` requires the zone to have been **tested**. A zone nobody touched is
`ABANDONED`, never `RESPECTED` — otherwise the respect rate is inflated by
zones that never did anything, which is the single easiest way to produce a
flattering statistic that means nothing.

```mqh
// Pure: assign a terminal outcome from the zone's own history. Returns
// GBE_OUT_PENDING while the zone is still live.
ENUM_GBE_ZONE_OUTCOME GBE_ZoneOutcome(const AnalysisZone &z, const int current_bar,
                                      const double atr, const double ob_mitigation_atr);

// Pure: aggregate counters over an array. No globals, no state.
struct LedgerStats
{
   int    total;          // zones counted
   int    respected;
   int    broken;
   int    abandoned;
   int    pending;
   double respect_rate;   // respected / (respected + broken), -1 when undefined
   double break_rate;
   void   Reset();
   bool   Valid() const;
};

// respect_rate is -1.0 when respected+broken == 0. It is NOT 0.0 and NOT 1.0:
// a rate over a zero denominator is undefined, and printing 0% would read as
// "never respected" when the truth is "never tested".
bool GBE_LedgerStats(const AnalysisZone &z[], const int n,
                     LedgerStats &out);

// Per-kind totals and per-session (creation session) breakdown. Fixed-size
// output arrays indexed by the enum values, so a new kind cannot silently
// land in a wrong bucket.
bool GBE_LedgerStatsByKind(const AnalysisZone &z[], const int n,
                           LedgerStats &out, const int kind_index);
bool GBE_LedgerStatsBySession(const AnalysisZone &z[], const int n,
                              LedgerStats &out, const int session_index);
```

**Tests must assert:**
- A zone never touched, aged out → `ABANDONED`, and the aggregate
  `respect_rate` is **-1.0** when it is the only zone (undefined, not 0%).
- A zone entered and closed back outside → `RESPECTED`.
- A zone closed fully through → `BROKEN`, and `fill_ratio == 1.0` for an FVG.
- Still live and inside `max_age` → `PENDING`, excluded from all rates.
- `respect_rate == respected / (respected + broken)` exactly, on a hand-built
  mix of 3 respected and 1 broken → 0.75.
- By-kind partition sums to the total (no zone counted twice, none missed).
- By-session partition sums to the total.
- Determinism: same input twice → identical stats.

**Explicitly NOT in scope:** using these statistics to adjust the weights. The
ledger measures; a human decides. The plan states this so that a future session
does not "close the loop" by auto-tuning, which would make every historical
statistic invalid the moment the weights moved.

### 4.9 ZoneRanking.mqh — "zones of interest" (review item 2)

A pure ranking so the dashboard answers "what matters right now" without the
user reading a chart full of rectangles.

```mqh
struct RankedZone
{
   ulong  zone_id;
   double distance_atr;   // |price - nearest zone edge| / atr, >= 0
   double score;          // the zone's confluence score, 0..100
   double rank_value;     // the combined value the sort uses
   int    rank;           // 1..N, 1 = highest
};

// Returns the top `max_n` zones by the rule below. Ties are broken as specified.
int GBE_RankZones(const AnalysisZone &z[], const int n,
                  const double price, const double atr,
                  const int max_n, RankedZone &out[]);
```

**The ranking rule, exactly:**

```
distance_atr = (price < z.low)  ? (z.low  - price) / atr
             : (price > z.high) ? (price - z.high) / atr
             : 0.0                                  // price is inside the zone

rank_value   = score + proximity_bonus
proximity_bonus = 100.0 * (1.0 - min(distance_atr / cfg.rank_max_distance_atr, 1.0))

Sort descending by rank_value.
```

So a zone at zero distance gets `score + 100`, and a zone at or beyond
`rank_max_distance_atr` gets `score + 0`. The score is the dominant term
(0..100) and proximity is a bounded 0..100 bonus, which means a weak nearby zone
(say 20 + 95 = 115) can outrank a strong distant one (90 + 5 = 95). That is
deliberate: a zone 40 ATR away is not actionable today regardless of its score.

**Tie-breaks, in order — exhaustive, so the output is deterministic:**

1. higher `rank_value`
2. higher `score`
3. smaller `distance_atr`
4. **`state` precedence:** FRESH > TOUCHED > SWEPT > MITIGATED > INVALIDATED > EXPIRED
   (an untouched zone is still waiting; an invalidated one is history)
5. smaller `id` (oldest wins — it has survived longer)

Rule 5 makes the order **total**: `id` is unique and monotonic, so no two zones
can tie on every criterion. Two runs over the same input return the same list in
the same order.

**Excluded from ranking:** zones with `state == EXPIRED` or `INVALIDATED` are
never returned, even if `max_n` exceeds the number of live zones. Ranking a dead
zone as "of interest" would be the one thing this feature must not do.

**Tests must assert:**
- `atr <= 0` → returns 0 (cannot rank without a scale; refuses rather than
  dividing by zero).
- Empty input → 0.
- Price inside zone A, zone B 10 ATR away with a higher score and
  `rank_max_distance_atr = 5` → A ranks first (proximity bonus saturates).
- Exact tie on `rank_value` and `score` → smaller `distance_atr` wins.
- Exact tie on all three → FRESH beats TOUCHED beats SWEPT.
- Exact tie on everything → smaller `id` wins, and the same input twice returns
  identical output.
- EXPIRED and INVALIDATED zones are absent from the result even when there is
  room.
- `max_n` larger than the live count returns only the live count.
- `distance_atr` is 0.0 when price is inside the band, and exactly
  `(price - high)/atr` when above.

**Dashboard row per ranked zone (Batch 4):**
`#1 FVG_BULL 2412.30-2414.80  d=0.4ATR  score=82  FRESH  kind-respect=71% (n=124)`

The `kind-respect` figure comes from the ledger and is labelled as a past
statistic over a stated sample size. No forward-looking statement accompanies it.

## 5. Rendering layer

Impure by design, isolated in `AnalysisRender.mqh`.

- **Prefix:** every object is named `GBE_AN_<kind>_<id>`. No exceptions, so
  `ObjectsDeleteAll(0, "GBE_AN_")` cleanly removes exactly our objects and
  nothing of the user's.
- **Budget:** `cfg.max_objects` (default 300). Before drawing, if the count
  would exceed it, the lowest-strength zones are skipped — silently dropping
  random zones is worse than dropping the weakest by a documented rule.
- **OnDeinit:** removes all `GBE_AN_` objects. Also removes them when
  `InpAnEnabled` is false at init, so disabling the layer cleans up a previous run.
- **Strategy tester:** rendering is skipped entirely when
  `MQLInfoInteger(MQL_TESTER)` is true. The panel and alerts too. CSV still works
  (it is a file, and tester runs are where CSV export is most useful).
- **Panel:** a single `OBJ_LABEL` block. Four regions, top to bottom:

  1. **Header** - symbol, primary TF, analysis fingerprint, zone counts by
     state. Carries `delta=APPROX` (Phase 2) once orderflow exists.
  2. **Zones of interest** - the top N from `GBE_RankZones` (default 5), one row
     each:
     `#1 FVG_BULL 2412.30-2414.80 d=0.4ATR score=82 FRESH respect=71% (n=124)`
  3. **Multi-timeframe structure row** (review item 5):

     ```
     structure  M15:UP  H1:UP  H4:DOWN  D1:NONE
     ```

     Computed with `GBE_TrendFromSwings` on each timeframe's frame from
     `CMarketData::Frame(tf)`. D1 is included when its frame is ready -
     `CMarketData` already loads D1, so it costs one extra call, not an extra
     data path. A timeframe that is not ready prints `-`, never a guess.
     This row **describes current structure**; it is not a prediction, which is
     why the label is literally `structure`.
  4. **Ledger summary** - total zones, respected/broken/abandoned, overall
     respect rate with its sample size, per-session breakdown. Labelled
     `past statistics, n=<count>` per the wording rule in §0.

  Rows beyond `cfg.panel_max_rows` are cut with `+<k> more` rather than
  silently dropped.
- **Alerts:** `Alert()` on a *state transition into a high-confluence zone*
  (default score ≥ 75), rate-limited to once per bar per zone. Not on every
  recompute. The alert text names the zone and its past respect rate; it states
  no direction and no probability (§0 wording rule).
- **CSV:** one row per zone at the moment its outcome becomes terminal, plus a
  summary row per run. Columns:
  `id,kind,state,outcome,side,low,high,strength,touches,created_time,session,fill_ratio,from_sweep`.
  Header only — no advisory words (§0). A second `_stats` file carries the ledger
  aggregates and their sample sizes.

## 6. Config and fingerprint

```mqh
struct AnalysisConfig
{
   bool   enabled;
   ENUM_GBE_ANALYSIS_TF_MODE tf_mode;   // M15 primary (default), M5 selectable
   int    swing_k;                       // bars each side for a swing
   int    max_age_bars;
   double fvg_fill_tol;
   double eq_tol_atr;
   double impulse_atr_ref;
   int    ob_lookback;
   int    server_offset_min;
   int    asia_start_min, london_start_min, ny_start_min;
   int    max_objects;
   int    max_zones;                   // hard cap on live zones (review item C)
   int    rank_top_n;                  // zones of interest to rank (5)
   double rank_max_distance_atr;       // distance at which proximity bonus hits 0
   int    panel_max_rows;              // panel truncation budget
   double ob_mitigation_atr;           // mitigation tolerance (review item B)
   int    server_offset_override;      // minutes; -841 sentinel = use runtime
   double alert_min_score;
   AnalysisWeights weights;
   bool   Valid() const;
};
```

### The fingerprint question — a trap I found while reading

`GBE_ConfigFingerprint()` ends with a comment stating that its construction
deliberately keeps **every existing default configuration byte-identical,
including the 64-bit golden value** (the `atr_per_tf` flag is appended only when
enabled for exactly this reason). `TestFingerprint.mq5` asserts that golden value.

**Therefore analysis parameters must NOT be added to `GBE_ConfigFingerprint`.**
Doing so would silently change the fingerprint of every existing configuration
and break that golden test — a regression in the execution path caused by an
analysis layer, which the scope forbids.

**Decision (approved):** a separate `GBE_AnalysisFingerprint(const AnalysisConfig&)`
is added and logged alongside the engine fingerprint. Two independent
fingerprints, without disturbing the existing one or its golden value.

Every field that changes an emitted zone takes part, including the three added
during review:

```
logic version, tf_mode, swing_k, max_age_bars, fvg_fill_tol, eq_tol_atr,
impulse_atr_ref, ob_lookback, ob_mitigation_atr, max_zones, max_objects, rank_top_n, rank_max_distance_atr, panel_max_rows,
server_offset_override, asia/london/ny start minutes,
weights.impulse, weights.htf, weights.freshness, weights.sweep
```

`ob_mitigation_atr` and `max_zones` are included deliberately: changing either
changes which zones exist and when they die, so two runs that differ only there
must not share a fingerprint. `rank_top_n`, `rank_max_distance_atr` and
`panel_max_rows` are included because they change what the analysis *reports*,
and a report that silently changes ranking under the same fingerprint is not
reproducible.

## 7. Phase 1 vs Phase 2

**Phase 1** — closed bars only, no ticks:
`AnalysisTypes`, `AnalysisConfig`, `SwingStructure`, `FairValueGap`,
`OrderBlock`, `Liquidity`, `AnalysisRender`, `AnalysisEngine`. Tests for each
pure module. A `Presets/analysis_only.set` with execution disabled.

**Phase 1 exit criteria — all four, in order:**
1. Code written and pushed.
2. **Compiled in MetaEditor by the user.** The compiler output comes back here.
3. Every compile error fixed. Recompile until clean.
4. The Phase 1 tests compiled and executed. A test that does not compile is FAIL.

Only then does Phase 2 start. Steps 2–4 cannot happen in this environment.

**Batch 5 (added after review)** - `AnalysisLedger` and `ZoneRanking`, with
their tests. They are listed separately from the batches above because they
depend on zones existing, and because their value is measurement rather than
detection. `ZoneRanking` can land with Batch 4 (the panel needs it); the ledger
needs the bar history that Batch 3's liquidity scan already walks.

**Phase 2** — after Phase 1 is compiled and its tests pass:
`OrderflowApprox`, `Confluence`, dashboard panel, alerts, CSV.

The instruction of record: *"In Phase 2, first write a small probe script to test
what tick flags (the broker's aggressor-side flags) this broker actually
provides on XAUUSD, then decide."*
That probe script (`Tools/ProbeTickFlags.mq5`) is a Phase 2 deliverable and is
the gate on whether `CopyTicks` ever enters the codebase.

## 8. What cannot be tested here

- **Nothing in this plan can be compiled or run in this environment.** No
  MetaEditor, no terminal. Every claim of correctness in Phase 1 code will be
  static-check level only until someone compiles it.
- **Rendering cannot be verified at all without a terminal.** `ObjectCreate`
  failures, prefix collisions with other EAs, label overlap at different zoom
  levels, and panel layout are all invisible to any check available here.
- **Session boundaries depend on the broker's server timezone**, which is a
  runtime property. The function is testable with explicit offsets; the offset
  *value* is not knowable from source.
- **Fill ratio and state transitions depend on real tick sequences** for
  intrabar accuracy. On closed bars they are exact at bar granularity only — a
  gap filled and refilled within one bar is invisible.
- **Strength scores are unvalidated as predictive.** A 0–100 number computed
  from four weighted factors is a metric, not evidence that 90 is a better trade
  than 70. Nothing here measures whether the score works.

## 9. Risks and open questions

**R1 — The uncompiled surface doubles.** ~2,400 new lines on ~9,600 that have
never run a test. Every previous phase's real defect (49 compile errors, a
non-virtual override that would have silently broken recovery) was found only by
a compiler or by reading against the override rules — never by a static check.

**Gate:** Phase 1 is written, then compiled in MetaEditor by the user, then the
compiler output is sent back and the errors are fixed, then the tests are run.
**Phase 2 does not begin until that has happened.** This is not a preference; a
compiler is the only thing that has ever found bugs in this project.

**R2 — "Analysis-only" is a config promise, not enforced (decided).** The
analysis layer does not import the executor, but the EA can still have execution
enabled alongside it. Mitigation is exactly two things: `Presets/analysis_only.set`
with execution disabled, and an init-time log line naming the execution state so a
misconfiguration is visible in the journal.

**No hard init refusal is added** (decision, review item 4). A refusal would
change `OnInit` behaviour, and F3 in `docs/HANDOFF_TRUTH.md` records that
`OnInit` has zero test coverage — adding a new refusing branch to the least
tested function in the codebase, to protect against a configuration the preset
already prevents, would trade a small risk for a larger one.

**R3 — Zone proliferation (decided).** Gold on M5 over a month yields thousands
of candidate FVGs. `max_age_bars` bounds age and the object budget bounds
drawing, but the in-memory array needs a hard cap: **`cfg.max_zones`** (default
2000), with the deterministic eviction contract in §4.7. The rule is specified as
a total order precisely so that two identical runs evict identical zones.

**R4 — Repainting (decided: hide).** Swings require `k` bars to the right, so a
swing is only *confirmed* once `k` bars have closed after it. Unconfirmed
candidates are therefore **not drawn at all**; the engine logs
`[AN] provisional swings hidden: N` once per bar so the count is visible without
polluting the chart.

**FVGs are different and are drawn immediately.** An FVG is defined by three
*closed* bars, so the moment bar `i+2` closes the gap is a completed fact, not a
guess — no confirmation delay, no provisional state. Drawing it later would
misrepresent how much of the gap has been traded.

This asymmetry is the point: the confirmation rule follows from the definition,
not from a global "wait k bars" policy.

**R5 — State semantics differ per kind** (§3.3). A single `state` enum across six
kinds with different meanings is a real source of confusion. Alternative: one
state enum per kind. Proposal: keep one enum, because the renderer and CSV need
a uniform column, and pin the differences in a test per kind.

**R6 — Orderflow is approximate and will be read as exact.** The instruction
requires `delta=APPROX` on every surface. Enforced by a test that greps format
strings. Residual risk: a user reads the chart and ignores the label.

**Decisions on the points raised in review — all closed:**

1. **Separate `GBE_AnalysisFingerprint`** — approved. The existing
   `GBE_ConfigFingerprint` and its golden value are untouched (§6, §3.2).
2. **`CZoneIndex` not reused in Phase 1** — approved, and §3.2's complexity
   contradiction is corrected against the source: query is O(log n + k), every
   mutation is O(n).
3. **R4** — unconfirmed swings are hidden; FVGs are drawn as soon as their third
   bar closes, because a closed three-bar gap is a fact, not a guess (§9 R4).
4. **R2** — no hard init refusal. Preset plus an init log line naming execution
   state (§9 R2).
5. **Primary TF default M15**, M5 selectable (§1).

**Still open — for the code phase, not blocking this plan:**

- **Session start times.** The plan takes `asia/london/ny_start_min` as inputs
  with defaults, but the *default values* are a trading choice, not a technical
  one. Proposed defaults (GMT): Asia 00:00, London 07:00, New York 12:00. These
  will be visible inputs, not hidden constants.
- **`cfg.max_age_bars` default.** Proposed 500 primary-TF bars. Affects eviction
  pressure more than anything else.
- **`cfg.impulse_atr_ref` default.** Proposed 1.5 — an impulse scoring 1.0 means
  "1.5 ATR of displacement". Unvalidated as a threshold; it is a starting value,
  not a tuned one.
   noise?
