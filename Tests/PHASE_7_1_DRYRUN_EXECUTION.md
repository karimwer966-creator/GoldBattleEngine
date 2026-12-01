# Phase 7.1 — signal-driven dry-run execution

This profile exercises the live analysis chain through the executor without sending broker requests:

`Detector → Story → Decision → Risk → Executor → in-memory dry-run gateway`

It uses actual detector/story output. `InpTestSignal=0` disables synthetic injection. The Decision policy mapping (broken story → BUY, unbroken story → SELL) is only a harness to exercise both paths; it is not a trading strategy or profitability claim.

## Safety and expected result

Load `Presets/GoldBattleEngine_dryrun_signal_execution.set` in MT5 Strategy Tester. The profile requests `AUTO`, enables Decision/Risk/Executor, but leaves **both** real-send controls off:

- `InpExecReleaseLock=false`
- `InpExecAllowRealSend=false`

With these switches off, the EA chooses `dryrun` / `mock(in-memory)`, not `CRealGateway`. No `OrderSend` is issued and no broker order can result from this profile. A valid, risk-approved signal can increment `filled(mock)` and the mock open count. These mock fills are internal only: they do **not** appear as positions/deals in MT5 Strategy Tester Results and do not produce a meaningful strategy P/L.

The risk fields (`0.01` lots, 500-point SL, 1000-point TP, account-currency risk cap `10`) are illustrative harness values so the risk path can validate and approve/reject intents. They are not recommended financial settings. Adjust only for test mechanics; this setup is not calibrated for trading.

## Run steps

1. In MetaEditor, compile the current branch's `GoldBattleEngine.mq5`; ensure zero errors. In Tester select the newly compiled EX5, **not** an older `GoldBattleEngine-main` copy.
2. Select `XAUUSD`, `M5`, and a historical period with enough history. Prefer **Every tick based on real ticks** when the broker has that history; otherwise note the selected tick model.
3. Load `GoldBattleEngine_dryrun_signal_execution.set` in the Inputs tab. Confirm the values above, plus `InpDecEnabled=true`, `InpRiskEnabled=true`, `InpExecEnabled=true`, `InpExecMode=2`, and `InpTestSignal=0`.
4. Run the test and save the full Experts/Journal log.

## Review

- Startup should report `[EXEC] enabled` with `gateway=dryrun`, `fills=mock(in-memory)`, `release_lock=OFF`, and `allow_real_send=off`.
- Review `[DECISION] bars=... setups=... buy=... sell=...`, `[RISK] approved=... rejected=...`, and `[EXEC] bars=... intents=... filled=... (mock=...)`.
- For an end-to-end mock fill, expect `filled(mock)>0`; if zero, inspect Decision reasons and Risk reasons to see which gate prevented an intent. A successful zero-fill run is not evidence that an order was opened.
- Require `[DECISION] replay from store: MATCH`; also review `[CONTROL]` and `[STORY]` replay results.

This is a wiring/replay check only—not broker execution, MT5 Tester trade accounting, execution readiness, or profitability. Keep this profile in Strategy Tester; do not change either send lock or attach it to a trading terminal/chart.
