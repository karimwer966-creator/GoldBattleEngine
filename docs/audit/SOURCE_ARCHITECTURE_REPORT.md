# SOURCE_ARCHITECTURE_REPORT

**GoldBattleEngine v1.20 — Phase 1 source discovery**
Branch `arena/e41e006d-goldbattleengine`, base `5a28533`.
Date 2026-12-06. **No source file was modified to produce this report.**

## 0. Build capability — read this first

```
metaeditor64 ABSENT   metaeditor ABSENT   wine ABSENT   mql5 ABSENT
```

**No MQL5 toolchain exists in this environment.** Every later phase in this
mission asks for "tests executed" and "PASS/FAIL with supporting test evidence".
Re-read the final gate: *"Never mark a stage PASS without supporting test
evidence."*

Consequently this mission **cannot** reach `PASS`. Any test I write here is
`WRITTEN, UNEXECUTED`, and the strongest verdict available is `CONDITIONAL PASS`
with that limitation stated. I will not simulate a test run.

## 1. Repository inventory

48 source files, 12,595 lines.

| Layer | Files | Lines |
|---|---|---|
| Entry point | `GoldBattleEngine.mq5` | 2,159 |
| Core (types, data, perf, fingerprint) | `Core/*.mqh` (4) | 415 |
| Data structures | `DataStructures/*.mqh` (5) | 560 |
| Analysis | `Analysis/VolatilityAnalyzer.mqh` | 55 |
| Intelligence (Stages 1–4) | `Intelligence/*.mqh` (10) | 2,229 |
| Risk (Stage 5) | `Risk/*.mqh` (3) | 893 |
| Execution (Stage 6) | `Execution/*.mqh` (7) | 2,039 |
| Tests | `Tests/*.mq5` (16) + `TestFramework.mqh` | 7,715 |

Config/state artefacts: `Presets/*.set` (4), `docs/` (18), `Tools/def_inventory.py`.

## 2. Dependency map

`Core/Types.mqh` is the only universal leaf — 14 of 48 files include it, and it
includes nothing. The graph is **acyclic**; verified by the include list below.

```
Core/Types  (leaf)
  ├─ DataStructures/{EventStore,ZoneIndex}
  ├─ Intelligence/{BattleCommon→BattleDetectors→BattleTracker,
  │                ControlAnalyzer, StoryEngine, MarketStateMachine}
  ├─ Risk/RiskTypes ──► Risk/{RiskManager,RiskAdapter}
  └─ Execution/ExecTypes ──► {ExecLedger,ActiveOrderRegistry,Gateway,ExecState}
                                 └─ Gateway ──► RealGateway
                                 └─ TradeExecutor  (also ExecLedger+ActiveOrderRegistry)

Intelligence/LevelBook ──► DataStructures/PriceDeque + BattleCommon
Intelligence/LevelSync ──► Core/DataManager + LevelBook
Core/DataManager       ──► DataStructures/RingBuffer
Intelligence/DecisionEngine ──► StoryEngine + ControlAnalyzer
```

### 2.1 Two couplings worth flagging

1. **`Execution/ExecTypes.mqh` includes `Intelligence/BattleCommon.mqh` and
   `Risk/RiskTypes.mqh`.** Stage 6 therefore depends upward on Stages 1 and 5 at
   compile time. Not a cycle, but the "execution is a leaf" expectation is false.
2. `Risk/RiskTypes.mqh` includes `BattleCommon.mqh` only for `GBE_EPS`-class
   constants. Stage 5 depends on Stage 1 for a constant.

## 3. Six-stage entry points

