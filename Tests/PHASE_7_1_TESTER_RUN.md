# Phase 7.1 — safe Strategy Tester run (Decision only)

The supplied 2026-11-30 log is a valid **upstream baseline run**, not a Phase 7.1 Decision/Risk run: it used `GoldBattleEngine-main\\GoldBattleEngine.ex5`, with `InpDecEnabled=false`, both Decision policies set to `NO_SIGNAL`, Risk off, and 1-minute OHLC tick generation. It cannot demonstrate Decision outputs or the current source changes.

## Use this profile

Load `Presets/GoldBattleEngine_decision_validation.set` in the MT5 Strategy Tester Inputs tab. It enables the real detector → Story → Decision pipeline and per-bar Decision diagnostics; it does not enable synthetic signals, Risk, or Execution. Confirm in the loaded inputs:

- `InpDecEnabled=true`; broken policy `BUY`, unbroken policy `SELL`; per-bar Decision logging on.
- `InpRiskEnabled=false`.
- `InpExecEnabled=false`, `InpExecMode=0`, `InpExecReleaseLock=false`, `InpExecAllowRealSend=false`.
- `InpTestSignal=0`, `InpTestSignalAck=false`.

These policies are **test mappings**, not a trading strategy or recommendation. They are intentionally chosen to exercise both story states; they do not claim a profitable or market-valid strategy. Decision/Risk unit scripts remain the place to test policy/coherence matrices and risk gates independently.

## Build and tester setup

1. Compile the current branch's `GoldBattleEngine.mq5` and confirm MetaEditor reports zero errors. Do not select a stale `GoldBattleEngine-main\\GoldBattleEngine.ex5`; select the newly compiled artifact from this branch.
2. In MT5 Strategy Tester select `XAUUSD`, `M5`, and the desired historical window. For a comparable run use 2026-01-01 through 2026-11-29.
3. Select **Every tick based on real ticks** if the broker history offers it. The supplied log used **1 minute OHLC ticks**, so it is not a real-tick test.
4. Load the profile above, start the test, and save the full Experts/Journal output. Do not turn on execution or alter the execution preset.

## Review the output

- Startup shows `Decision enabled=YES`, `Risk=off`, `exec=off(none)`, and the safety line still reports REAL accounts blocked.
- Per-bar `[DECISION] bar=... dir=... reason=...` lines should expose `WATCH` and the exact reason. `[DECISION] setup ... -> BUY/SELL` lines are produced only from detector/story output, not synthetic test injection.
- End-of-run `[DECISION] bars=... setups=... buy=... sell=...` and `[DECISION] reason_count ...` lines summarize the run.
- Require `[DECISION] replay from store: MATCH`; also retain `[CONTROL] replay from store: MATCH` and `[STORY] replay from store: MATCH`.
- Confirm no `[EXEC] enabled` line and no orders/deals in Tester results. With this profile execution is disabled; do not use a live terminal or enable any send switch for this validation.

A successful Strategy Tester run validates only the configured analysis/decision replay for that data/model. It does not establish Risk readiness, execution readiness, profitability, or real-tick coverage unless the selected model and its history actually provide real ticks.
