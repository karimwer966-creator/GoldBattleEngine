# GoldBattleEngine v1.20 — Phase 7.1 Decision & Risk Audit

**Branch/revision inspected:** `arena/181cd9c9-goldbattleengine`, base `92e188685a4167f6b35af13d9869d0d46e1219f2`.  
**Scope:** source review plus subsequent safety-hardening implementation.  
**Safety:** source changes below do not enable execution. No DEMO/REAL order was sent. The real path remains blocked. MetaEditor/MT5 compilation and script execution were not available in this workspace.

## 1. Evidence limits

No raw “latest Phase 7” terminal log, exact loaded `.set`, EX5 provenance, broker history export, or position export is present in the workspace/request. `docs/PHASE7_STATUS.md` records an owner-supplied upstream Strategy Tester baseline with Decision/Risk/Execution disabled and explicitly says current-branch compile/tests were not run. `Tests/PHASE_7_1_TESTER_RUN.md` likewise identifies the described log as an upstream baseline, not a current Decision/Risk run.

The settings `broken_policy=BUY`, `unbroken_policy=SELL`, Control ignored, min events 1, cooldown 0, daily loss 0, open-risk off, and startup positions 0 are treated as user-reported, not independently tied to a binary or log. Other runtime financial thresholds were not supplied and are not inferred from illustrative presets.

## 2. Root-cause findings (baseline behavior before this turn's edits)

### Decision

- `Intelligence/DecisionEngine.mqh::OnBar` selects the policy by `best.broken ? broken_policy : unbroken_policy`. Therefore `unbroken_policy=SELL` produces SELL; the reason `POLICY_UNBROKEN` identifies the branch, not an independent model vote.
- `min_story_events=1` passes any active story with one tracked event. This is a count gate, not a confirmation score, independent-source count, or quality threshold.
- `GoldBattleEngine.mq5::FillDecisionParams` maps Control to a veto only when `InpDecRequireControl==GBE_CTRL_AGREE`. With `IGNORED`, Control is logged/copied but does not block a result.
- Decision is called for each closed M5 bar and selects the newest active story; it does not require a new event on that bar. Before the change below, no setup identity check existed. `cooldown=0` disabled the only Decision spacing gate, allowing the same story to emit repeatedly.
- Structural direction is resistance-held→bearish, resistance-broken→bullish, support-held→bullish, support-broken→bearish (`StructuralDir`). Policy is vetoed on mismatch only if `InpDecRequireCoherence=true`. The reported runtime did not identify that setting. Source default is true; the Decision-validation and dry-run presets set it false.

### Daily loss

- `RiskManager.mqh::Evaluate` enters the daily gate only when `max_daily_loss_money > 0`. Zero means protection is disabled, not “zero loss allowed.”
- `RiskAdapter::LoadAccountWithRisk` requests `LoadDailyLoss` only when the positive limit is required. Thus `daily_valid=no` with a zero limit can mean “not requested/not loaded,” not “history read failed.”
- `RiskAdapter::LoadDailyLoss` uses `TimeTradeServer()` and broker-server midnight, selects today’s history, sums BUY/SELL deal profit+commission+swap+fee, includes negative non-trade cash flows only, adds floating profit+swap for positions opened today, and counts overnight floating losses but ignores overnight floating gains.
- A successful `HistorySelect` and finite values do not prove broker history completeness. Positive deposits/credits cannot mask losses; negative non-trade movements (including withdrawals/charges) may be counted as losses. It is not a precise trading-P&L-only ledger, nor a persisted start-of-day equity baseline. The calculation is account-wide and recomputed after restart from current history/positions.
- With a positive configured limit, invalid data returns `DAILY_LOSS_UNKNOWN`; loss `>=` the limit returns `DAILY_LOSS_LIMIT`; initial setup refuses an invalid required snapshot. That is fail-closed for a required positive limit, not for zero.

### Open positions and Risk configuration

