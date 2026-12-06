# GoldBattleEngine — working status (post-v1.20)

**Date:** 2026-12-06
**Branch:** `arena/dc006e94-goldbattleengine` (base `4ea47e3`) — `#property version` is deliberately left at `1.20`; bumping it is a release step and this branch is uncompiled.
**Compiler:** **NOT AVAILABLE.** `metaeditor64`, `metaeditor`, `wine`, `mql5` are all absent from
this environment. Nothing in this document is a compilation result or a test result.

## 0. Verdict in one line

**NOT COMPILED, NOT TESTED, NOT VERIFIED.** Every MQL5 change listed below is
`IMPLEMENTED` (source-level, statically reviewed) and carries an
unexecuted regression test. Any number in this file that comes from an executed
process comes from Python, and is labelled as such.

## 1. Status vocabulary used here

| Status | Meaning |
|---|---|
| `IMPLEMENTED` | Source changed in this branch. Not compiled. |
| `VERIFIED (offline, non-MQL)` | Reproduced by an independent Python reimplementation of the algorithm; deterministic, rerunnable. Says nothing about the MQL5 compilation of that algorithm. |
| `BLOCKED` | Cannot proceed. Reason stated. |
| `WITHDRAWN` | Reported earlier in this work, then disproved by re-reading the source. Listed so the correction is auditable. |

No item in this document is `TESTED` or `VERIFIED` in the sense that requires a
MetaTrader terminal.

## 2. What this branch changes (all `IMPLEMENTED`, none compiled)

Ten files, +466/-19 lines. Each change is a single audit finding; no finding is
bundled with another.

| ID | File | Change | Regression test |
|---|---|---|---|
| CB-01 | `GoldBattleEngine.mq5` (`OnDeinit`), `Execution/TradeExecutor.mqh` (`BarAbs()`) | The restart floor is now persisted as the **absolute** bar (`m_bar_base + m_bars - 1`) instead of the session-local `Bars() - 1`, which resets to 0 every session and rewrote the floor to a bar range already used. | `Tests/TestRecon.mq5::TestRestartFloor` (`BarAbs() == 6`, `Bars()-1 == 0`) |
| CB-02 | `Execution/RealGateway.mqh` | `retcode == 0` means *"no answer from the server"*, not *"the broker refused"*. Both failure paths (`OrderSend` false, and accepted-without-retcode) now report `UNKNOWN_OUTCOME`. An order that may exist is never recorded as rejected. | `TestRecon::TestNoRetcodeIsUnknown` (both arms) |
| CB-05 | `Intelligence/BattleCommon.mqh` (`GBE_TfIndex`), `Intelligence/BattleTracker.mqh` (`Init(...,exact_tf_atr)`, `SetAtr`/`ClearAtr`), `GoldBattleEngine.mq5` (input, per-tf ATRs, `UpdateTfAtr`), `Core/ConfigFingerprint.mqh` | A level was normalised by the **M5** ATR regardless of its own timeframe, so a D1 level was judged against M5 volatility — both its threshold (`attack_k*ATR`) and its strength (`range/ATR`) were mis-scaled. Opt-in `InpAtrPerTimeframe` (default `false`) supplies the level's own ATR. Default path is byte-identical. | `Tests/TestPhase3.mq5::TestPerTimeframeStrength`; `Tests/TestFingerprint.mq5` variant 16 |
| CB-08 | `Execution/ExecTypes.mqh` (`GBE_ExecStateFromRetcode`) | `retcode 0` mapped to `REJECTED`; it now maps to `UNKNOWN` so no caller can read a missing answer as a denial. | `TestRecon::TestRetcodeMapping` |
| CB-09 | `Execution/ExecTypes.mqh`, `Execution/TradeExecutor.mqh` (`ExpireOld`), `GoldBattleEngine.mq5` (`ExecReasonName`) | A reservation that never had a ticket is `NEVER_SENT`, not `TIMEOUT`: nothing was cancelled and nothing times out at the broker. `GBE_EXEC_R_NEVER_SENT = 22`, table grew to 23. | `TestRecon::TestNeverSentIsNotTimeout` (vocabulary + regression only — see §4) |
| CB-11 | `Execution/TradeExecutor.mqh` (`EndBar`), `Tests/TestRecon.mq5` | `EndBar()` wrote `m_reason[reason]++` with no range check, while `ApplyState()` and `ReasonCount()` both guard the same array. A gateway returning a foreign or unset code would have written outside the 23-entry table. Now clamped to `UNKNOWN_OUTCOME` so the bar is still accounted for. The table's shape (23 unique, contiguous, in range) is asserted. | `TestRecon::TestReasonTable` |
| CB-10 | `GoldBattleEngine.mq5` (safety banner) | The startup banner promised reasons the engine could never print (`DEMO_ACCOUNT_REQUIRED`, `ORDER_TICKET_MISSING`, …). It now lists the real `GBE_EXEC_R_*` names and the situation-token group separately. | Print-only; reviewed against `ExecReasonName` |

