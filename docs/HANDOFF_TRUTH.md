# HANDOFF — ground truth for whoever picks this up

Written 2026-12-06 at the end of Phase 7B. This document exists because five
phases of work produced a large amount of code that **has never been compiled**,
and a body of reports that use the word "CLOSED" in a sense narrower than most
readers will assume. Read section 6 before trusting any earlier report.

---

## 1. Status

| | |
|---|---|
| Compilation status | **NEVER COMPILED** (this tree) |
| Test execution status | **ZERO EXECUTED** (this tree) |
| Gate status | **G1–G7 CONDITIONAL PASS** — reason: toolchain absent |
| Build state | **READY-FOR-COMPILE** |
| Production status | **NOT PRODUCTION-READY.** No configuration may send real money. |
| Recovery flag | `GBE_REAL_RECOVERY_SUPPORTED = false` (`RealGateway.mqh:52`) |

## 2. Counts — measured, not estimated

Measured with `find`/`wc` on this tree, because the figures in earlier reports
(~57 files, ~15,000 lines) did not match.

The source-line figure was 9,605 when first written and is 9,639 now: the 49
compile fixes added 34 net lines. Counts in this document are re-measured, not
carried forward, so if this number disagrees with an older report, this one is
newer — but treat any number here as valid only for the commit it was measured on:

| | |
|---|---|
| Source `.mqh`/`.mq5` (excluding `Tests/`) | **31 files**, **9,639 lines** |
| Test `.mq5` files | **30** |
| Test source lines (incl. `TestFramework.mqh`) | **12,002 lines** |
| Compiled `.ex5` binaries in the repo | **8** (at base commit `5a28533`) |
| Tests ever executed *in this sandbox* | **0** |

## 3. What was built

**Detection / Control.** Reads OHLC history and produces per-bar control values
and a market context: session, trend, volatility, spread. No trading decisions
are made here — it exists only to describe the current bar.

**Story.** Turns the control values into a narrative state (broken or unbroken
structure) and a replay fingerprint, so the same input always yields the same
story. Verifiable without a broker.

**Decision.** Maps story states to a directional intent — BUY, SELL, or
NO_SIGNAL — under operator-chosen policies, with a coherence check that refuses
contradictory policy pairs rather than silently preferring one.

**Risk.** Sits between intent and order. Size from lots or from a money budget,
stop-loss and take-profit in points, then a series of independent gates: spread,
risk-per-trade, cumulative open risk, margin, daily loss, and a minimum
reward-to-risk ratio. Each gate can refuse an intent, and the refusal is logged
with a reason code.

**Execution.** Owns the lifecycle of an intent: deduplication, a reservation
slot capped at `max_open`, a timeout after N bars, and close handling that always
confirms with the broker rather than assuming a cancel worked. Two gateways
implement the same interface — a dry-run gateway that fills nothing, and a real
gateway that refuses unless several independent locks are open.

**Recovery.** Rebuilds state after a restart by asking the broker what is
actually open, comparing it against what was persisted, and classifying each
difference: a position the broker has that we expected (keep), one we did not
expect but which has both SL and TP (adopt), one with no protection (block
further trading), or one we expect that the broker does not have (ghost).

**Persistence.** Writes execution state to disk with a checksum and a format
version, so a truncated or hand-edited file is rejected rather than half-read.

**Production preset.** `Presets/production_personal.set`. **Demo-only and
dry-run, as of Phase 7B.** It initialises, and it cannot send a real order. It
describes an execution profile; it does not authorise one.

## 4. Defects by status

| ID | Defect | Status |
|---|---|---|
| **F1** | Preset could not initialise on any account | **FIXED (Phase 7B)** — see below |
| **F2** | `TestRecon` asserted a verdict its own magic could no longer reach | **FIXED (Phase 6)** |
| **F3** | `OnInit` has zero test coverage | **DEFERRED to Phase 7A** |
| **F4** | Recovery flag inert (init blocks before it is read) | **DEFERRED to Phase 7A** |