- Baseline `RiskAdapter::LoadAccount` used `PositionsTotal()` for position count; open risk scanned only the chart symbol and did not filter magic. `RealGateway::OpenCount` uses exact symbol+magic. These sets were inconsistent.
- Baseline open-risk formula used `abs(open-SL)/tick_size * tick_value * volume`. Missing/non-positive SL or volume incremented `open_risk_unknown`; stop side, finite arithmetic, and ownership were not sufficiently validated. With `max_open_risk=0`, the cumulative exposure gate was off and unknown positions did not block approval.
- `positions=0` reports one snapshot count; it does not prove ownership or future absence. Runtime per-trade budget, max spread, RR, margin, max positions, lot grid, and account specifications are not evidenced by the missing runtime capture.
- Configured zero meanings in `Risk/RiskTypes.mqh` / inputs: per-trade max risk and max positions are required (zero leads to NOT_CONFIGURED); zero SL leads to NO_STOP; max-open-risk, margin percentage, spread, min-RR, and daily-loss zero disable those optional gates; volume is rejected if not on the broker min/max/step grid (never clamped); TP zero is allowed unless positive min-RR requires a target. A zero daily limit is unsafe if daily protection is required.

## 3. Decision geometry and acceptance rules

| Story | Geometry | Direction if coherence enabled |
|---|---|---|
| Resistance, unbroken/held | bearish | SELL |
| Resistance, broken | bullish | BUY |
| Support, unbroken/held | bullish | BUY |
| Support, broken | bearish | SELL |

The explicit policy settings may differ from geometry when coherence is off. This audit does not calibrate a trading strategy. The newly implemented repeat policy is measurable: same active story ID + same broken/unbroken state emits at most once per EA session; a state transition may emit once in that state. A stable story ID is required. This changes signal counts and must be reviewed in a send-disabled replay before any production claim. Cooldown remains an additional global bar-spacing gate, not a substitute for story identity.

## 4. Changes made in the working tree

### Decision (`Intelligence/DecisionEngine.mqh`, `GoldBattleEngine.mq5`)

- Added session-local identity tracking per StoryEngine slot, keyed by `first_id` and separate BROKEN/UNBROKEN state bits. Repeated same-state emissions now return `DUPLICATE_SETUP`; missing source ID returns `SETUP_ID_UNKNOWN`.
- Added explicit `story_first_id`/`story_last_id` to `DecisionResult`; risk conversion now copies those IDs directly rather than inferring them from sorted evidence IDs. Setup logs print the story ID range.
- Bumped Decision logic version to 3 and added reason names/counters.
- Added a deterministic repeated-M5 test and adjusted the cooldown fixture to use a distinct second story.

**Limitation:** this identity memory is not persisted through restart. Real execution remains blocked pending durable order/position/deal reconciliation and session recovery.

### Risk (`Risk/RiskAdapter.mqh`, `Risk/RiskManager.mqh`, `Risk/RiskTypes.mqh`, `GoldBattleEngine.mq5`)

- `LoadAccountWithRisk` now receives `InpExecMagic`, scopes both risk position count and sum to exact `(symbol, magic)`, matching `RealGateway::OpenCount`. It rejects if `PositionsTotal()` changes during the scan. If ticket/selection fails and ownership cannot be known, it records UNKNOWN.
- Added pure helpers `OwnsPosition` and `CalcPositionRisk`. The latter requires finite positive inputs, valid specs, correct protective-stop side for BUY/SELL, and finite positive computed cash risk. Invalid/missing/wrong-side SL becomes UNKNOWN.
- `RiskManager::Evaluate` now blocks on any unknown/invalid open-risk snapshot even when the optional cumulative cash cap is off. It also rejects non-finite input prices, equity, specs/financial config, and calculated cash risk.
- Positive cumulative open-risk budget is now mandatory in the real-execution configuration gate. Magic is included in the risk fingerprint and startup risk diagnostics show symbol+magic scope.
- Risk logic version bumped to 12. Updated test fixtures and added pure deterministic ownership/position-risk, daily cash-flow classification, and snapshot-stability helper test cases.
- Daily deal cash classification was extracted as a pure helper: BUY/SELL deal net cash contributes; negative non-trading cash contributes; positive credits/deposits cannot mask losses. The platform history calculation now checks the running sum for finite values.
- Snapshot assembly now rejects changed position counts and account equity/balance/free-margin values that differ by more than half a cent between start and end reads; the timestamp is refreshed at the end of the read.

**Limitations:** this remains tick-size/tick-value arithmetic from the currently loaded chart-symbol specification, using the largest valid generic/profit/loss tick-value metadata; no broker-side spec was available. The snapshot remains sequential, not atomic: a same-count replacement or changes to position fields may still escape detection. Daily history completeness, cash-flow attribution semantics, and a persisted daily equity baseline remain unresolved.

### Execution safety state