### Fingerprint decision (important, not cosmetic)

CB-05 changes which events fire, not just their strength. The ATR is the
threshold in `CAttackDetector` and `CDefenseDetector`, so substituting a
higher-timeframe ATR can **suppress** an event. Hence the flag must participate
in the config fingerprint, and it does — appended **only when enabled** — so the
archived golden value `EFAAEAF1CE71C0B0` is unchanged and a per-timeframe run
cannot reuse an event file written under the old logic.

## 3. `VERIFIED (offline, non-MQL)` — exactly one item

The config-fingerprint identity was reproduced byte-exactly by an independent
Python reimplementation of `CFingerprint` (FNV-1a 64 over `name=value;`, doubles
via `DoubleToString(v,8)`):

| Fingerprint | Documented | Computed | Result |
|---|---|---|---|
| event stream (default config) | `EFAAEAF1CE71C0B0` | `EFAAEAF1CE71C0B0` | MATCH |
| Control v2 (288 bars) | `6F32040EB3005BAE` | `6F32040EB3005BAE` | MATCH |
| Story v1 (cap 64) | `4B5673A01BAA9D51` | `4B5673A01BAA9D51` | MATCH |
| Decision v1 / v2 (4 values) | `10C2FB88251560EF`, `3373D7E3A2045785`, `2B2B3F9FAFE7EAB7`, `DEE75EC7D764FCFC` | same | MATCH |
| **Risk v11 / v12** | `69FC67C83AC5CBD7`, `9BE21A16C5FE0453` | **not reproduced** | **GAP** |

Configuration for the event-stream value: symbol `XAUUSD`, `logic=3`,
`windows=[5,10,24,48,0]`, `attack_k=0.5`, `tail_ratio=0.5`, `break_closes=2`,
`expire_bars=24`, `max_battles=64`, `m5_bars=10000`, `htf_bars=1000`, `atr=14`.
Method: field names and `name=value;` framing taken from
`Core/ConfigFingerprint.mqh`; no MQL5 execution.

The Risk mismatch is **not** a claimed code bug. The field list that produced
those two values is not documented, and an exhaustive prefix/field-subset search
did not find it. It is recorded as a **provenance gap**: the Risk fingerprints
must be treated as unreproducible until the producing field list is written
down.

`Tests/TestFingerprint.mq5` now asserts the event-stream value as a constant
instead of only printing it.

## 4. Honest limitations of the new tests

These are stated in the test sources themselves, not only here:

- **CB-09's `NEVER_SENT` branch is defensive and currently unreachable.** No
  public executor flow leaves a reservation with `ticket == 0` in a non-final
  state: `OnBar` always resolves the reservation in the same call. The test
  therefore pins the vocabulary and the pre-existing refusal behaviour, and
  builds the *state* it guards against through `CActiveOrderRegistry::Reserve`
  directly. It does not claim to execute `ExpireOld`'s new branch.
- **The `EXPIRED/TIMEOUT` reason transition is not covered.** `CDryRunGateway`
  always opens orders `FILLED`, so nothing lingers long enough to age out. That
  path needs a gateway stub that acknowledges without filling (and then fails or
  succeeds a cancel). Not written, because it would add a new test double while
  the branch cannot be compiled at all.
- **No test here has been executed.** Brace/paren/bracket balance was checked
  mechanically per file, and symbol existence was checked by grep. That is not
  compilation and must not be reported as such.

## 5. Corrections to earlier findings in this work

Recorded because two of them were reported before being disproved:

- **`fw[4] = InpWinM5;` "missing"** — false. It exists; an earlier `sed` range
  truncated the statement. Withdrawn.
- **"SeedRestart can accept a floor below already-processed bars"** — false as
  originally framed. Bar numbering is continuous/absolute (`base + i`), so the
  ledger's refusal of `bar <= floor` can only fire in the correct direction.
  The real defect was narrower (§CB-01) and is what was fixed. Withdrawn.
- **Per-timeframe ATR "only re-weights events"** — false; it also changes
  detection thresholds. Corrected in the code comments and in the test.