| Stage | Class | Entry method | File:line |
|---|---|---|---|
| 1 DETECT | `CMarketData` / `CLevelBook` / `CBattleTracker` | `Detect(r, ids)` → `g_battles.OnBar` | `GoldBattleEngine.mq5:1821`, `:492`; `BattleTracker.mqh:46` |
| 2 CONTROL | `CControlAnalyzer` | `OnEvent(e,t)` then `OnBar(t)` | `ControlAnalyzer.mqh:127`; EA `:1834`, `:1839` |
| 3 STORY | `CStoryEngine` | `OnEvent(e)` + end-of-bar close | `StoryEngine.mqh:144`; EA `:1831` |
| 4 DECISION | `CDecisionEngine` | `OnBar(t, story, ctrl)` | `DecisionEngine.mqh:183`; EA `:1851` |
| 5 RISK | `CRiskManager` | `Evaluate(rq, spec, acct)` | `RiskManager.mqh:24`; EA `:1913` |
| 6 EXECUTION | `CTradeExecutor` | `OnBar(risk, gw, sym_hash)` | `TradeExecutor.mqh:28`; EA `:1950` |

### 3.1 Per-bar processing order (closed M5 bar, live path)

1. `Detect(r, g_ids)` → `GBE_SyncLevels` → `g_book.Collect` → `g_battles.OnBar`
2. per emitted event: `g_story.OnEvent`, then `g_control.OnEvent`
3. `g_sm.OnBarClose(r.time)`
4. `g_control.OnBar(r.time)` — score + classification
5. `g_decision.OnBar(r.time, g_story, cr_dec)`
6. `g_risk.Evaluate(...)`
7. `g_exec.OnBar(rr_dec, g_gw_mock|g_gw_real, g_sym_hash)`

**Ordering contract** (asserted in comments at `:1829`): a bar's events are fed
to Story/Control *before* those stages' `OnBar` for the same bar. Decision runs
after both. Risk runs after Decision. Execution runs after Risk.

## 4. Lifecycle paths

| Path | Location | Notes |
|---|---|---|
| `OnInit` | `:1279` | 8 init gates; any failure returns `INIT_PARAMETERS_INCORRECT` / `INIT_FAILED` |
| Warm-up | `WarmUp()` `:511`, called `:1758` | replays history through Detect+Story+ATR with a scratch id generator |
| `OnTick` | `:1752` | data update → per-bar pipeline above; then risk/exec |
| `OnTradeTransaction` | `:1971` | routes broker answers into `g_exec.OnTradeResult` |
| `OnDeinit` | `:2007` | persists restart floor (only when `InpExecPersistState`) |

**Shutdown ordering risk** (to be examined in Phase 7): `OnDeinit` writes state
after the summary prints; if persistence is off, no floor is written and the next
session starts unseeded.

## 5. Stage 6 interfaces and every caller

### 5.1 Gateway abstraction — `Execution/Gateway.mqh:21`

No pure-virtual syntax in MQL5, so **every virtual method fails closed**:

```
Send(in, ack)                       -> false, GATEWAY_NOT_IMPLEMENTED
Cancel(ticket, ack)                 -> false, GATEWAY_NOT_IMPLEMENTED
Modify(ticket, sl, tp, ack)         -> false, GATEWAY_NOT_IMPLEMENTED
Preflight(detail)                   -> GBE_EXEC_R_OK  (no intents involved)
OpenCount()                         -> 0
Kind() -> GBE_GW_NONE   Name() -> "none"   Magic() -> 0
```

### 5.2 Implementations

| Class | File | Role |
|---|---|---|
| `CDryRunGateway` | `Gateway.mqh:59` | in-memory simulation; tickets 1,2,3…; used by every research run |
| `CLiveGateway` | `Gateway.mqh:165` | declared, deliberately unimplemented |
| `CRealGateway` | `RealGateway.mqh:35` | full MT5 path; locked behind release-lock + demo + allow-real inputs |

Instances owned by the EA: `g_gw_mock` (`:168`), `g_gw_real` (`:169`).
Every call site: `:1560` Config, `:1565` Preflight, `:1633/:1956/:2118` OpenCount,
`:1950/:1951` OnBar gateway argument.

### 5.3 `CTradeExecutor` public surface (`TradeExecutor.mqh`)

`Init`, `SeedRestart`, `BarAbs`, `FloorBar`, `LedgerCount`, `Partial`,
`OnBar`, `OnTradeResult`, `LastReason`, `HasLast`, `ReasonCount`, `JournalAt`,
`Intents`, `Filled/Partial/Rejected/Unknown/Expired`, `Bars`, `Fp`,
`RegistrySlotOfIdentity`, `RegistryCapacity`.