**F1 was not a one-line fix.** Phase 7B was instructed to change only
`InpExecDemoOnly` to `true`. That alone would have produced a second dead
document. `real_demo_requested` (`OnInit :1320`) is
`InpExecEnabled && Mode==AUTO && InpExecReleaseLock && InpExecAllowRealSend`.
With the lock and send switch still `true`, that is **true**, so init enters the
block at `:1322` and demands `ACCOUNT_SERVER == "ICMarketsSC-Demo"`, failing at
`:1330` with `DEMO_IDENTITY_UNVERIFIED` on any other broker — before the
`NOT_DEMO` gate is ever reached. Closing both switches makes the expression
false, init skips that block, and the executor runs against the dry-run gateway.
All three keys were changed. The preset now describes a configuration that
actually starts.

## 5. Phase 7A checklist — verbatim order

1. Get a Windows machine with MT5 + MetaEditor installed, or wine with a
   working MT5. Note that the **eight `.ex5` files in `Tests/` prove a
   MetaEditor was used on this project at some point**; they were committed at
   base `5a28533` and none of them covers the recovery, G6, persistence or
   timeout work.
2. Compile. **Expect errors.** Start here:

   ```
   metaeditor64.exe /compile:"<repo>\GoldBattleEngine.mq5" /log:"<repo>\compile.log" /inc:"<repo>"
   ```

3. Fix each error. One commit per defect.
4. Compile every test `.mq5` individually. A test that does not compile is FAIL.
5. Run every test. Fix each FAIL, re-running only that test first, then the full
   suite to prove no regression.
6. Strategy Tester: XAUUSD M5, 2025.01.02 → 2026.12.05, every tick, using
   `Presets/production_personal.set`.
7. Run the gate-ON tests: `InpRiskMaxSpreadPoints=50`, `InpRiskMaxDailyLossMoney=50`,
   `InpRiskMinRR=1.5`. A gate that never fires in a range where it should is not
   wired. These were **only ever tested switched off**.
8. Two-week demo restart test: open one trade, kill the terminal, restart, assert
   no duplicate, SL/TP restored, `open_bar` from `POSITION_TIME`. Repeat with the
   history cache cleared, to observe `source=RECOVERY_FALLBACK`.
9. **Then**, and only then, flip `GBE_REAL_RECOVERY_SUPPORTED = true` — in its own
   commit, with the step-8 evidence attached.

## 6. Known-unverified assumptions

- Every "static check passed" in earlier reports means: braces balance,
  declarations resolve, preset keys map to real inputs. **It does not mean the
  code compiles.** Static checks cannot see type errors, wrong API signatures, or
  a missing `#include`.
- Every "**[X] CLOSED**" means *code written with the right shape*. It does not
  mean *executed and passed*. The three recovery conditions closed in Phase 5
  (B1, B2, B3) are closed in that sense only.
- Every "PASS" that was upgraded from CONDITIONAL is CONDITIONAL again, because
  no evidence was ever produced for it.
- The preset runs on demo only, in dry-run execution. It cannot place an order.
- F2's fix is itself uncompiled. It was found by reading, and the fix was
  verified by reading.

## 7. Safety notice

Attempting to run this build on a real account fails closed:

- With the current preset (`InpExecDemoOnly=true`), a real account is refused by
  the gateway's `NOT_DEMO` gate.
- With `InpExecDemoOnly=false`, init refuses immediately at `:1298` with
  `INIT_PARAMETERS_INCORRECT`.
- If both of those were relaxed, `:1344` still refuses with
  `RECOVERY_NOT_SUPPORTED`, and `GBE_REAL_RECOVERY_SUPPORTED=false` refuses again
  inside `Preflight`.

Four independent refusals. This is intentional and correct. None of them is
evidence that the code **works** — only that it will not send.

## 8. Q28 — the first thing to do, as one command

```
metaeditor64.exe /compile:"<repo>\GoldBattleEngine.mq5" /log:"<repo>\compile.log" /inc:"<repo>"
```

Then read `compile.log`. Nothing else in this repository is worth doing before
that command has produced output.

## 9. Sign-off

This build is READY-FOR-COMPILE. It is not PRODUCTION-READY. A session with
MetaEditor must execute Phase 7A before any production claim.