- **`UpdateTfAtr` fed a still-forming bar into the ATR** — a look-ahead leak I
  introduced, then found and fixed. `CMarketData` holds every bar closed as of
  the *load* time, not as of the M5 bar `T` being replayed, and `CMarketData::Bar`
  indexes newest-first. So index 0 is the newest bar, which is exactly the one
  still forming at a historical `T`. The scan skipped it with `continue` but then
  applied `[fresh-1 .. 0]`, i.e. it applied that skipped bar *and* moved the
  watermark onto it. Fixed by recording the first usable index and applying
  `[first+fresh-1 .. first]`.
  **Verified in Python** (not MQL5): a faithful model — frame loaded at a global
  NOW, warm-up replaying T forward, D1/H4/H1/M15/M5, 600 M5 steps — gives
  **5 mismatches vs a ground-truth "closed at T and newer than the watermark"
  reference for the buggy version and 0 for the fixed one**, plus a
  no-double-counting check. The old version was wrong once per timeframe, at the
  first T where a higher-timeframe bar was forming.
  The row selection now lives in `GBE_SelectClosedRows()` (BattleCommon.mqh), a
  pure function that takes the row timestamps and returns `(first, count)`. The
  EA calls it and `TestPhase3::TestClosedRowSelection` calls it too, so the
  tested code is the shipped code rather than a look-alike. That test also walks
  600 M5 closes across all five timeframes and compares against a ground-truth
  reference loop.
  **Executed:** the selector's algorithm and every assertion of that test were
  ported to Python and run — all assertions pass, ground-truth walk
  0 mismatches. My first hand-computed expectations in that test were wrong
  (I wrote counts of 2 and 3 where the frame gives 4 and 5) and were corrected
  against the executed port, not by re-reading the code.
  `CMarketData` itself is still only exercised at init and on the live path, so
  the wiring inside `UpdateTfAtr` remains without an MQL5 test.
- **My first Python harness for the above was itself wrong** — it filtered the
  frame by `T` instead of by NOW, which made the buggy loop look correct. The
  confirmation only appeared after the harness was made faithful. Recorded
  because "test passes" from a bad harness is worse than no test.
- **`BattleAtrSet *` as a function parameter** — a compile-breaker I introduced.
  MQL5 does not accept a pointer to a struct; every pointer in this codebase is
  to a *class* (`CMarketData *`). Replaced with tracker-owned members
  (`SetAtr`/`ClearAtr` + an `Init(..., exact_tf_atr)` overload), so the
  single-argument `Init` and the single-`OnBar` signature used by every existing
  caller are unchanged. Caught by static review, **not** by a compiler.

## 6. BK-1 … BK-9: not found, work stopped

The mission requires `BK-1 … BK-9` to be extracted from the repository and
explicitly forbids guessing their meaning. A repository-wide search
(`grep -rInE "BK[ _-]?[0-9]"`, all files, excluding `.git`) finds **zero**
occurrences, and there is no backlog / work-package artefact in any form.
`docs/` contains audits, designs and status reports, but no BK taxonomy.

Groupings referenced in the mission (BK-1, BK-2, BK-5, BK-6 / BK-3, BK-4, BK-8 /
BK-7, BK-9) therefore cannot be mapped to repository work items without
inventing them. **This is a hard blocker on the mandated dependency ordering**,
not a reason to improvise one. What follows is the work that *is* identified by
this branch's own audit findings, labelled by finding ID only.

## 7. What remains blocked

| Item | Status | Blocker |
|---|---|---|
| Compile the EA and the four test scripts | `BLOCKED` | No `metaeditor64` / MQL5 toolchain in this environment |
| Run `TestRecon`, `TestPhase3`, `TestFingerprint`, `TestIntegration` | `BLOCKED` | Same |
| Any Strategy Tester run, any demo verification | `BLOCKED` | Same; no terminal, no account |
| Risk fingerprint provenance | `BLOCKED` | Producing field list not documented; unreproducible |
| BK-3/BK-4/BK-8, BK-7/BK-9 (Group B/C per the mission) | `BLOCKED` | BK taxonomy absent (§6) |

## 8. Next action, in order

1. Compile `GoldBattleEngine.mq5` and the four `Tests/Test*.mq5` scripts on a
   machine with the MetaTrader 5 toolchain. Fix compile errors before anything
   else. Nothing in this branch may be described as working until that passes.
2. Run the four test scripts; the expected shape is `ALL PASSED` with a test
   count above the previous baseline.
3. Only then: re-derive the Risk fingerprint field list, or declare it
   permanently unreproducible and stop citing those two values.