## 6. Unverified assumptions carried into later phases

These are stated so no later "PASS" silently rests on them:

1. **No test binary has been run in this environment.** Eight `Tests/*.ex5`
   binaries exist and are `.gitignore`d; their presence proves the tree compiled
   *somewhere*, and `TestPhase3`/`TestFingerprint` were restored in-sync at
   `5a28533`. It does not prove they pass now.
2. The one executed Strategy Tester run on record is 96 minutes
   (`docs/RUN_2025-12-04_XAUUSD_M5.md`), dry-run only.
3. `RECOVERY_NOT_SUPPORTED` means no broker state is restored after restart;
   restart behaviour is therefore **NOT VERIFIED** by any evidence on record.

## 7. Findings that Phase 2 and 3 must resolve

Recorded here as discovery output, not yet acted on.

### F-01 — risk rejection counter conflates six categories

`Risk/RiskManager.mqh:108` increments `m_rejected` inside `EndBar()`, and **26 of
the 27 `EndBar` call sites are refusals**. Classified against the enum
(`RiskTypes.mqh`):

| Category | Codes | Should count as a risk rejection? |
|---|---|---|
| **Not a risk decision** | `DISABLED`, `NO_REQUEST` | **No** — upstream state |
| **Request invalid** | `BAD_PRICE`, `NOT_CONFIGURED`, `NO_STOP`, `BAD_SPEC`, `ACCOUNT_INVALID` | Arguable — the request never became evaluable |
| **Environment unknown** | `EXPOSURE_UNKNOWN`, `DAILY_LOSS_UNKNOWN`, `SPREAD_UNKNOWN`, `MARGIN_UNKNOWN`, `BAD_SPEC`(dup) | **No** — fail-closed on missing data |
| **Genuine risk refusal** | `VOLUME_BELOW_MIN/ABOVE_MAX/NOT_STEP`, `STOP_TOO_CLOSE`, `MIN_RR`, `COOLDOWN`, `DUPLICATE_LEVEL`, `RISK_OVER_BUDGET`, `EXPOSURE_OVER`, `MAX_POSITIONS`, `MARGIN_OVER`, `SPREAD_OVER`, `DAILY_LOSS_LIMIT` | **Yes** |

**Measured impact:** the recorded run shows `approved=1531`, `rejected=31658` of
33,189 bars, of which `NO_REQUEST=31658` alone. Risk performed **zero** refusals;
the entire `rejected` figure is upstream silence. This confirms F-01 exactly as
reported, with a specific decompositional rule rather than a one-off exception.

Also noted: two reasons appear **twice** in the call-site list (`BAD_SPEC` ×2,
`EXPOSURE_UNKNOWN` ×2). Not a bug, but Phase 2 must not double-count a path that
can be reached from two guards.

### F-02 — mock lifecycle: `m_open[]` has no completion transition

`Gateway.mqh:59` state machine today:

- `Send` → allocates slot, sets `m_open[idx]=true`, `m_open_count++` (`:132-134`)
- `Cancel(ticket)` → finds slot, sets `m_open[i]=false`, `m_open_count--` (`:146-147`)
- **No other path ever clears `m_open[]`.** There is no "fill completed" or
  "position closed" transition.

`TradeExecutor.mqh:420` refuses when `max(reg_open, gw.OpenCount()) >= max_open`,
so with `max_open=1` the gateway is latched after the first `Send`. Confirmed by
the recorded run: 1,531 approvals → **1** intent, `MAX_OPEN=1530`.

This is precisely the defect the mission describes as *"the first simulated
operation may set an open-state flag without a corresponding completion
transition."*

## 8. Phase 1 conclusion

Discovery complete. Architecture is acyclic, stages are cleanly separated, and
the per-bar ordering contract is explicit in code. Two defects (F-01, F-02) are
confirmed against source with exact call sites and log corroboration.

**No source file was modified.** Phase 2 (F-01) and Phase 3 (F-02) are blocked on
one thing: MQL5 compilation, without which neither fix, nor its regression test,
can be executed. Both can be *written* here; neither can be *verified*.