No input defaults or presets were changed. `InpExecEnabled` remains false by default, mode remains disabled in the locked profile, release lock and real-send permission remain false. The source still rejects REAL account sends and the requested real-send initialization is blocked by `GBE_REAL_RECOVERY_SUPPORTED=false`. No broker-send code was added or unlocked.

## 5. Tests and actual results

| Test/check | Status |
|---|---|
| New `TestDecisionSetupIdentity` | Added; **NOT RUN**. |
| New `TestRiskAdapterPositionMath` (ownership, valid/invalid SL, deal cash policy, stable account values) | Added; **NOT RUN**. |
| Risk unknown-exposure test with cumulative cap off | Added/updated; **NOT RUN**. |
| Executor false-approval gateway spy | Added in `Tests/TestExec.mq5`; **NOT RUN**. |
| Existing daily-limit, invalid snapshot, risk-over-budget, volume-grid tests | Source exists; **NOT RUN**. |
| Existing freshness integration tests | Source exists; **NOT RUN**. |
| Position enumeration against actual MT5 positions/magic | Not testable here; no terminal/account fixture. |
| `git diff --check` | Passed after current edits; whitespace check only, not compilation. |
| MQL5 compile / Strategy Tester / broker test | **NOT RUN**. No MetaEditor/MT5 tool available; no orders sent. |

The requested matrix still needs terminal/injectable-adapter coverage for unavailable history, daily cash movement categories, actual owned/foreign/multiple positions, live stale snapshots, and end-to-end rejected-Risk→zero gateway submissions. No test is reported as passed without execution.

## 6. Configuration state

| Input/state | Reported state | Current source/preset fact | Production position |
|---|---|---|---|
| Policies | broken BUY / unbroken SELL | Inputs are owner-controlled mappings | Not calibrated or endorsed; coherence setting must be known. |
| Control/min events/cooldown | ignored / 1 / 0 | Means no Control veto, one event eligible, no time cooldown | New session-local setup-state dedup is implemented; replay required. |
| Daily loss | 0.00, `daily_valid=no` | Zero disables calculation/gate; daily history may not be loaded | Do not consider protective; positive owner-approved limit and history tests required. |
| Open risk | off | Optional cap was off; unknown exposure now blocks independently | Real config additionally requires positive cumulative cap. Actual value unknown. |
| Positions | startup snapshot 0 | Current adapter counts symbol+magic positions | Does not prove an actual broker account state; magic/runtime log absent. |
| Risk budget / max positions / spread / RR / margin / volume / SL | Not provided | Examples in presets are illustrative only | Must be explicitly configured and validated against broker specs. |
| Execution | Must remain safe-off | Defaults/locked profile: `InpExecEnabled=false`, `InpExecMode=0`, release lock false, real-send permission false | No send path enabled. REAL remains blocked. |

No configuration or preset was altered in this work.

## 7. Remaining blockers before any production claim

1. Compile the changed EA and all test scripts with the intended MetaEditor build; fix any compiler errors.
2. Run the complete Decision/Risk/Execution unit and integration suites; retain full output and report failures. Run send-disabled Strategy Tester replay with exact `.set`, EX5/source hashes, and inspect the change in setup counts from one-per-state dedup.
3. Add an injectable or terminal-backed non-trading adapter harness for history completeness/failure, deposits/withdrawals/fees, actual position/magic enumeration, multi-position aggregation, stop validation, and snapshot staleness/consistency.
4. Decide and implement an auditable daily-loss definition, including baseline, server-day boundary, cash-flow categories, attribution scope, broker-history completeness, and restart reconstruction. A zero limit cannot satisfy a required protection policy.
5. Decide whether account snapshots need double-read/reconciliation or another consistency protocol; the current count check is not atomic.
6. Persist/reconcile active orders, deals, positions, dedup identities and unknown outcomes after restart. Until broker state is authoritatively reconciled, keep `GBE_REAL_RECOVERY_SUPPORTED=false` and REAL send blocked.
7. Supply/approve personal financial risk limits (per-trade and cumulative cash risk, positions, spread, RR, margin, daily loss) and verify actual broker symbol tick/volume/stop specifications. The audit does not invent these values.
8. Review legal, financial and operational risks independently before any later authorized live deployment. No broker test or real send is performed by this code change.

**Current verdict: NOT PRODUCTION READY / NOT READY FOR REAL EXECUTION.** Partial source hardening is implemented, but tests and compilation are unverified, restart recovery is unsupported, daily-history completeness is unproven, and runtime risk values are unknown. Keep execution disabled and REAL blocked.
