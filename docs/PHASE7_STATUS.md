# GoldBattleEngine v1.20 — Phase 7 Status

**Verdict: NOT READY.** No current-branch MT5 compilation or test execution has been performed, no trusted broker-side DEMO validation has occurred, and real sending is deliberately blocked while restart recovery is unsupported.

## Baseline evidence supplied by the owner

This is owner-provided Strategy Tester output, not independently reproduced on this branch:

- Symbol/timeframe: XAUUSD M5; server label: `ICMarketsSC-Demo`.
- Range: 2026-01-01 through 2026-11-29.
- 64,530 processed M5 bars; 76,185 events; store failures 0.
- Battle lifecycle invariant: OK; Control replay: MATCH; Story replay: MATCH.
- Decision, Risk, and Execution were disabled; recovery was `NOT_SUPPORTED`.

Because these layers were disabled, those results contain no current decision statistics, risk outcomes, execution lifecycle results, or restart-recovery proof. They predate the current Phase 7 edits.

## 1. Files changed on the Phase 7 branch

- `Core/Types.mqh` — shared closed-bar OHLC integrity predicate.
- `Execution/ExecTypes.mqh` — explicit `RECOVERY_NOT_SUPPORTED` result and execution logic version.
- `Execution/RealGateway.mqh` — exact XAUUSD / `ICMarketsSC-Demo` allow-list and unconditional gateway refusal while durable recovery is unavailable.
- `GoldBattleEngine.mq5` — decision wiring validation, invalid-data execution lockout, per-bar decision/risk/execution requirements for any future real-send configuration, daily-loss parameter and snapshot handling, market-state transition telemetry, and reason-count summaries. Any attempted real session also fails closed with `RECOVERY_NOT_SUPPORTED`.
- `Risk/RiskTypes.mqh`, `Risk/RiskManager.mqh`, `Risk/RiskAdapter.mqh` — account-wide daily-loss snapshot and gate; existing spread, RR, quote, margin, price, and stale-account guards remain in force.
- `Tests/TestIntegration.mq5` — closed-bar validity cases.
- `Tests/TestRisk.mq5` — daily-loss limit, unavailable snapshot, and invalid-configuration cases.
- `Tests/TestRecon.mq5` — recovery refusal and exact-symbol safety cases.
- `Presets/GoldBattleEngine_demo_test.set` — new daily-loss input left at 0; preset remains execution-disabled.
- `Presets/GoldBattleEngine_demo_locked_candidate.set` — separate locked candidate profile: decision/risk/execution off; 0.01 is only a volume target; financial thresholds and magic remain unconfigured.
- `docs/PHASE7_STATUS.md` — this verification and readiness report.

## 2. Confirmed code defects addressed

- Enabling Decision while Control was disabled could pass a reset/empty Control result; initialization now refuses that configuration.
- Invalid or unreadable OHLC bars were skipped while the remaining pipeline could continue. A shared validator now rejects malformed bars, and any such data fault blocks entries for the rest of the session.
- The MarketState machine receives actual battle events and now logs transitions. The actual graph is a **fan-out**: Battle events feed MarketState, Control, and Story; Decision consumes Story plus Control. MarketState remains diagnostic-only because its default rules are uncalibrated and no owner-approved mapping to a directional decision was supplied. No new signal rule was invented.
- No daily-loss gate existed. A server-day snapshot now sums today's trade-deal cash flows and current floating P/L; overnight floating losses count, while overnight gains cannot mask today's losses. If history/state cannot establish the value, the gate rejects. A positive owner-set limit is required by the real-send configuration checks.
- The generic DEMO check did not restrict the broker server. The gateway now permits only the exact `ICMarketsSC-Demo` server and exact `XAUUSD` symbol. This is a code allow-list, **not** evidence that the connected broker was verified.
- Restart support only persisted an idempotency floor, not live orders/deals. Since authoritative recovery is still absent, both EA startup and the real gateway now block real sends explicitly with `RECOVERY_NOT_SUPPORTED`.
- Decision, Risk, and Execution reason summaries are emitted; any future real-send config must request per-bar logs for all three.

## 3. Compilation

- The owner-provided earlier compiler output reported four failures, all from the missing `GBE_RISK_R_BAD_PRICE` identifier. PR #13 added that identifier; the supplied output predates that fix.
- **Current Phase 7 compilation: NOT RUN.** MetaEditor/MT5 is not available in this workspace.
- `git diff --check` and a lightweight delimiter-balance check passed; neither is a substitute for MQL5 compilation.

## 4. Test results

- MQL5 scripts were not executed on this branch.
- Existing suites cover Decision BUY/SELL, WATCH/NO_SIGNAL, cooldown and control-veto behavior; Risk thresholds, spread, RR, margin, volume and exposure; and execution accepted/rejected/partial/timeout/UNKNOWN/deal dedup/overfill/registry retention paths.
- New tests were added for invalid closed bars, daily-loss boundary/unavailable snapshot, and direct RealGateway recovery refusal. **All are NOT RUN.**
- The previously supplied Strategy Tester report is baseline evidence only, not a current-branch run.

## 5. Decision statistics

No current decision run is available. In the supplied baseline, Decision was disabled, so BUY/SELL/WATCH/NO_SIGNAL counts and rejection-reason counts are **not available**. The code retains inert `NO_SIGNAL` defaults; owner policy choices are still required before enabling Decision.

## 6. Risk validation

- No current risk run or live broker specification/account snapshot was supplied.
- The 0.01 lot value in the new candidate profile is a target only and remains subject to the broker's actual min/max/step, tick-value, SL/TP distance, margin, spread, RR, and daily-loss checks.
- No daily-loss limit, spread ceiling, RR minimum, margin ceiling, per-trade risk budget, SL, or TP was invented. The candidate profile leaves these unset and has Risk disabled.

## 7. Execution lifecycle

- Source tests cover accepted/rejected/partial/unknown acknowledgements, deal reconciliation, duplicate identity/ticket, overfill, timeout/cancel uncertainty, and unresolved registry retention.
- Those tests have not been run in this environment. No broker order was sent.
- RealGateway is intentionally non-sendable until recovery support is implemented and validated.

## 8. Restart recovery

**NOT SUPPORTED.** Current persistence does not save the authoritative active-order/deal registry, and broker orders/positions/deal history are not fully reconciled after restart. The new hard block prevents entries rather than trusting an incomplete recovery state.

## 9. Broker verification

**NOT RUN.** The owner's tester history is not a live broker-side transaction. No controlled order, broker acknowledgement, confirmed deal, position reconciliation, safe closure, or outcome record exists. No order was sent, and no explicit approval for an actual transaction was requested or given.

## 10. Final verdict

**NOT READY** — awaiting current-branch MT5 compilation and full test execution, resolution and validation of durable restart recovery, owner-supplied risk limits and decision policy, and (only after explicit approval) a controlled IC Markets DEMO broker-side test.
