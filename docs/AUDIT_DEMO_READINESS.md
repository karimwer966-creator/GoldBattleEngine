# DEMO READINESS AUDIT — GoldBattleEngine v1.20 / Phase 6 / Exec v4

Baseline audited: `main` @ `319f05a` (PR #7 merged).
Working branch: `arena/9dc6cb80-goldbattleengine` (branched from `319f05a`).
Scope of this document: the audit that was performed **before** any implementation, the
findings it produced, and the disposition of each finding on this branch.

> **Verification limit, stated up front.** The environment used for this work has no
> MetaEditor, no MetaTrader 5 terminal, no Strategy Tester and no broker account. Nothing in
> this document is a compiler result, a test run or a tester result. Every statement below is
> either (a) an inspection of the repository text, or (b) a Python model of the executor
> arithmetic used to check the numbers the MQL5 tests expect. Both are labelled where used.
> See `docs/DEMO_TEST_GUIDE.md` for the exact commands the owner must run to turn any of this
> into evidence.

---

## 1. Method

1. Fetched and verified the base commit and a clean tree before touching anything.
2. Read every document in `docs/`, including `HANDOFF_v1.20.md` §7 (v1.20.2 work list).
3. Read every header in `Core/`, `Analysis/`, `DataStructures/`, `Intelligence/`, `Risk/`,
   `Execution/` and the EA itself, in the order data flows.
4. Traced the live path end to end: `OnInit` → `OnTick` → `CMarketData::Update` →
   `Detect` (ATR, levels, battle detectors, tracker) → `Record`/`CEventStore` →
   `CStoryEngine` → `CControlAnalyzer` → `CDecisionEngine` → `CRiskManager` →
   `CTradeExecutor::OnBar` → `CGBE_Gateway::Send`, and the return path
   `OnTradeTransaction` → `CTradeExecutor::OnTradeResult` / `OnDealFill`.
5. Grepped for every call site of every layer to decide **wired vs orphan**: a module that is
   compiled but never fed is not a working module.
6. Marked each row with what the code actually does, not with what its header claims.

Legend for **Status**:

| Status | Meaning |
|---|---|
| `OK` | implemented, wired into the live path, exercised by a test |
| `OK-DIAG` | implemented and fed, but its output does not influence any downstream layer |
| `PLACEHOLDER` | implemented, but its numeric defaults are explicitly uncalibrated |
| `NEW (branch)` | did not exist at `319f05a`; added on this branch, not yet compiled |
| `DESIGN-ONLY` | specified, deliberately not implemented |
| `LOCKED` | implemented but unreachable unless the owner removes a lock |

---

## 2. The 20-row audit table

| # | Module | Existing implementation (traced) | Status at `319f05a` | Required action |
|---|---|---|---|---|
| 1 | **DataManager** (`Core/DataManager.mqh`) | `CMarketData::Load()` seeds with `CopyRates(symbol, tf, 1, cap)` = closed bars only (shift 1 and older). `CMarketData::Update()` re-reads `[m_last_closed+1 … last_closed]` and pushes oldest-first. `CDataManager` owns 5 frames (D1/H4/H1/M15/M5) with a single `m_gate` so all timeframes advance together only when every frame is ready. | `OK` | Keep. The multi-bar gap path (reconnect / weekend) is **not covered by any test** — `TestLevels` is the only suite that touches `CDataManager` and it needs a terminal. Verify in the tester; see F2. |
| 2 | **VolatilityAnalyzer** (`Analysis/VolatilityAnalyzer.mqh`, `CIncrementalATR`) | Incremental ATR with a seed sum, `IsReady()` gate, `Value()`. Fed **after** the bar's battle detection, so a bar's ATR cannot include itself (`OnTick`: `Detect` → … → `g_atr.Update`). | `OK` | Keep. No dedicated unit suite; covered indirectly. Low priority. |
| 3 | **MarketStateMachine** (`Intelligence/MarketStateMachine.mqh`) | Rule table (17 default rules; the startup line prints the live count as `rules=`), `Process(event)` with side/strength filters, dwell timeout via `OnBarClose`, `State()/Previous()/Since()/DwellBars()/RuleCount()`. Fed in `OnTick` with every recorded event. | `OK-DIAG` + `PLACEHOLDER` | Its classification is **read only for logging** (`[STATE]`, new `[MARKET_STATE]`). Default rules are uncalibrated. Wiring it into decision/risk would be a strategy change: **not done**, reported as F3 with an owner decision required. |
| 4 | **LevelBook** (`Intelligence/LevelBook.mqh`) | Per-timeframe price windows (`CPriceWindow`), `Enabled(k)`, `Push(rates, T)` refuses bars not closed at `T`, `Collect()` emits at most high+low per frame as `BattleLevel`. | `OK` | Keep. The design is window high/low only (no zones, no clustering) — documented, not a defect. |
| 5 | **LevelSync** (`Intelligence/LevelSync.mqh`) | Free function `GBE_SyncLevels(book, data, T)`: binary-searches the first bar newer than `LastTime(k)`, pushes oldest-first, stops when `book.Push` refuses. No future leakage by construction. | `OK` | Keep. |
| 6 | **BattleTracker** (`Intelligence/BattleTracker.mqh`) | Active-set of battles with id/level/side/lifecycle, `Created/Expired/Evicted/ActiveCount/Overflow`, capacity `InpMaxBattles`, eviction path. | `OK` | Keep. The `[BATTLE] lifecycle` line already proves `created == expired + evicted + active`. |
| 7 | **BattleDetectors** (`Intelligence/BattleDetectors.mqh`, `CAttackDetector`, `CDefenseDetector`) | Attack = approach within `InpAttackK * ATR` plus tail ratio; defense = wick rejection; break/rejection handled in `Detect()`. Thresholds come from EA inputs, not from code constants. | `OK` | Keep. Thresholds are owner-supplied inputs; they were **not** tuned here. |
| 8 | **EventStore** (`DataStructures/EventStore.mqh`) | Append-only file with header, config fingerprint, version, archive-on-config-change, `Read(i)`, `Count()`, `Flush/Close`. Replay reads the same records. | `OK` | Keep. `[STORE]` lines report fingerprint and record count. |
| 9 | **ControlAnalyzer** (`Intelligence/ControlAnalyzer.mqh`) | Weighted window score over recorded events, per-timeframe breakdown, hysteresis state machine, `Skipped/Overflow/Bars`, `Result()`. | `OK` + `PLACEHOLDER` | Keep. `InpCtrlThreshold=0.20` / `InpCtrlHysteresis=0.05` are **placeholders** and are labelled as such in the startup line. Calibration is an owner decision (F4). |
| 10 | **StoryEngine** (`Intelligence/StoryEngine.mqh`) | Story lifecycle with end classes as **counts only** (`expired_unbroken`, `expired_broken`, `ambiguous_end`, `orphan_end`), no interpretation. | `OK` | Keep. |
| 11 | **DecisionEngine** (`Intelligence/DecisionEngine.mqh`) | `BUY/SELL/WATCH/NO_SIGNAL` with policies (`broken`/`unbroken`), control veto, `min_events`, `max_candidates`, cooldown, evidence ids, `ReasonCount`, config fingerprint, replay check. **v1.20.4: contract v2** — structural coherence (`INCOHERENT`) + allowed-direction filter (`DIRECTION_BLOCKED`), version 2. | `OK` | Rejected gates are counted per reason and printed. The v2 constraints are owner inputs; defaults stay inert (`InpDecEnabled=false`, both policies `NO_SIGNAL`). |
| 12 | **RiskManager** (`Risk/RiskManager.mqh`) | Volatility/manual sizing, floor rounding to `SYMBOL_VOLUME_STEP`, risk-money and margin caps, duplicate window, cooldown, explicit reject reasons, fingerprint. **v1.20.4:** the account snapshot is refreshed live per bar (`InpRiskLiveSnapshot`, risk logic v2) so the positions gate sees real positions. | `OK` | Keep. Verified: **no instrument-specific constants** in `Risk/` (no `31.1035`, no lot conversion table) — see F6. Tester keeps the frozen snapshot (replay determinism). |
| 13 | **RiskAdapter** (`Risk/RiskAdapter.mqh`) | `LoadSpec()` reads point/digits/tick size/value/volume min/max/step/stops level/freeze level/spread; `LoadAccountWithRisk()` reads balance/equity/margin/free margin/leverage. Refuses when a field is unusable. | `OK` | Keep. Refusal is fail-closed at `OnInit` (`INIT_PARAMETERS_INCORRECT`). |
| 14 | **TradeExecutor** (`Execution/TradeExecutor.mqh`) | Gate sequence, intent copy, journal ring (64), `OnTradeResult`, `OnDealFill` with per-order deal dedup, clamped accumulation, excess separation, counters. | `OK` (Exec v4) | Extended on this branch: state authority moved to the registry, journal demoted to a mirror. See §3. |
| 15 | **Gateway** (`Execution/Gateway.mqh`) | `CGBE_Gateway` base whose every virtual fails closed; `CDryRunGateway` (in-memory, sequential tickets, fills at intent price, 64 recycled slots); `CLiveGateway` refusing stub. | `OK` | Extended: `virtual ulong Magic()` added so the registry can record the magic. |
| 16 | **RealGateway** (`Execution/RealGateway.mqh`) | The only `OrderSend` in the repository. Preflight gates (trade allowed, demo mode, symbol trade mode, stops, volume, margin), ticket read from `res.order` **only**, `UNKNOWN` when absent, `OpenCount()` from positions filtered by magic+symbol. `Cancel()` deliberately unimplemented. | `LOCKED` | Keep locked. Consequence documented: on a real order a timeout can never be confirmed as cancelled, so it becomes `UNKNOWN` and is never retried (F7). |
| 17 | **ExecLedger** (`Execution/ExecLedger.mqh`) | 128-slot ring of identities + a monotonic floor (bar, identity); `Allow()` / `Remember()` / `SeedRestart()`. | `OK` | Keep. It is an **idempotency guard, not an order store** — that was the D5 gap (F1). |
| 18 | **ExecState** (`Execution/ExecState.mqh`) | `ExecStateBlob{magic, version, last_bar, last_identity, fp_exec}` saved/loaded from file. | `OK` (but incomplete) | **R6 gap confirmed**: no order ticket, no deal ticket, no per-order volume is persisted ⇒ a restart cannot know which intents are still live. R6 stays design-only (F8). |
| 19 | **ActiveOrderRegistry** (`Execution/ActiveOrderRegistry.mqh`) | *Did not exist at `319f05a`.* The only per-order store was the 64-slot journal, which is a ring that overwrites. | `NEW (branch)` | Implemented in this branch; must be compiled and exercised by the owner (`Tests/TestRegistry.mq5`). |
| 20 | **D5 / R6** | D5 = "authoritative active-order registry, reservation before submission". R6 = "persist and resume execution state across restart". | D5 `NEW (branch)`, R6 `DESIGN-ONLY` | D5 is implemented here. R6 is **not implemented** by mandate; the EA reports `RECOVERY_NOT_SUPPORTED` at startup and in `[RECON]`. |

---

## 3. Findings and disposition

Each finding states the evidence, then what this branch does about it. Nothing marked
"owner decision" was changed.

**F1 — No authoritative store for live orders (the D5 gap).** At `319f05a` the only per-order
memory was `CTradeExecutor::m_j` (64 slots, ring, `GBE_EXEC_JOURNAL_CAP`), which overwrites the
oldest entry once full, plus the gateway's own `OpenCount()`. Consequences traced in the code:
`ApplyState()` addressed a journal slot by index (which can have rotated), expiry (`ExpireOld`)
scanned the ring, and `OnDealFill` looked the order up in the ring. A live order older than 64
transactions became unmatchable while still held at the broker.
→ **Fixed on this branch**: `CActiveOrderRegistry` (128 slots, no overwrite, reserve-before-send,
no age-based release). The journal is now written only as a diagnostic mirror and is skipped
when it has rotated. See §4.

**F2 — `CMarketData::Update()` multi-bar gap path is untested.** `Update()` uses the
datetime-range overload `CopyRates(symbol, tf, m_last_closed + 1, last_closed, rates)` and
stores `m_last_closed = rates[got-1].time`. Inspection shows the intent is "every bar strictly
newer than the last stored one, oldest-first", which is correct if the terminal selects bars by
open time. Nothing in the unit suites exercises this (they push bars directly; only `TestLevels`
touches `CDataManager`, and it needs a terminal). A gap of several bars (weekend, reconnect,
disabled EA) is therefore a **tester-only verification item**, and this branch adds the named
log vocabulary (`INVALID_MARKET_DATA`, `INSUFFICIENT_HISTORY`) so a gap or a bad bar is visible
instead of silent.
→ *Not changed*: the data path was not modified. Owner action: run
`TestLevels` + a tester run with a mid-run chart gap and compare bar counts.

**F3 — Market state does not influence anything.** `g_sm.Process()`/`OnBarClose()` are fed on
every event, and `g_sm.State()` appears only inside log lines. The mandate asks for market state
to be part of the pipeline "without forced classification"; wiring it into decision or risk
would change strategy behaviour, which this mission forbids.
→ *Not changed*. Reported, with the new `[MARKET_STATE]` line making the classification,
dwell and rule count observable. **Owner decision required** if it should ever gate decisions.

**F4 — Uncalibrated placeholders.** `InpCtrlThreshold = 0.20`, `InpCtrlHysteresis = 0.05`, the
17 default `MarketStateMachine` rules (`LoadDefaultRules()`; the log line prints `rules=17`), and the `ControlAnalyzer` weights are numeric defaults
with no calibration evidence in the repository. The rule "never invent trading thresholds"
forbids inventing replacements, and the tester mandate forbids tuning for appearance.
→ *Not changed*. Labelled in the startup lines (`placeholder, not calibrated`) and repeated in
`docs/HANDOFF_v1.20.md` and `docs/DEMO_TEST_GUIDE.md`.

**F5 — Deals vs results: two different facts.** `OnTradeResult` (retcode) and `OnDealFill`
(deal) can arrive in either order, and both may describe the same transition. Exec v4 already
guaranteed single-transition counting; this branch kept it by making every state change go
through one function (`ApplyState`) that also moves the reason count.
→ Verified by the model (§6) and by `Tests/TestRegistry.mq5`.

**F6 — Risk sizing is broker-derived.** `Risk/RiskManager.mqh` contains no instrument
constants: volume is `risk_money / (distance / tick_size * tick_value)` floored to
`SYMBOL_VOLUME_STEP` and clamped to min/max, with margin checked against
`AccountInfoDouble`. Grep for `31.1035`, `100 oz`, `0.01 lot` conversions in `Risk/`: none.
→ *No change*. Documented as the DEMO risk posture.

**F7 — A real-order timeout can never be confirmed as cancelled.** `CRealGateway::Cancel()` is
intentionally unimplemented (returns `GATEWAY_NOT_IMPLEMENTED`), so `ExpireOld()` turns an
expired real order into `UNKNOWN`, which is never retried and never released by age.
→ *No change* (this is the correct fail-closed behaviour). Consequence documented in
`docs/REPLAY_AND_RECOVERY.md` and §5.

**F8 — R6 (restart recovery) is not implementable from the persisted state.** `ExecStateBlob`
carries `last_bar`, `last_identity`, `fp_exec` and nothing about orders or deals. A restart
therefore cannot distinguish "this intent was never sent" from "this intent is live at the
broker". The mandate says R6 must stay design-only and must be reported honestly.
→ Startup prints `recovery after restart: RECOVERY_NOT_SUPPORTED (R6 is design only)`; the new
`[RECON]` line repeats it with the ledger floor bar. **No persistence was added.**

**F9 — Restart safety that does exist.** `CExecLedger` + `CExecStateStore` give an
**at-most-once** guard per (bar, identity): the floor bar is restored, `Allow()` refuses an
identity at or below it, and `OnBar` consults the ledger *before* the capacity gates. This is
idempotency, not recovery — it prevents a duplicate submission, it does not resume one.

**F10 — Live path is disabled by three independent conditions.** Real sending requires
`InpExecMode == AUTO` **and** `InpExecReleaseLock` **and** `InpExecAllowRealSend`, plus demo
account mode, plus trade-allowed on terminal and account. `InpExecDemoOnly` defaults on and is
checked in preflight. No input exists that authorizes a REAL account; the new `[SAFETY]` line
states this at startup.

**F11 — Journal vs registry sizing.** `GBE_EXEC_REGISTRY_CAP = 128` deliberately exceeds
`GBE_EXEC_JOURNAL_CAP = 64`: the registry can hold more unresolved orders than the journal can
display, which is the point (the journal may forget, the registry may not). Asserted in
`TestRegistryCore`.

**F12 — Instrument scope.** The EA refuses non-XAUUSD symbols at init (symbol guard) and the
risk layer derives everything from the symbol specification, so nothing hardcodes gold. No
change; the guard was inspected, not relaxed.

---

## 4. What this branch implements

Only D5 and the observability/test work. **No strategy, threshold, gate or sizing rule was
changed.**

### 4.1 `Execution/ActiveOrderRegistry.mqh` (new)

* `struct ActiveOrder`: `used, seq, txn_id, jslot, identity, ticket, symbol_hash, magic,
  direction, gw_kind, volume, filled_volume, overfill_volume, fill_price, state, reason,
  retcode, bar_index, created, updated, deals[16], deal_n, deal_overflow, volume_from_deals`.
  Order ticket and deal tickets are separate fields; the order ticket is never overwritten by a
  deal ticket.
* `class CActiveOrderRegistry`: 128 static slots, `Reserve / Get / Put / SetOutcome /
  FindByTicket / FindByIdentity / TicketHeld / SeenDeal / Releasable / Release /
  ReleaseTerminal / OpenCount / HasRoom` plus counters `Reserved, Released, Full, Duplicate,
  Peak, Active`.
* **Reservation before submission.** `Reserve()` is the single capacity gate: it refuses
  (and counts) when no slot is free and when the identity is already held. Nothing is ever
  overwritten to make room.
* **Release contract.** `ReleaseTerminal()` runs once per bar, before expiry, and frees only:
  `REJECTED`, `EXPIRED`, and `FILLED` whose volume is reconciled (all deals seen, filled >=
  requested, no `deal_overflow`). `PARTIAL`, `UNKNOWN`, `deal_overflow`-flagged and
  under-filled entries are **never** released and **never** age out.

### 4.2 `Execution/TradeExecutor.mqh` (rewritten state path, same public surface)

* `m_reg` is the authority; the journal (`m_j`) is a **mirror** written through
  `JournalSlotOf()` + `Mirror()`, both of which verify `m_j[slot].id == e.txn_id` and skip the
  copy when the ring has rotated.
* `OnBar()` order (final): kill switch → enabled → approved → configuration → gateway kind →
  intent sanity → ledger identity replay → `MAX_OPEN` = max(registry open, gateway open) →
  duplicate intent (journal window) → `FindByIdentity` → **`Reserve()`** → `Send()` → outcome
  mapping → `SetOutcome()` + `Mirror()` → `EndBar()`.
* Failure semantics: a non-`DONE` retcode, a missing ticket, or a ticket another live
  reservation already owns ⇒ `UNKNOWN` (`UNKNOWN_OUTCOME`), counted once, identity remembered,
  never retried. A clean gateway refusal ⇒ `REJECTED` (`GATEWAY_REFUSED`). A full registry
  refuses **before** the gateway is called and leaves `Intents()` unchanged.
* `OnTradeResult()` is pure mapping routed by `FindByTicket()`; a ticket nobody reserved is a
  no-op that returns `false`.
* `OnDealFill()` reads its deal store from the registry (`SeenDeal`, 16 tickets,
  `deal_overflow`), accumulates and clamps there, then mirrors.
* `ApplyState()` is the only place a reservation changes state: it leaves the old bucket, moves
  the reason count, enters the new bucket once, and refuses to demote `FILLED`.
* New accessors: `RegistryCapacity/Count/Open/Reserved/Released/FullRefusals/Duplicates/Peak/
  SlotOfTicket/SlotOfIdentity/At/Entry/Releasable/ReleaseTerminal`, `JournalCount`,
  `LedgerFloorBar`.
* `GBE_EXEC_LOGIC_VERSION` is now **5** (the executor's own number; the EA-wide fingerprint
  basis is untouched).

### 4.3 Gateway

`CGBE_Gateway` gained `virtual ulong Magic() const { return 0; }`; `CRealGateway` overrides it
with its own magic. The registry records the magic per reservation; nothing decides on it.

### 4.4 Observability (additive lines only — no existing line was edited)

New groups added: `[INIT]`, `[DATA]`, `[MARKET_STATE]`, `[LEVEL]`, `[DEAL]`, `[RECON]`,
`[PERFORMANCE]`, plus `[SAFETY]` (account mode, three trade-allowed flags, demo-only, REAL
blocked, release lock, allow-real-send, `RECOVERY_NOT_SUPPORTED`), a `[SAFETY]` refusal
vocabulary line, `[REGISTRY]` at startup and in the summary, and the named data refusals
`INVALID_MARKET_DATA` / `INSUFFICIENT_HISTORY`.

### 4.5 Tests

`Tests/TestRegistry.mq5` (new, 14 groups): registry core and lookups, release rules (including
"UNKNOWN is never released"), overflow/no-overwrite, **reservation observed from inside
`Send()`**, duplicate intent, shared ticket, journal-rotation independence (70 bars, journal
overwritten, deal still applied), `UNKNOWN` held for 20 bars, `MAX_OPEN` counted from the
registry, terminal release on the next bar, deal accounting (partial / duplicate / overfill /
late fill / overflow), foreign-ticket isolation, full registry refusing before the gateway
while existing deals keep processing, and a measured reserve/lookup micro-benchmark.

`Tests/TestPerf.mq5` gained registry health assertions after its 50 000-bar loop (no leak, no
`REGISTRY_FULL`, `Released() >= bars-2`).

---

## 5. Safety guarantees (inspection-level, not tested here)

1. No path reaches `OrderSend` without `InpExecMode==AUTO && InpExecReleaseLock &&
   InpExecAllowRealSend` and demo account mode (F10).
2. An order the engine cannot track is never sent: the reservation precedes `Send()`.
3. Duplicates are inert: the ledger, the intent window and the registry identity each refuse
   before submission.
4. No blind retry: every ambiguous outcome is `UNKNOWN` and holds its capacity forever.
5. No age-based eviction exists anywhere in the execution layer.
6. Mock fills and broker fills are counted separately (`FilledMock()` / `FilledDemo()`), and the
   startup line says which gateway is in use.

---

## 6. Verification performed here, and its limits

| Check | Result |
|---|---|
| Brace/paren/bracket balance of every touched file (string- and comment-stripped) | balanced |
| Every `m_reg.*` call site matched against the registry's declared signatures | 27/27 match |
| Every `ActiveOrder` field used by `Mirror`/`ApplyState`/`OnDealFill` declared | yes |
| Reason enum vs `GBE_EXEC_MAX_REASONS` (21) vs `ExecReasonName` cases | 21/21 |
| `PrintFormat` argument counts in the new lines | checked by hand |
| Python model of registry + executor, replaying the MQL5 test expectations (177 assertions) | 0 mismatches |
| MQL5 compile of the EA or of any test | **not performed — no MetaEditor available** |
| `TestRegistry` / 15 existing suites executed | **not performed — no terminal available** |
| Strategy Tester run | **not performed — no terminal available** |

The model is a validation aid only: it proves the *arithmetic* the tests expect matches the
*logic as written*, not that MQL5 compiles it.

---

## 7. Owner actions (in order)

1. Compile `GoldBattleEngine.mq5` and each `Tests/*.mq5` in MetaEditor; fix any compile error.
2. Run `TestRegistry`, `TestExec`, `TestRecon`, `TestPerf`, `TestIntegration` first (they touch
   the rewritten path), then the remaining suites.
3. Run the Strategy Tester per `docs/DEMO_TEST_GUIDE.md` (inputs + model line recorded), then a
   DEMO forward run with `[SAFETY]`/`[REGISTRY]`/`[DEAL]` lines captured.
4. Decide F3 (market state wiring) and F4 (calibration). Neither is changed here.
