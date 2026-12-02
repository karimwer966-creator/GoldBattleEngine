# GoldBattleEngine — Live Log Forensic Audit

**Scope:** Decision, Risk, execution counters, account/position visibility, and the stated request for real-trading readiness.  
**Repository revision inspected:** current audit branch at `92e188685a4167f6b35af13d9869d0d46e1219f2` (merge of PR #16).  
**Evidence limitation:** no full raw live log, `.set` actually loaded, EX5 path/hash, terminal build, or broker position export was attached with this request. The audit therefore traces the exact quoted lines/values in the request to the checked-out source. It cannot establish which exact source build produced a separate terminal log, or infer fields absent from the supplied excerpts.  
**Safety:** no code behavior was changed, no tests were added or run, and no broker order was sent. This file is the requested findings and test plan only.

## Executive findings

1. `POLICY_UNBROKEN -> SELL` is the configured policy mapping, not a direction inferred by the Decision engine. For an unbroken resistance story, the engine's structural direction is bearish (`-1`), so SELL is geometrically coherent. For an unbroken support story, geometry is bullish. `UNBROKEN` alone is not an engine-verified tradable opportunity.
2. The shown `CONTESTED` Control classification is diagnostic unless the owner enables the Control veto. With veto on, only the matching `BUYERS`/`SELLERS` classification passes; `CONTESTED` vetoes either side. It is not a positive confirmation score.
3. A candidate can be re-emitted on every closed M5 bar while the same story remains active. Decision has no story/setup identity deduplicator. Its cooldown defaults to zero; the `setups` counter counts emissions, not unique level setups. Risk and execution have separate optional dedup guards, neither of which is a Decision-story-ID deduplicator.
4. The Risk account snapshot is assembled from sequential terminal reads, not atomically. `open_positions` is the account-wide `PositionsTotal()`, while open-risk calculation scans only the configured symbol and does not filter by magic. Thus the position count and risk sum do not use matching ownership rules. A printed `open_risk=0.00` is not proof of no exposure.
5. `daily_valid=no` is fail-closed **only when** `InpRiskMaxDailyLossMoney > 0`. With that configured, Risk returns `DAILY_LOSS_UNKNOWN` and the requested real-send initialization also rejects an invalid daily snapshot. With a zero daily-loss limit, this protection is disabled and invalid daily data does not block Risk.
6. `NO_APPROVAL` on an executor bar cannot call a gateway or `OrderSend` on that same call: `TradeExecutor::OnBar` returns before incrementing `intents` or invoking `gw.Send`. Cumulative counters can nevertheless show an earlier intent/fill/open alongside the current bar's `NO_APPROVAL`.
7. In the inspected source, real execution is intentionally not available: `GBE_REAL_RECOVERY_SUPPORTED` is `false`, and a request for real sending is rejected during `OnInit` with `RECOVERY_NOT_SUPPORTED`. The code contains an `OrderSend` implementation, but the current build's configured real path cannot initialize to reach it. This is not evidence of live readiness.
8. The account figures supplied (balance 1279.32; equity 1312–1359; free margin 1275–1335; positions 1) do not disclose the position's symbol, direction, volume, open price, SL/TP, P/L, magic, or ownership. Those must not be guessed.

## 1. Decision audit

### Source trace

- `Intelligence/DecisionEngine.mqh:59-65`: policy values are `NO_SIGNAL=0`, `BUY=1`, `SELL=-1`; comments explicitly state the owner's policy is the only direction source.
- `Intelligence/DecisionEngine.mqh:215-225`: structural geometry is: broken resistance bullish; held/unbroken resistance bearish; broken support bearish; held/unbroken support bullish.
- `Intelligence/DecisionEngine.mqh:313-415`: one candidate scan per closed M5 bar, ordered by most recent story event and then timeframe/kind/price; selects one best active story; minimum event count and optional cooldown; obtains the policy from `broken_policy` or `unbroken_policy`; optional coherence, allowed-direction, and control veto; increments `setups` for each emitted bar-level candidate.
- `GoldBattleEngine.mq5:343-356`: maps `InpDecRequireControl == GBE_CTRL_AGREE` to the veto boolean.
- `GoldBattleEngine.mq5:1745-1753`: logs candidate state, structural direction, selected policy, Control, event counts, evidence count, and final direction.
- `Intelligence/StoryEngine.mqh:333-408`: creates/updates active stories from Attack/Defense/Break/Rejection; Break sets `broken=true`, Rejection clears it; expiration/eviction archives a uniquely matched story.

### Findings

**Why `POLICY_UNBROKEN` produces SELL.** `POLICY_UNBROKEN` names the branch used because `best.broken == false`; the actual direction comes from `InpDecUnbrokenPolicy`. If that input is SELL (`-1`), the result is SELL. This is explicitly covered by `Tests/TestDecision.mq5:161-176`, where an unbroken story with unbroken policy SELL yields SELL even with Control `CONTESTED` and veto disabled. If the logged story is resistance, the structural direction is bearish and SELL is coherent. If it is support, structural direction should be bullish; with `InpDecRequireCoherence=true`, SELL would be rejected as `INCOHERENT`. The supplied excerpt does not include `kind` or loaded `.set` values, so the exact story geometry and coherence setting for that terminal run cannot be independently confirmed.

**Meaning and age of UNBROKEN.** It means only that the active story's `broken` flag is false at the time of this bar. New stories start false. A later Break sets true; a Rejection sets it false again and does not close the story. This flag does not assert that the level is currently safe, untouched, valid for entry, or profitable. Decision reads active stories only (`StoryEngine::At`, `DecisionEngine::OnBar`); normally expiration/eviction removes a uniquely matched story. However there is no independent Decision max-age/freshness test. If the upstream end event is orphaned or ambiguous, `StoryEngine::HandleEnd` leaves the active story in place, so a stale story can remain eligible. Even without that edge case, an active unbroken story remains eligible until the upstream tracker emits/records its end.

**Is CONTESTED sufficient confirmation?** No positive confirmation is required by the default Decision path. Control is copied to the result for diagnostics and is not a threshold unless `InpDecRequireControl=AGREE`. When the veto is enabled, the code accepts BUY only with `BUYERS` and SELL only with `SELLERS`; `CONTESTED` fails that test and produces `CONTROL_CONFLICT` (`DecisionEngine.mqh:384-389`). Existing tests exercise both the contested-pass case when the veto is off and the contested-veto case when on (`Tests/TestDecision.mq5:145-176, 288-322`). This audit does not recommend changing those filters without strategy-owner approval.

**Event counts versus evidence.** `events` is the count of relevant story actions attached to that active `(timeframe, kind, price)` story. `breaks`, `rejections`, and `defenses` are category counters of those same story events, not independent confirmations; Attack is another category. Evidence is a capped union of the story's first/last event IDs plus Control's carried event IDs. `AddEvidence` suppresses repeated numeric IDs, but the Control and Story layers consume the same globally identified market events. Therefore `evidence=8` means eight distinct IDs in the bounded union, not eight independent data sources, independent confirmations, or necessarily eight events belonging only to the story.

**Why SELL repeats every five minutes; setup/intent duplication.** The engine is called once on each closed M5 bar and increments `setups` whenever that bar's selected story passes. `m_last_setup_bar` is used only for an optional cooldown; `cooldown_bars=0` disables it. There is no stable setup/story ID or “already signaled this active story” check in Decision. Thus the same active story can account for many `setups`, and `setups` is not a count of unique levels. A new setup emitted every M5 bar can flow into a new Risk request.

The later layers have distinct guards:

- Risk duplicate filter: optional `InpRiskDupBars`; keyed on timeframe, kind, exact level price and bar interval; it registers only approved requests (`RiskManager.mqh:128-164, 274-327`).
- Executor identity: `MakeIdentity` includes bar time, timeframe, kind, rounded price, direction and symbol hash (`TradeExecutor.mqh:277-297`). A fresh M5 timestamp yields a different identity for the same level.
- Executor level dedup: optional `InpExecDedupBars`; compares direction, timeframe, kind and exact **intent price**, not a Decision setup ID (`TradeExecutor.mqh:240-254`). If the executable quote changes, this exact-price test may not match. Both optional windows can be zero.

So: **yes, one active setup can produce repeated Decision setups and potentially repeated distinct intents across bars** when the relevant downstream gates/windows permit. The actual log's exact intent count cannot be assigned to that story without its per-bar Decision/Risk/Executor lines and the loaded input values.

## 2. Risk audit — critical

### Position discovery and ownership

- `CRiskAdapter::LoadAccount` (`Risk/RiskAdapter.mqh:50-61`) reads equity, balance, free margin, account-wide `PositionsTotal()`, then server time. It does not enumerate ownership for the position count.
- `CRiskAdapter::LoadAccountWithRisk` (`Risk/RiskAdapter.mqh:113-141`) enumerates `PositionsTotal()`. Ticket/select failure increments `unknown`. Successfully selected positions are filtered by `POSITION_SYMBOL == symbol`; **no `POSITION_MAGIC` filter is applied**. Positions on other symbols are skipped for the risk sum. For the matching symbol it reads volume, entry price and SL.
- By contrast, `CRealGateway::OpenCount` (`Execution/RealGateway.mqh:315-333`) counts only exact symbol + `POSITION_MAGIC == m_magic` (and returns 0 when magic is zero).

This is a real contract mismatch: Risk's position count is all account symbols/all owners; Risk's open-risk total is the target symbol/all owners; gateway's live-position count is target symbol/EA magic. The Risk count and risk sum are not guaranteed to describe the same set of positions, and neither is the requested acceptance rule “each EA-owned position calculated or UNKNOWN.”

### Open-risk formula and failure modes

For each selected position with the configured symbol and positive SL/volume, current code computes:

`abs(entry_price - SL) / tick_size * tick_value * volume`

using `point` to convert distance into points and back (`RiskAdapter.mqh:130-140`). `LoadSpec` reads point, tick size, tick value, contract size and volume metadata (`:24-43`). For the formula:

- It uses the position's actual `POSITION_PRICE_OPEN`, `POSITION_SL`, and `POSITION_VOLUME`.
- It uses the **current configured symbol's** `SYMBOL_TRADE_TICK_SIZE` and `SYMBOL_TRADE_TICK_VALUE` from `g_spec`, rather than loading/validating a per-position specification. `contract_size` is read but not used in the calculation.
- It uses absolute distance; a positive SL on the wrong side is not rejected as invalid. It does not validate finite/positive entry price, tick alignment, direction, stop placement, or arithmetic finiteness for each position.
- A missing/non-positive SL or non-positive volume on a matching-symbol position increments `open_risk_unknown`; it does not count as zero risk. A ticket/select failure increments unknown and continues; the function still returns true. An unselectable position's symbol/magic cannot be identified, so the counter is account-wide, not specifically EA-owned.
- A position on another symbol is skipped after successful selection and contributes neither risk nor unknown. A position with a positive SL exactly equal to entry produces zero by formula and is not marked unknown.

**Why can the quoted `open_risk=0.00` occur?** The snippet is insufficient to identify which case occurred. It can result if the only enumerated position is a different symbol (the count is account-wide, the risk sum is target-symbol only), if entry equals positive SL, or if the logged snapshot is not the same one being assessed. It cannot be interpreted as proof of no exposure. If the position was known to be the target symbol with a conventional nonzero stop and positive volume, formula inputs would ordinarily yield positive risk; the raw position fields are needed to verify that assumption. Formatting rounds to two decimals, so a tiny value can also display as `0.00`.

### Daily loss and `daily_valid=no`

`LoadDailyLoss` (`RiskAdapter.mqh:63-110`) starts invalid and becomes valid only after all of these succeed:

1. `TimeTradeServer()>0`, `TimeToStruct` succeeds, and server-day start is positive and not later than now.
2. `HistorySelect(day_start, now)` succeeds.
3. Every current-day deal ticket is nonzero; each computed profit + commission + swap + fee is finite.
4. The resulting deal net and account balance/equity are finite.
5. Every open position ticket can be enumerated and reselected; each open time is positive and floating P/L + swap finite.
6. Final day net and `max(0,-day_net)` are finite.

The computed net includes today's closed deal cash flows (all BUY/SELL deal types plus negative non-trade cash flows), plus floating P/L and swap for positions opened today; for overnight positions it adds losses but ignores gains. This is a conservative day-net proxy, not a strict start-of-day-equity-to-current-equity drawdown calculation. It does not persist a start-of-day equity baseline. It recomputes from broker history after restart, so it can work across restarts only if the broker history and open-position reads are available/complete; it is account-wide, not EA-magic-specific. It does not prove an equity drawdown ceiling against a stored baseline.

`daily_valid=no` can therefore mean server clock/conversion failure, invalid day bounds, `HistorySelect` failure, a bad/unreadable deal or position, non-finite data, or invalid resulting arithmetic. The excerpt does not distinguish which.

When `InpRiskMaxDailyLossMoney > 0`, `RiskManager::Evaluate` explicitly returns `DAILY_LOSS_UNKNOWN` for invalid data and `DAILY_LOSS_LIMIT` at/over the cap (`RiskManager.mqh:242-248`). `OnInit` also refuses startup if this required daily snapshot is invalid (`GoldBattleEngine.mq5:1411-1420`), and live refresh resets the evaluation snapshot rather than reusing stale account values if refresh fails (`GoldBattleEngine.mq5:1019-1053, 1759-1766`). When the configured cap is zero, daily protection is off and `daily_valid=no` does not block that particular gate.

The “stale snapshot” check is incomplete as a proof of atomic freshness: `LoadAccount` obtains properties in sequence and stamps `server_time` with a fresh `TimeTradeServer()` after the reads. `RefreshAccountSnapshot` checks that timestamp against another current `TimeTradeServer()` (`:1033-1039`), but this timestamp is not attached atomically to equity/balance/margin/positions and cannot prove those fields came from one broker snapshot. If refresh/load fails, code fails closed on that bar; if it succeeds, the fields are still sequential reads.

## 3. Execution counters and NO_APPROVAL — critical

### `NO_APPROVAL` and gateway reachability

Call chain in `GoldBattleEngine.mq5:1727-1803` is Decision → `FillRiskRequest` → Risk evaluation → `RiskResult`. At `:1805-1838`, Executor consumes that result. In `CTradeExecutor::OnBar` (`Execution/TradeExecutor.mqh:357-420`):

1. It creates an intent-shaped local struct from the RiskResult.
2. It checks `!risk.approved` at line 388 and returns `EndBar(GBE_EXEC_R_NO_APPROVAL)` immediately.
3. Only after that are gateway/configuration/identity/open/duplicate checks made.
4. `m_intents++` occurs at line 417, immediately before `gw.Send` at line 420.

Therefore **a `RiskResult.approved=false` cannot reach `gw.Send` or `OrderSend` on that same `OnBar` invocation**. `NO_APPROVAL` is not a gateway rejection and does not increment `m_intents` or `m_rejected` for that bar. `Tests/TestExec.mq5:82-89` checks `NO_APPROVAL` and zero intents for the isolated case.

This does not imply the cumulative executor state is empty. A later per-bar line can validly print current `reason=NO_APPROVAL` while cumulative `intents=1 filled=1` and gateway `open=1` describe an earlier bar. `m_last_reason` is overwritten each bar; `m_intents`, `m_filled`, `m_rejected`, and gateway open count are cumulative/current state. Thus the quoted tuple is not a code contradiction by itself. The missing per-bar chronology and gateway label prevent determining whether that prior `open=1` was mock or broker-side from the excerpt.

### Meaning of each counter

- **`intents`** (`TradeExecutor.mqh:417, 623`): cumulative intents that passed the executor's pre-send checks, acquired a registry reservation, and were about to be submitted to the configured gateway. It is not the number of Decision setups or all risk-approved candidates.
- **`filled`** (`TradeExecutor.mqh:449-479, 163-202, 624`): cumulative transitions into executor transaction state `FILLED`. It may be incremented from an immediate gateway acknowledgement (including an in-memory mock fill) or later transaction/deal facts. It is not a count of currently open positions and is not necessarily a count of distinct broker DEAL records. The split counters `filled(mock=...)` and `filled(demo=...)` provide gateway provenance; deal-notification accounting is separate (`deals: applied=...`).
- **`rejected`** (`TradeExecutor.mqh:420-444, 163-202, 627`): gateway submission refusals classified as rejected and/or a reservation state classified REJECTED, not Risk refusals and not `NO_APPROVAL`. Unknown outcomes are tracked separately.
- **per-bar `open`** (`GoldBattleEngine.mq5:1834-1838`): `gw.OpenCount()`. For dryrun this is the in-memory gateway's current mock open count. For the real gateway it is positions currently selected by exact symbol+magic (`RealGateway.mqh:315-333`). It is not the executor's registry-open count; that is separately printed as `[REGISTRY] open` at deinit.

**Suggested counter wording (proposal only; no source changes made):** rename `filled` to `txn_filled_total`; retain explicit `txn_filled_mock` and `txn_filled_broker_ack_or_deal`; report `broker_deal_notifications_applied`/`broker_filled_volume` separately; label `intents` as `gateway_submissions`; label per-bar reason as `last_bar_reason`; label `open` as `gateway_open_count` and print `registry_open_count` alongside it. Keep Risk rejections distinct from execution rejections.

### Can NO_APPROVAL reach OrderSend? What can reach OrderSend in this build?

`CRealGateway::Send` contains the only `OrderSend` call (`Execution/RealGateway.mqh:335-407`). Executor requires approved Risk before `gw.Send`, so the current bar with `NO_APPROVAL` cannot reach it. Separately, `g_exec_real` is selected only for AUTO + both release controls true (`GoldBattleEngine.mq5:1435-1437`). But `OnInit` detects that exact real-send request earlier and returns `INIT_FAILED` with `RECOVERY_NOT_SUPPORTED` (`:1215-1240`); `RealGateway::Preflight` independently refuses while `GBE_REAL_RECOVERY_SUPPORTED` is false (`RealGateway.mqh:31-33, 138-165`). Therefore **the checked-out source does not currently permit any real OrderSend session to initialize**, even though the guarded gateway implementation exists in source. No claim can be made about a different EX5 binary without its identity/build provenance.

## 4. Position and account audit

The four quoted account values are a few account-state readings, not a position record. They do not encode direction, volume, opening price, SL, TP, commission, swap, ticket, symbol, magic, or ownership. Equity minus balance (when contemporaneous) can reflect aggregate floating P/L and account adjustments, but it cannot be allocated to the single shown position. Free margin also does not identify its volume or direction.

The exact requested position facts require at least a contemporaneous MT5 Positions export/screenshot containing ticket, symbol, type, volume, open price, SL, TP, current price, profit/swap, and magic; plus account/server identity and timestamp. No such facts are present in the supplied text. In particular, “positions=1” is `PositionsTotal()` (all account symbols, all EAs), not proof it belongs to GoldBattleEngine. The RiskAdapter does not read/log the magic at all. The separate RealGateway live `OpenCount` filters symbol+magic, but that value is not in the supplied excerpt.

## 5. Required tests — plan only, not implemented/run

These are acceptance tests to implement after review. None was executed for this audit. Existing pure unit tests are source evidence only; they do not prove the platform adapter behavior or live-terminal execution. The run environment here has no MetaEditor/MT5.

| ID | Case | Required assertion |
|---|---|---|
| R-01 | One target-symbol EA-owned position, valid side-correct SL | Account count and ownership count agree; open cash risk equals independently calculated tick-value formula; not UNKNOWN. |
| R-02 | One EA-owned target-symbol position, no SL | Counted as EA-owned; exposure explicitly UNKNOWN; if cumulative-risk gate is required, Risk refuses. |
| R-03 | Invalid SL: wrong side, zero/negative, non-finite or otherwise unusable | Never silently contributes zero; explicitly UNKNOWN/invalid and required exposure guard blocks. |
| R-04 | Position on same symbol, different magic | Excluded or separately categorized according to a documented ownership policy; must not be silently mixed into EA-only totals. |
| R-05 | Multiple target and non-target positions | Per-position accounting and counts reconcile; unknowns attributable; no global-vs-symbol count mismatch. |
| R-06 | Invalid deal history/deal values | Daily snapshot invalid; configured daily-loss protection blocks. |
| R-07 | `HistorySelect` unavailable / server time invalid | Daily snapshot invalid; configured daily-loss protection blocks at init and on a live refresh. |
| R-08 | Stale or failed account refresh | Old values are not reused; new Risk approval is impossible for that bar. Also test a field set changing during sequential reads because no atomic snapshot exists today. |
| E-01 | Risk approval false | Executor reason `NO_APPROVAL`, gateway Send spy count 0, intents unchanged, no OrderSend call. |
| E-02 | Risk approval true | Exactly one gateway submission for a unique allowed intent; independently test dryrun and guarded gateway, with no live send during this audit. |
| E-03 | Static/instrumented NO_APPROVAL call-path test | Demonstrate no call path from false approval to `CRealGateway::Send`/OrderSend. Do not send a broker order. |
| D-01 | Same active story across consecutive M5 bars | Count repeated Decision setups; verify no hidden story-ID dedup; verify explicit configured cooldown behavior. |
| D-02 | Same story after one or more bars; quote changes | Verify Risk and executor dedup keys and demonstrate whether price changes bypass exact-price filters. |
| D-03 | Expired, orphan-ended, and ambiguous-ended story | Expired stories are not candidates; orphan/ambiguous stories do not silently remain actionable without an explicit stale policy. |
| P-01 | Restart while a position remains open | On restart, reconcile exact symbol+magic positions, SL risk, history, pending/unknown intents, and idempotency before any possible send; until this passes, keep real path disabled. |

Test harness recommendation: first make `RiskAdapter` enumeration injectable/testable or add a terminal-backed non-trading harness with synthetic position snapshots; add a `CGBE_Gateway` spy that counts `Send` calls to prove `NO_APPROVAL`; add deterministic Decision fixtures using repeated story snapshots/bar times. Platform integration tests must remain send-disabled. No new tests were added per the instruction to report findings before implementation.

## 6. Prioritized fixes (recommendations only; no code changes)

**P0 — before any live-trading claim**

1. Keep real execution disabled. Finish durable broker reconciliation/restart recovery for open positions/orders/deals and only then revisit `GBE_REAL_RECOVERY_SUPPORTED`; current source explicitly blocks initialization.
2. Define one position-ownership contract (symbol + magic, with explicit handling of netting accounts/foreign trades) and use it consistently for position count, open-risk exposure, daily-loss attribution, gateway open count, and logs.
3. Make each selected position either have a validated computed risk or be classified UNKNOWN; validate positive finite entry/volume, symbol-specific tick metadata, SL direction/geometry, tick-value availability and calculation finiteness. A required exposure cap must fail closed on any owned UNKNOWN.
4. Decide whether daily protection means account-wide daily net, EA-owned daily net, or true daily equity drawdown. Persist/reconstruct the required baseline and fail closed when source history is incomplete. Keep `daily_valid=no` blocking whenever that protection is required.
5. Replace the sequential “snapshot” with a coherent/revalidated snapshot policy; expose read failures and freshness per source field, and refuse new entries if consistency cannot be demonstrated.

**P1 — avoid repeated/ambiguous signal-to-order mapping**

6. Have the strategy owner decide whether one active story can emit once, periodically, or every M5 bar. Then add a stable setup identity and an explicit repeat policy only after that semantic decision; do not silently add arbitrary confirmation filters.
7. Clarify evidence as provenance, not independent confirmation; log the full story key (tf/kind/price/first_id/last_id) and stable setup identity.
8. Rename/report execution counters to distinguish gateway submissions, mock fills, broker acknowledgements, broker deal volume, current gateway open count, and registry reservations.

**P2 — validation and operations**

9. Implement and pass the test plan above, including restart-with-position and false-approval gateway-spy cases; preserve logs and source/EX5 hashes.
10. Run decision/replay and risk adapter tests without sending. Any later DEMO execution acceptance is a separate, explicitly authorized phase; this audit does not authorize it.

## Final verdict

**`CRITICAL_SAFETY_DEFECT`** — Risk position accounting is not ownership-consistent, and open-risk may show zero without proving no owned exposure.  
**`RISK_VALIDATION_INCOMPLETE`** — adapter-level position/history cases and atomic snapshot behavior are not validated.  
**`EXECUTION_PATH_NOT_PROVEN_SAFE`** — `NO_APPROVAL` is locally fail-closed by source, but the real execution path has not passed end-to-end/restart tests. The checked-out source currently blocks real-send initialization.  
**`SAFE_TO_CONTINUE_ANALYSIS`** — analysis and send-disabled tests may continue; this source is **not ready for real-money trading** and no real or DEMO send is approved by this report.

## Follow-up implementation note (after this original audit snapshot)

The source was subsequently hardened in the current working tree: Decision now suppresses a repeated active story state within a session and carries explicit story boundary IDs; RiskAdapter counts/costs exact symbol+magic positions; invalid/unknown stop exposure blocks new Risk approvals even if the optional cumulative cap is off; finite-value checks plus position-count and account-total consistency checks were added. See `docs/PHASE_7_1_DECISION_RISK_AUDIT.md` §4 for the delta. These changes are **not compiled or test-executed**. Daily-history completeness/baseline, atomic snapshot guarantees, restart-safe Decision identity, and durable broker recovery remain unresolved. Real sending remains disabled and no order was sent.
