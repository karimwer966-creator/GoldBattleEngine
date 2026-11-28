# GoldBattleEngine — Stage A review of v1.17

- **Scope:** read-only review of the whole repository at commit `686b5b6` (branch base `main`), EA version **1.17**.
- **Deliverable:** findings only. **No fix is applied in this document, and no `.mq5`/`.mqh` file is touched by this stage.**
- **Reviewer status:** I cannot run MetaEditor or the Strategy Tester. **Nothing in this document has been compiled or run by me.** Every statement below is read from source, with file and line. Statements that are inference from source are marked `INFERENCE`. All test counts, run results and baselines are the owner's, and are treated as *owner-reported, unverified by me*.
- **Files read (all of them):** `GoldBattleEngine.mq5`, `Core/{Types, Performance, DataManager, ConfigFingerprint}.mqh`, `DataStructures/{RingBuffer, PriceDeque, EventStore, ZoneIndex, SlidingWindow}.mqh`, `Analysis/VolatilityAnalyzer.mqh`, `Intelligence/{MarketStateMachine, BattleCommon, BattleDetectors, LevelBook, LevelSync, BattleTracker, ControlAnalyzer}.mqh`, `Tests/{TestFramework.mqh, TestStructures, TestPerformance, TestPhase2, TestFingerprint, TestLevels, TestPhase3, TestRejection, TestControl}(.mq5)`.
- **Revision 2** (same stage, same branch, same PR): adds §2.1 (all 16 hard rules as numbered in the restated brief), §2.2 (log-line inventory + F7 dependency map), §3.5 (correctness detail audit: off-by-one, double comparisons, struct layout) and §5.1 (the five open items assessed, including the 32-id limit and the v1 archival).
- **Revision 3** (Stage A closed, pending the tag): owner answers A-1…A-5 recorded in §9; L-15 changed to "keep the exact comparison, print both values on MISMATCH" (owner decision, no tolerance); H-01 reworded to "no direct unit test, exercised indirectly by TestLevels"; H-03, H-04, §5, O-3 and §10 reworded so that **Stage B does not measure or explain the level findings — it only counts the four end classes**. Stage A is accepted as docs-only; **Stage B is not started.**

---

## 0. الخلاصة بالعربية

- v1.17 مطابق للمواصفات المعلنة: نسخة `1.17`، `GBE_DETECTOR_LOGIC_VERSION 3`، القيمتان 7 و8 موجودتان، ودورة حياة المعركة وسطر `[BATTLE] lifecycle` و`IsControlEvent` كما وُصفت. **لا يوجد BLOCKER.**
- أخطر ما وجدته ليس خطأً في الذاكرة أو الحدود، بل **هشاشة هوية المستوى**: هوية المعركة هي سعر الحد الأقصى/الأدنى للنافذة، وهذا السعر يُعاد حسابه كل شمعة. أي حركة بمقدار نقطة واحدة تُنتج مفتاحاً جديداً، فتموت المعركة بـ `EXPIRED` وتُولد أخرى. لذلك عدّادات `created/expired = 3339` هي في جزء كبير منها دورة حياة المستوى لا سلوك السوق.
- هناك ثغرة ثانية في نفس الموضوع: **مستوى يمكن أن يختفي بلا أي حدث**، لأن `BREAK` لا يُصدَر إلا لمعركة قائمة، والمعركة لا تُنشأ إلا بـ `Attack` أو `Defense`. هذا مرشّح أول لفجوة الكسور ناقص الارتدادات، **والفجوة تبقى غير مفسّرة**: المرحلة B تُصنّف النهايات الأربعة كعدّادات محايدة فقط، ولا تقيس هذه الفجوة ولا تفسّرها.
- تعارض حي/تستر حقيقي: **بوابة M5** في `CDataManager` تُغلق قبل أن يكون شمعة الإطار الأعلى متاحة، فتتأخر مستويات ذلك الإطار شمعة M5 واحدة في الحيّ — وهذا لا يحدث في التستر. أضفت أيضاً أن الـ warm-up يُشغَّل بمجرد جهوزية M5، فقد تبدأ إطارات أعلى «باردة» على حساب حي.
- كل الأدوات التي تلمس التداول غير موجودة فعلياً (لا `OrderSend`، لا `CTrade`، لا `AccountInfo`)، و`AUTO` يسقط إلى `SIGNALS_ONLY` في `OnInit`. لا سطح تداول في v1.17.
- **مطلوب منك قبل أي كود في المرحلة B:** إنشاء وسم الرجوع `v1.17-verified` على `main` (لا يوجد أي وسم في المستودع الآن)، ثم الإجابة على الأسئلة A-1..A-5 في القسم 9.

---

## 1. Gate precondition check — is the repo really v1.17?

| # | Claim from the brief | Evidence (file:line) | Verdict |
|---|---|---|---|
| 1 | EA version string "1.17" | `GoldBattleEngine.mq5:2` `#property version "1.17"`; banner at `:434` | **MATCH** |
| 2 | `GBE_DETECTOR_LOGIC_VERSION == 3` | `Core/ConfigFingerprint.mqh:10` = 3, fed to the fingerprint at `:83` | **MATCH** |
| 3 | Event enum values 7 and 8 present | `Core/Types.mqh:25` `GBE_EVT_BATTLE_EXPIRED` (7), `:26` `GBE_EVT_BATTLE_EVICTED` (8), append-only, no reordering | **MATCH** |
| 4 | Tracker exposes `Created()`/`Expired()`/`Evicted()`/`Overflow()` | `Intelligence/BattleTracker.mqh:138-141` | **MATCH** |
| 5 | `IsControlEvent()` exists and excludes end events | `GoldBattleEngine.mq5:120-124` — only ATTACK/DEFENSE/BREAK/REJECTION; `NEW_BAR` and 7/8 return false | **MATCH** |
| 6 | `[BATTLE] lifecycle` line present | `GoldBattleEngine.mq5:525-527` | **MATCH** |
| 7 | END events: side `GBE_SIDE_NONE`, strength 0, tf/price copied, source `GBE_SRC_BATTLE`, no kind, no battle id | EXPIRED `BattleTracker.mqh:233-234`; EVICTED `:105-107`; `MarketEvent` (`Core/Types.mqh:59-70`) has no kind and no battle-id field at all | **MATCH** |
| 8 | Control Analyzer is closed | `Intelligence/ControlAnalyzer.mqh` and `Tests/TestControl.mq5` not modified by this stage | **MATCH** |
| 9 | Rollback tag on `main` | `git tag -l` → still empty | **MISSING — A-1: owner will tag after diffing the local folder against `main`** |

**Gate result: PASS.** The tree is v1.17 as described, so Stage A proceeds. The only precondition not satisfied is the rollback tag, which only you can create (I must not push to `main`).

---

## 2. Compliance with the engineering rules (area 1)

| Rule | Result | Evidence |
|---|---|---|
| No dynamic allocation in the per-tick/per-bar critical path | **PASS** | Every `ArrayResize`/`new` in production code is in `Init()`: `RingBuffer.mqh:28`, `PriceDeque.mqh:32-33`, `ZoneIndex.mqh:43`, `MarketStateMachine.mqh:40`, `BattleTracker.mqh:126`, `DataManager.mqh:102`. The only exception is `ControlAnalyzer.mqh:315,332` inside the `static Recompute()` oracle, which no production path calls (L-13). |
| Only `CMarketData` calls `CopyRates` | **PASS** | Exactly two call sites, both in `Core/DataManager.mqh:21` and `:54`. Nothing else in the repository calls `CopyRates`; `iTime` appears only in the same two classes (`DataManager.mqh:50, 112`, see L-11). |
| Never mix market analysis with trade execution | **PASS (trivially)** | There is no execution code at all (section 7). |
| Every event has timestamp, unique id, source | **PASS with a caveat** | `Record()` (`mq5:149-165`) persists only events that already carry `id`, `time`, `source`; every emitter sets all three (`BattleTracker::EmitRaw:67-84`, `NEW_BAR` at `mq5:466-470`). Ids are unique **within one log file**; without `InpLogEvents` they restart at 1 each session (L-02). |
| Every decision reproducible from recorded events | **PARTIAL** | Nothing produces decisions yet, so the rule is not yet at risk. Two known gaps that will matter later: warm-up events are not recorded (M-02) and Control is not rebuilt on restart (M-01). |
| Every algorithm has a unit test | **VIOLATED for one component** | `CMarketData`/`CDataManager` — the incremental loader and the M5 gate — has **no direct unit test**; it is exercised **indirectly by `TestLevels`**, which needs a chart plus live history and cannot assert the gate or the catch-up. See H-01. |
| No multithreading for its own sake | **PASS** | No thread, timer or async primitive anywhere. |
| Micro-benchmark before optimizing | **PASS (and now needs to cover more)** | `Tests/TestPerformance.mq5` benchmarks RingBuffer and the monotonic deque only. Runtime probes cover `OnTick`, `DataUpdate`, `NewBarPipeline`. See section 6. |
| XAUUSD-only guard | **PASS** | `mq5:304-308`, `StringFind(_Symbol,"XAU") != 0` → `INIT_FAILED`. Prefix must be at position 0, so `mXAUUSD` is rejected. |
| Timeframe hierarchy top-down, levels from all timeframes | **PASS** | `CLevelBook::Collect` (`LevelBook.mqh:59-72`) emits D1→H4→H1→M15→M5, resistance then support; `OnBar` consumes `lv[]` in that order (`BattleTracker.mqh:167`). |
| No invented trading thresholds; defaults are labelled placeholders | **PASS** | Every tunable is an `input` (`mq5:23-59`); detector defaults are labelled as technical placeholders (`mq5:31-32`), Control weights/threshold/hysteresis as uncalibrated placeholders (`mq5:45-46`, `:438`). No risk/execution numbers exist yet — correct, those belong to Stages D/E. |
| Warnings treated as errors | **CANNOT VERIFY** | Requires your compiler. Owner reports 0 errors / 0 warnings for v1.17. |
| Return structs by value, `CFingerprint` signatures, `Value()` returns `ulong` | **PASS** | `ControlResult Result() const` returns by value (`ControlAnalyzer.mqh:292`), `Battle At(...)` writes through a reference (`BattleTracker.mqh:150-155`), `CFingerprint::AddInt(const string, long)` / `AddDouble(const string, double)` (`ConfigFingerprint.mqh:48,52`), `Value()` returns `ulong` (`:63`). |
| Clean source (no Markdown/prose inside `.mq5`/`.mqh`) | **PASS** | All non-code text is in `//` comments. |
| EA delivered as full-file replacement, every changed line listed | **N/A this stage** | No EA change in Stage A. |

---

### 2.1 Hard-rule matrix — all 16 rules as numbered in the brief

| Rule | Verdict | Evidence | Finding |
|---|---|---|---|
| 1. No dynamic allocation in the per-tick/per-bar path | PASS | Every `new`/`ArrayResize` is in `Init()` (table above). `CControlAnalyzer::Recompute` allocates but is referenced only by `Tests/TestControl.mq5:382,400,410`, never by the EA. | L-13 |
| 2. Only `CMarketData` calls `CopyRates` | PASS | `DataManager.mqh:21` (`Load`) and `:54` (catch-up); two call sites in the whole repository. | — |
| 3. Never mix market analysis with trade execution | PASS | Zero trade/account API references (section 7). | — |
| 4. Timestamp + unique id + source per event; decisions reproducible from events + fingerprint | PASS with known gaps | `Record()` `mq5:149-165`; every emitter sets `id`/`time`/`source`. Reproducibility gaps are all in the plumbing, not in the events: ids are file-local (L-02), Control is session-local (M-01), warm-up is unrecorded (M-02). | L-02, M-01, M-02 |
| 5. Unit test per algorithm; no multithreading; benchmark before optimizing | **PARTIAL** | The data layer has **no direct unit test** (it is exercised indirectly by `TestLevels` only) — H-01. No thread/timer/async primitive exists. Benchmarks cover `CRingBuffer` and `CMonotonicDeque` only (`TestPerformance.mq5`), not the bar pipeline (section 6). | H-01 |
| 6. XAUUSD-only guard stays | PASS | `mq5:304-308`, prefix must sit at position 0. | — |
| 7. Top-down timeframe order; levels from all timeframes | PASS | `LevelBook.mqh:59-72` emits D1→M5, resistance then support; `BattleTracker.mqh:167` consumes `lv[]` in that order. | — |
| 8. No invented thresholds/weights/limits; every tunable an input; risk/exec defaults make trading impossible | PASS for what exists | All inputs are declarations (`mq5:23-59`); detector defaults labelled technical (`mq5:31`), Control values labelled uncalibrated and echoed as such (`mq5:45-46`, `:438`). No risk/execution layer exists yet, so that half of the rule has nothing to violate — it becomes checkable in Stages D/E. | — |
| 9. Enum values append-only; never change `Types.mqh` layout or `sizeof(MarketEvent)` | PASS | `Types.mqh:16-27`: values 0-8, contiguous, 7/8 appended last. Layout is enforced at runtime through `sizeof` (`EventStore.mqh:63,84`). The failure mode if it *is* changed is not auto-archive but `INIT_FAILED` — see L-16. | L-16 |
| 10. Each new layer gets its own logic version and its own `CFingerprint`, never entering `EFAAEAF1CE71C0B0` / `6F32040EB3005BAE` | PASS so far — and this is the pattern Stage B must copy | Control is the only precedent: `GBE_CONTROL_LOGIC_VERSION 2` (`ControlAnalyzer.mqh:54`), `ControlFingerprint()` (`mq5:129-146`) printed in `[CONTROL] enabled` (`mq5:438`), and deliberately excluded from the event fingerprint (comment `mq5:126-128`; the event fingerprint at `mq5:385-400` reads only detector inputs, `ConfigFingerprint.mqh:69-99`). | — |
| 11. Existing log lines byte-identical, plain text, no JSON | PASS | Full inventory in §2.2. | — |
| 12. Per bar: the bar's events first, then `OnBar()` exactly once; replay from `g_store_start`, bar by bar | PASS | `mq5:470-486` (record → feed → `OnBar`), `mq5:244-260` (replay keyed on `NEW_BAR`). | — |
| 13. Warnings are errors; MQL5 pitfalls; list every program that needs an F7 | Complies in code; the rebuild map is in §2.2 | Struct-by-value and `CFingerprint` signatures already correct (section 2). | — |
| 14. Clean source; EA delivered as a full-file replacement with every changed line listed | PASS for source; the full-file rule starts with Stage B | Section 2. | — |
| 15. Read before editing; real identifiers; state every assumption about unread code | Complied | Every claim carries a file:line. The only assumption I could not settle from source alone was A-2 (whether the tester's first `CopyRates` returns pre-range bars); the owner confirmed it: the warm-up consumed 10 000 bars of a 70 909-bar pre-range cache, so no in-range bar was consumed. Closed. | A-2 |
| 16. No extra work | Complied | This revision adds only what the restated coverage list names. | — |

### 2.2 Log-line inventory (rule 11) and the F7 dependency map (rule 13)

**The log lines you verify against.** Stage B may add lines; it must not edit these:

| Line | Location | Value it carries |
|---|---|---|
| `GoldBattleEngine v1.17 (phase 3) \| mode=… \| … \| config=…` | `mq5:434-436` | version, mode, flags, event fingerprint `EFAAEAF1CE71C0B0` |
| `[STORE] <file> \| config=… \| records=…` | `mq5:420` | file, fingerprint, record count |
| `[STORE] config changed (old=…) -> old file archived as … \| new file started` | `mq5:417-418` | the archival event (assessed in O-5) |
| `[CONTROL] enabled \| window=… \| ctrl config=… \| threshold=… hysteresis=…` | `mq5:438-439` | ctrl fingerprint `6F32040EB3005BAE` |
| `[WARMUP] bars=… \| ATR ready=… \| active battles=…` | `mq5:199-200` | warm-up depth and surviving battles (question A-3) |
| `[BATTLE] attacks=… \| defenses=… \| breaks=… \| rejections=… \| active=… \| evicted=… \| event overflow=…` | `mq5:509-511` | 3822 / 1757 / 2146 / 801 |
| `[BATTLE] lifecycle: created=… \| expired=… \| … \| after warm-up: … \| END events logged: … \| …` | `mq5:525-527` | 3339 / 3339 / 0 / 0, 3077 / 0, MATCH |
| `[CONTROL] score=… \| control=… \| in window=… \| ids carried=… (first..last …) \| fed=… \| flips=… \| skipped=… \| overflow=…` | `mq5:532-534` | 0.4067 / BUYERS / 26 / 8526 / 362 / 0 |
| `[CONTROL] per-tf (diagnostic only): …` | `mq5:536-538` | per-timeframe diagnostics (no baseline value) |
| `[CONTROL] replay from store: MATCH …` (or `MISMATCH …`, or `skipped …`) | `mq5:221,226,234,293,296` | the 75 884-record replay |
| `[STATE] ATR… \| market state=… \| bars=… \| events logged=… \| store failures=…` | `mq5:505-506` | `market state=0` always today (M-05) |
| `[PROBE] …` | `Performance.mqh:46` | wall-clock timing — **never** use it as a verification value; it changes every run |

**The F7 map.** MQL5 does not rebuild a program when an included `.mqh` changes, so this is the rebuild list per header (transitive includes included):

| Header changed | Programs that need an F7 |
|---|---|
| `Core/Types.mqh` | EA + all 8 test programs |
| `Core/Performance.mqh` | EA, TestPerformance, TestLevels |
| `Core/DataManager.mqh` | EA, TestLevels |
| `Core/ConfigFingerprint.mqh` | EA, TestFingerprint |
| `DataStructures/RingBuffer.mqh` | EA, TestStructures, TestPerformance, TestPhase2, TestLevels |
| `DataStructures/PriceDeque.mqh` | EA, TestStructures, TestPerformance, TestLevels, TestPhase3 |
| `DataStructures/EventStore.mqh` | EA, TestPhase2, TestFingerprint, TestLevels |
| `DataStructures/ZoneIndex.mqh` | TestPhase2 |
| `DataStructures/SlidingWindow.mqh` | TestPhase2 |
| `Analysis/VolatilityAnalyzer.mqh` | EA, TestPhase2, TestLevels |
| `Intelligence/MarketStateMachine.mqh` | EA, TestPhase2 |
| `Intelligence/BattleCommon.mqh` | EA, TestPhase3, TestRejection, TestLevels |
| `Intelligence/BattleDetectors.mqh` | EA, TestPhase3, TestRejection, TestLevels |
| `Intelligence/LevelBook.mqh` | EA, TestPhase3, TestLevels |
| `Intelligence/LevelSync.mqh` | EA, TestLevels |
| `Intelligence/BattleTracker.mqh` | EA, TestPhase3, TestRejection, TestLevels |
| `Intelligence/ControlAnalyzer.mqh` | EA, TestControl |
| `Tests/TestFramework.mqh` | TestStructures, TestPhase2, TestFingerprint, TestLevels, TestPhase3, TestRejection, TestControl |

Two facts this table makes explicit: `Tests/TestPerformance.mq5` includes neither `TestFramework.mqh` nor any `CHECK`, so it is a benchmark script rather than one of the assertion programs and contributes nothing to the 1172 total; and **Stage B needs an F7 only on the EA and on the new TestStory**, provided it touches no existing header — which the brief already forbids.

---

## 3. Findings

Severity key: **BLOCKER** = must be fixed before the next stage can be trusted; **HIGH** = can silently corrupt what we measure or violate a hard rule; **MEDIUM** = known weakness, measure or fix before it is relied on; **LOW** = hygiene.

### 3.1 BLOCKER

**None found.** To justify that statement, these were checked line by line and found sound:

- `out[]` capacity: worst case per bar is at most 3 events per level (`EmitRaw` is called at most twice for a level — Attack *or* Defense, then either Rejection *or* Break, which are mutually exclusive — plus at most one EVICTED per `Acquire`) × 10 levels + `InpMaxBattles` EXPIRED = `GBE_OUT_RESERVE + InpMaxBattles`. The init guard `mq5:339-344` keeps that ≤ `GBE_OUT_CAP` (256). Bound holds exactly.
- Every write into `out[]` goes through `EmitRaw`, which bounds-checks (`BattleTracker.mqh:72`).
- Array indexing: `CRingBuffer::Physical` (`RingBuffer.mqh:14-19`), `CMonotonicDeque::Idx/Push` (`PriceDeque.mqh:19-24, 41-64`), `CControlAnalyzer::OnBar` id ring (`:277-288`), `CZoneIndex::Add` shift (`:60-65`), `CEventStore::Read` (`:198-203`) — all bounds-checked or provably in range.
- Id monotonicity and time monotonicity: `Append` rejects `e.time < m_last_time` (`EventStore.mqh:190`); all per-bar events share the bar time; `g_ids` is restored from the last stored record (`mq5:420-426`).
- No order-sending path exists (section 7).

Residual risk: I cannot compile, so "no blocker" means *no blocker visible in source*. A clean F7 run on your side is still the only proof.

### 3.2 HIGH

**H-01 — The data layer has no direct unit test, and it is the component that can silently drop bars.**
`Core/DataManager.mqh:17-30` (`Load`), `:46-58` (`Update`, catch-up over missed bars), `:110-124` (`CDataManager::Update`, the M5 gate). No test file includes `DataManager.mqh` in order to test it: **there is no direct unit test, and the class is exercised indirectly by `TestLevels`**, which only drives it against live chart history — so it cannot assert the gate, the catch-up count or the `m_ready` transition. This violates the rule "every algorithm has a unit test" and it is exactly the code that decides *which bars exist*, i.e. it silently changes every number downstream.
*Proposed fix (not applied):* introduce a one-method seam — e.g. `class ICandleFeed { virtual int CopyClosed(const string sym, ENUM_TIMEFRAMES tf, datetime from, datetime to, MqlRates &out[]) }` — with a `CCopyRatesFeed` production implementation and a scripted test feed. Tests needed: first load; exactly one new bar; catch-up of N bars after a gap; `CopyRates` failure then success; ring overflow (>capacity bars missed); duplicate `iTime` tick; `AllReady()` false with M5 ready. No allocation is added to the tick path by this seam (it is a virtual call on a pre-existing object).

**H-02 — The M5 gate can starve a higher timeframe for one M5 bar in live, but never in the tester (live ≠ replay).**
`DataManager.mqh:112-122`: the gate `m_gate` is set as soon as `AllReady() && m_tf[0].LastClosedTime() == t`. `AllReady()` only checks the one-time `m_ready` flag (`:134-139`), not whether *this* frame's new bar has actually arrived. If the terminal has not yet exposed the H1 bar that closed at `t`, `m_new[H1] == 0`, the gate still closes, and `GBE_SyncLevels` (`LevelSync.mqh:24-33`) cannot push that bar until the next M5 close. The H1/M15/… level window is therefore one M5 bar late in live, and the buffered bar enters at the *next* bar with `T = next bar time`. In the tester, `CopyRates` is retrospective, so the bar is always there — the two environments produce different event streams for the same inputs.
*Proposed fix (not applied):* keep the gate, but record per-frame "expected close at `t` but not present" and (a) increment a counter printed as `[DATA] late frames=…` so you can measure how often it happens, and (b) allow one same-bar retry of `Update()`/`SyncLevels` before the bar is processed. Do **not** change the gate before the counter exists, otherwise we lose the ability to tell whether a baseline shift came from the fix or from the market.

**H-03 — Battle identity is the window extreme, recomputed every bar, compared with `1e-9`.**
`LevelBook.mqh:59-72` sets `price` = highest high / lowest low of the frame's window; `BattleTracker.mqh:59-64` (and `:172`) match a level to a battle only if `|price − level.price| < GBE_EPS`. Since the extreme moves whenever the market makes a new extreme (or rolls one out of the window), a live battle is abandoned and a *new* one is created on the next bar. The consequence is visible in your own baseline: `created = expired = 3339, evicted = 0, active = 0` — the lifecycle is end-dominated (INFERENCE: the counters alone cannot separate level churn from market behaviour, which is why Stage B measures end classes). Every `BREAK`/`REJECTION` count therefore mixes market behaviour with level churn, and Stage B's story set will inherit exactly this key (its `price` is frozen at the first event, so each price shift starts a new story).
*Proposed fix (not applied, and deliberately NOT before Stage B):* keep the key but add a "level shift" notion — e.g. a battle survives while the new extreme is within `k` × ATR of the old price, or carry a level id from `LevelBook` instead of a raw price. This changes the produced events, so it needs its own stage and a new `GBE_DETECTOR_LOGIC_VERSION`, and it would invalidate the 1.17 baseline. **Stage B will not measure, quantify or explain this** (owner decision, A-4): Stage B only counts the four end classes as neutral counters. H-03 therefore stays entirely open, with no measurement attached to it, until you open a stage for it.

**H-04 — A level can disappear without producing any event.**
`BattleTracker.mqh:192`: `if(bi < 0) continue;` sits *before* the whole broken/rejection/break block. A battle only exists if a previous `Attack` or `Defense` created it (`:177`, `:185`); `Acquire` is never called from the break path. So a level that price grinds through quietly (no `k`×ATR displacement, no long tail) leaves the window with **no event at all** — no break, no rejection, no end. Combined with H-03 this is the strongest candidate explanation for "levels vanish after a break" and for the 1345 gap.
*Proposed fix (not applied):* none now. **Stage B does not measure this either** (A-4): it counts the four end classes and never interprets them. A real measurement would be a level-lifecycle event (e.g. `LEVEL_LEFT_WINDOW`) and needs its own stage. **Do not add a silent `BREAK`.**

**H-05 — The one-shot warm-up only waits for M5; higher frames can start cold in live.**
`mq5:451-455`: warm-up runs as soon as `Frame(PERIOD_M5).IsReady()`. `GBE_SyncLevels` skips frames that are not ready (`LevelSync.mqh:28`), so a D1/H4/H1 history that finishes loading a few hundred ms later is not represented during warm-up; its window back-fills at the first later sync and its levels appear mid-run (new battles from that moment). In the tester all frames are ready on the first tick, so this start-of-run transient does not exist there.
*Proposed fix (not applied):* gate warm-up on `AllReady()` (with a printed warning listing which frames were not ready if you choose to proceed anyway), or allow a per-frame warm-up to run late and stamp it in the log (`[WARMUP] frame H4 ready at bar …`).

### 3.3 MEDIUM

**M-01 — Control is session-local: no restore, and the replay check only covers the current session.**
`mq5:427` sets `g_store_start = g_store.Count()` at init, and `ReplayControlCheck` loops from `g_store_start` (`:244`). `g_control` starts empty every session (`OnInit`, `:317-322, 356-382`). After a live restart (or a recompile mid-run) the window is empty for the next `InpCtrlWindowBars` bars and hysteresis restarts from `CONTESTED`, so the classification for those bars is *not* what a continuous run would have produced. `[CONTROL] replay from store: MATCH` is therefore a per-session statement, not a cross-session one.
*Proposed fix (not applied):* either warm the analyzer from the store at init (bounded to `window_bars`, feeding only `IsControlEvent` events in file order), or print `[CONTROL] resumed: no (window empty, session start)` so a short-window reading can never be mistaken for continuity.

**M-02 — Warm-up events are not persisted, and bars closed during downtime are consumed by warm-up: a permanent gap plus orphan END events after a restart.**
`WarmUp` (`mq5:181-201`) discards the tracker's output by design; on a restart, the bars that closed while the EA was down arrive via `CMarketData::Update` catch-up (`DataManager.mqh:46-58`) *before* the first live bar, and are then eaten by warm-up. Result: the event log has a hole exactly at the restart, and any battle born before the hole and ended after it yields an END event with no opening event in the log.
*Consequence for Stage B (important):* the predicted `opened = 3077, ended = 3077, orphan_end = 0` is only valid for **one continuous run on a fresh store**. The tester deletes the file at init (`mq5:406`), so the baseline run qualifies; a live restart does not.
*Proposed fix (not applied):* log `[SESSION] warmup bars=N from=… to=…` at the end of warm-up so a replay tool can offset, and treat `orphan_end > 0` as expected after a restart rather than as a bug.

**M-03 — `TestIncrementalVsRecompute` is its own oracle and asserts an equality that is not true in general.**
`Tests/TestControl.mq5:351-412`. Two problems: (a) the reference implementation lives inside the class under test (`CControlAnalyzer::Recompute`, `ControlAnalyzer.mqh:306-367`), so a shared misreading of the spec passes both sides; (b) `CHECK(r_inc.control == r_br.control)` (`:402`) compares a hysteresis-driven state machine with a one-step classification. The source itself documents that these agree only when history does not matter (`ControlAnalyzer.mqh:300-305`). With `threshold 0.10 / hysteresis 0.05`, a score that stays between 0.05 and 0.15 while the state is already `BUYERS` makes the incremental side `BUYERS` and the recompute side `CONTESTED` — the test then fails for a legitimate reason. It passes today only because this particular LCG stream never lands in that band, so the test is fragile and its name promises more than it checks.
*Proposed fix (not applied):* move the reference implementation into the test file (an independent double loop over the window), compare `score`/`event_count`/`window_start`/`first_id`/`last_id`/ids/per-tf there, and test classification separately with hand-computed state sequences (the `TestHysteresis` style already present).
The same "name promises more than it checks" weakness appears in `TestRejection::TestRandomWalk` (`Tests/TestRejection.mq5:319-349`): it can only assert that the events it *did* receive alternate (Break↔Rejection), so a level that vanishes with no event at all (H-04) passes silently, and `nb1 - nr1 <= 4` encodes the four-level fixture rather than a property of the algorithm. That is exactly why H-04 needs a measurement rather than a stronger assertion.

**M-04 — `strength` means three different things depending on the event type, and Control sums them.**
`BattleDetectors.mqh:26` Attack strength = whole candle range / ATR; `:60` Defense strength = tail / ATR; `BattleTracker.mqh:209,219` Break/Rejection strength = |close − level| / ATR. Control multiplies all four by type and timeframe weights and sums (`ControlAnalyzer.mqh:229-231`), so a `Defense` of 0.75 and an `Attack` of 1.0 are not the same physical quantity, and the score inherits that mixture. Nothing is wrong numerically, but any later calibration will be fitting a blend of incomparable units.
*Proposed fix (not applied):* document the per-type definition in `BattleCommon.mqh` next to `BattleLevel`, and if comparability is needed, normalize in a *new* Control logic version (never by changing the tracker, which would move the event fingerprint).

**M-05 — `MarketStateMachine` is inert; `[STATE] market state=0` is guaranteed, not measured.**
`mq5:489` feeds it only the `NEW_BAR` event, and no default rule matches `NEW_BAR` (`MarketStateMachine.mqh:59-81`), so `Process` always returns false. `OnBarClose` returns immediately in `BALANCE` (`:99-102`), so the dwell counter never runs either. Your note is correct: the machine is not fed battle events and its rules are placeholders. This is an assessment item only.
*Proposed fix (not applied):* none now. When Stage C needs a market state, either feed it `IsControlEvent` events (which changes its fingerprint and its meaning) or drop it from the decision inputs and say so explicitly in `docs/DESIGN_decision.md`.

**M-06 — Two Stage-B-critical behaviours are untested: END events must never reach Control, and `IsControlEvent` itself has no test.**
The baseline `skipped=0` is currently the only evidence that no END event reached the analyzer. `CControlAnalyzer::OnEvent` would count such an event as `Skipped` (unknown type → `TypeWeight` returns −1, `:145-154`), so `skipped=0` is a genuine proof for that run — but it is an indirect one, and a future EA change could feed END events and still show `skipped=0` if someone also added a weight for them.
*Proposed fix (not applied):* add to `TestControl.mq5`: `IsControlEvent` truth table (7 → false, 8 → false, NEW_BAR → false, four battle types → true) and a test that feeding a `BATTLE_EXPIRED` raises `Skipped()` and does not change `score`/`event_count`.

**M-07 — `Acquire` evicts by slot index on ties, not by age, and that is only documented in a test comment.**
`BattleTracker.mqh:97-102`: `worst` starts at −1, so with all `idle == 0` the first slot wins and the *lowest index* is evicted, which is not necessarily the oldest battle. It is deterministic (good) but it is a rule that belongs in the header, not only in `TestPhase3.mq5:388`.
*Proposed fix (not applied):* document the tie-break in the class comment, or break ties by the smallest battle id (also deterministic and easier to reason about). Behaviour change → would need a logic-version bump; low priority while `evicted = 0`.

**M-08 — The warm-up/live boundary has no explicit guard; it currently works only because `Load()` returns 0.**
`DataManager.mqh:48` (`if(!m_ready) { Load(); return 0; }`) is the only reason the tick that performs warm-up also reports `nb == 0`, so the freshly warmed-up bars are not processed a second time by the live loop (`mq5:457-461`). If anyone ever changes `Update()` to return the bars it just loaded, every bar of the warm-up window is processed twice on that tick — invisible in the log, visible in the counters. This is a latent bug, not a live one.
*Proposed fix (not applied):* make it explicit — a `bool warmed_this_tick` or an early `return` after `WarmUp()` in `OnTick`, so correctness does not depend on a return value two classes away. Pairs with H-01.

**M-09 — Control's evidence is truncated to the 32 most recent ids, and the baseline is one wider window away from hitting it.**
`GBE_CONTROL_MAX_IDS` is 32 (`ControlAnalyzer.mqh:49`); `Result().ids[]` is filled from the newest event backwards and then reversed (`:277-288`), so it carries the **32 most recent** contributors, while `first_id`/`last_id` (`:270-271`) span the whole window and `event_count` is exact. Your baseline has `in window = 26`, so nothing is truncated today. Stage C must attach "evidence ids" to every decision, so it has to decide *before* coding whether `(first_id, last_id, event_count)` is a sufficient evidence span or whether the limit must be raised — and raising it is a change to a **closed** file, so it can only happen with your explicit authorisation. `Recompute` truncates identically (`:357-358`), so the replay `MATCH` is unaffected either way.
*Proposed fix (not applied):* none in this stage; the decision belongs in `docs/DESIGN_decision.md` as a lettered question. Cross-referenced as O-4 in §5.1.

### 3.4 LOW

| ID | Finding | Evidence | Proposed fix |
|---|---|---|---|
| L-01 | Compiled `.ex5` files are committed (`GoldBattleEngine.ex5`, `Tests/*.ex5`) and there was no `.gitignore`. They can go stale against the sources and cannot be verified by diff. | `git ls-files` | **Owner decision (A-5), applied:** `.gitignore` added (`*.ex5`, `*.bin`) in a separate commit on this branch; no source file touched. Separately: whether to `git rm --cached` the nine `.ex5` files already in `main` is **still open** — that removes them from the repository, so it needs your explicit go-ahead. |
| L-02 | Event ids are unique per log file, not per project: with `InpLogEvents=false` the generator restarts at 1 every session. | `mq5:420-426`; `Types.mqh:71-78` | Either always restore, or document "ids are file-local". Story ids are separate, so Stage B is unaffected. |
| L-03 | `Tests/TestFramework.mqh`: the include guard starts at line 11, *after* `GBE_CheckNear` (1-6) and the `CHECK_NEAR` macro (10). Including it twice in one program would be a duplicate definition (and `g_tests_run` used before its declaration at :14 relies on the compiler's two-pass behaviour). | `TestFramework.mqh:1-14` | Move the guard to line 1. |
| L-04 | `Battle.last_time` is written in three places and never read. | `BattleTracker.mqh:14, 180, 188, 198` | Remove, or use it in the expiry rule (currently `idle` only). |
| L-05 | `MarketEvent.price` means "M5 close" for `NEW_BAR`, and "level price" for the four battle types **and** for `EXPIRED`/`EVICTED` (where the kind is no longer recoverable). One field, two meanings. | `mq5:469`; `BattleTracker.mqh:77, 90` | Document per type; Stage B/C evidence records must not filter on `price` blindly. |
| L-06 | Control's incremental `m_sum*/m_sum_abs*` never re-sums (unlike `CSlidingWindow`, which re-sums every N pushes). Drift is bounded and reproduced identically by the replay, so it cannot cause a MISMATCH, but `score` and an exact recomputation can differ in the last digits. | `ControlAnalyzer.mqh:180-197` vs `SlidingWindow.mqh:20-24` | Re-sum when a timeframe empties (already done per-tf) or every `window_bars`. Do not touch before the next Control stage. |
| L-07 | Dead or unconsumed production surface: `g_events` ring has **no reader** (`mq5:156` only pushes); `CZoneIndex`, `CSlidingWindow`, `CEventStore::LowerBound` and `CDataManager::NewBars` are never called from the EA. | grep | Keep (they are planned), but mark them "unused in v1.17" so nobody assumes they are load-bearing. |
| L-08 | `InpExecMode`/`g_mode` has no consumer: `DISABLED` and `SIGNALS_ONLY` behave identically and produce no signal line, so the `AUTO → SIGNALS_ONLY` fallback is a log message only. | `mq5:23, 310-315` | Fine for now (there is no signal). Stage C/F must consume the mode explicitly. |
| L-09 | `[STATE] … events logged=%I64d` prints `g_store.Count()`, which is `0` both when logging is off and when nothing was written — the line cannot distinguish the two. | `mq5:505-506` | Print `log=off` explicitly when `InpLogEvents == false`. |
| L-10 | `TestFingerprint.mq5` is the only test program that does not reset `g_tests_run`/`g_tests_failed` at `OnStart`. | `TestFingerprint.mq5:357-367` | Cosmetic; add the two assignments. |
| L-11 | `iTime(_Symbol, PERIOD_M5, 1)` is called twice per tick (once in `CDataManager::Update`, once in the M5 `CMarketData::Update`). Harmless, but it is a duplicate call in the hot path and the review asked about duplicates. | `DataManager.mqh:112` and `:50` | Pass `t` down, or cache it. Micro-benchmark first (section 6). |
| L-12 | `TestPhase3::TestTrackerTopDownOrder` packs three unrelated checks (top-down order, ATR guard, eviction + overflow) under one name, so a failure does not say which rule broke. | `TestPhase3.mq5:372-421` | Split into `TestTopDownOrder`, `TestCapacityEviction`, `TestOutOverflow`. No assertion change. |
| L-13 | `CControlAnalyzer::Recompute` is a test/diagnostic oracle that allocates (`ArrayResize`) and lives in the production class. No production path calls it, so the "no allocation" rule holds, but the boundary is worth making explicit. | `ControlAnalyzer.mqh:306-367` | Move it into the test file (also fixes the self-oracle half of M-03). |
| L-14 | `#property strict` exists only in `ConfigFingerprint.mqh` (a legacy MQL4 directive); other files omit it. No effect in MQL5, but inconsistent. | `ConfigFingerprint.mqh:1` | Optional cleanup. |
| L-15 | The replay comparison uses exact `!=` on `score` and `score_tf`, so `MATCH` means bit-identical floating-point results; on failure the MISMATCH line gives no magnitude to debug. | `mq5:267,280` | **Owner decision: keep the exact comparison, no tolerance.** Proposed only: on MISMATCH, print both values (live and replay) for `score`, and both values for each differing `score_tf` entry. The MATCH branch must stay byte-identical. |
| L-16 | A change to `MarketEvent`'s layout makes the EA refuse to start (`rec != sizeof` → `Fail()` → `INIT_FAILED`) instead of archiving the old file; the message shown is the generic "corrupt or foreign file" text. | `EventStore.mqh:63,84`; `mq5:407-411` | Either accept it (rule 9 forbids the change) or make the size mismatch a distinct, explicit error message. Documentation-level fix only. |
| L-17 | The v1 archive name embeds `TimeLocal()` (non-deterministic) and the archival is one-shot per fingerprint change; nothing in the log states which archived file corresponds to which old run other than the name itself. | `EventStore.mqh:113-150`; `mq5:415-419` | Keep as-is; document the archive pattern in `docs/ARCHITECTURE.md` in Stage F. |

### 3.5 Correctness detail audit (the four checks the brief names, other than bounds)

- **Off-by-one.** Verified by hand: the Control bar stamp (`OnEvent` stamps `m_bar + 1`, eviction boundary `cur − window_bars`; `OnBar` advances `m_bar` then evicts `< m_bar − window_bars`) matches `Recompute`'s half-open window `(now − window_bars, now]` exactly — no defect. Tracker expiry fires on the `expire_bars`-th untouched bar (`idle >= expire_bars`, `BattleTracker.mqh:229`), matching `TestTrackerExpiry`'s hand-computed 3-bar case. `LevelSync` breaks on the first bar not yet closed at `T` (`LevelSync.mqh:31-32`), correct because the scan runs oldest→newest. The `ZoneIndex::Add` shift, the carried-id reversal and both ring indices are all in range by construction.
- **Double comparisons.** The only exact comparisons on doubles in production logic are `mq5:267` (`a.score != b.score`) and `:280` (`score_tf[k]`), plus the intentional `1e-12` guards in `ControlAnalyzer.mqh:246,275` and the `GBE_EPS` level match. The replay comparison is deliberately strict, which makes `MATCH` a *bit-identical* claim: it holds today only because the replay feeds the same events in the same order into the same class. A single change of summation order (or a compiler-level difference) would print `MISMATCH` with no tolerance and no magnitude to debug. Recorded as **L-15**. Owner decision: **keep the exact comparison, do not introduce a tolerance**; the only proposed addition is to print both values on MISMATCH.
- **Uninitialised fields.** Audited every local and struct on the hot path: `MqlRates r` in `GBE_SyncLevels` (`LevelSync.mqh:11`) is only read through a short-circuited `f.Bar(mid, r) && …`; `MarketEvent last` (`mq5:424-425`) is only read after a successful `Read`; the tick-loop events are `Reset()` before use (`mq5:466-467`); `Battle b` is always written by `At()`; `ControlResult` is `Reset()` before any partial fill (`Recompute`, `ControlAnalyzer.mqh:330`); every `GBE_ControlPoint` field is assigned in `OnEvent` (`:225-230`). No defect found.
- **Struct layout / `sizeof`.** `MarketEvent`'s size is written into the file header and re-checked on open (`EventStore.mqh:63,84`). If the layout ever changes, `rec != sizeof` → `Fail()` → `OpenWithFingerprint` returns false → `INIT_FAILED` with the "corrupt or foreign file" message (`mq5:407-411`): the EA refuses to start instead of archiving and moving on. Rule 9 forbids the change anyway; **L-16** records the failure mode so it is not debugged as file corruption.
- Array bounds and id-generator consistency are covered in §3.1 and §4.

---

## 4. Determinism and reproducibility (area 3) — consolidated view

Live and replay differ today in exactly five places, all structural, none of them a bug in the replay code:

1. **Warm-up is not in the store** (M-02). Every session starts from an empty store and warm-up consumes the pre-range/downtime bars without recording.
2. **Late frames** (H-02, H-05): the environment decides when a higher-timeframe bar becomes available; the tester never races.
3. **Control is session-local** (M-01): a restart empties the window, the replay check only covers `g_store_start … Count()`.
4. **`Acquire` overflow** (`BattleTracker.mqh:72`): if `out[]` fills, the state changes without an event, so a story rebuilt from the log would diverge. The EA already accounts for it (`mq5:521-523` prints `log not compared (overflow>0)`), and the baseline has `overflow = 0`, so it is currently inert.
5. **Id generator**: live continues from `last.id + 1`, replay does not use ids for identity (`ControlAnalyzer` compares *carried* ids, which is a value comparison, not a generator comparison). Consistent.

Two positive determinism properties worth stating explicitly, because Stage B depends on them:

- Within a bar the log order is fixed: `NEW_BAR` first (`mq5:470`), then battle events in `Collect` order (top-down; resistance before support per frame), then `EXPIRED` events (`BattleTracker.mqh:223-236`), with `EVICTED` immediately before the new battle's first event (`:105-116` called from `:177`/`:185`). The replay's `pending`-based bar boundary (`mq5:244-260`) relies only on `NEW_BAR` and is therefore order-safe for the four battle types.
- Control receives a bar's events **before** `OnBar` for that bar (`mq5:474-486`), matching the contract in `ControlAnalyzer.mqh:212` and reproduced identically in the replay. The baseline `MATCH` is consistent with this.

### Consistency checks I can make on your reported baseline (arithmetic only, no run)

- `64281` bars + `8526` battle events (3822+1757+2146+801) + `3077` END events = **`75884`** = your "events logged". The three numbers are mutually consistent (and `64281 + 8526 = 72807`, your v1.12 count, as expected).
- `expired total 3339` − `END events logged 3077` = **`262`** = `g_w_expired` implied by the lifecycle line. Consistent with `created = expired + evicted + active`.
- `fed 8526` = 3822+1757+2146+801 exactly: every logged battle event reached Control, and `skipped = 0`. Consistent with `IsControlEvent` excluding 7/8.
- `created = 3339 = expired 3339 + evicted 0 + active 0`. Consistent.

**Stage B prediction cross-check — CONFIRMED by the owner (A-3).** The full run printed `[WARMUP] bars=10000 | ATR ready=yes | active battles=0`. Because no warm-up battle survived the warm-up, `g_w_created = g_w_expired = 262`, so `opened = 3339 − 262 = 3077` and `orphan_end = 0` now follow from confirmed data instead of from my inference. This is the only prediction in this document that no longer depends on an assumption.

**A-2 — answered yes; my flag was wrong and is withdrawn.** Owner, first answer: "yes (tester log: 70909 M5 bars from 2025.01.02; `[WARMUP] bars=10000`, ATR ready=yes)". Owner, correction: **`70909` is the M5 history cache *before* the test range** (2025.01.02 01:00 → 2025.12.31 23:55) and is unrelated to the 64 281 bars processed inside the range — **the two numbers must not be subtracted**. The warm-up consumed 10 000 of those pre-range bars.

I had flagged `70909 − 64281 = 6628 < 10000`, which only holds if `70909` were "everything from 2025.01.02 up to the range start". It is a pre-range cache of its own, so the subtraction was meaningless and the flag is withdrawn. The conclusion is unchanged and never depended on that number: the warm-up drew on pre-range bars only, most likely via the same 10 000-deep `CopyRates` request (`mq5:181-201`), so all 64 281 in-range bars were processed live and `75884 − 8526 − 3077 = 64281` holds exactly. **No total changes; A-2 is closed.**

---

## 5. The "Breaks minus Rejections" gap — assessment only (not fixed, not "explained")

I will not claim to explain it, and **nothing in Stage B is allowed to explain or quantify it** (owner decision, A-4): Stage B only counts the four end classes. What follows is a mechanism enumeration, kept so that a future stage knows where to look — not a plan.

For a battle on a level, `broken` is set by `BREAK` (`BattleTracker.mqh:214-220`) and cleared only by (a) an inside close → `REJECTION` (`:202-211`), or by the battle ceasing to exist — `EXPIRED` (`:229-235`) or `EVICTED` (`:100-107`). The level itself can stop being offered at all in two ways: the window extreme moves (H-03, `LevelBook.mqh:66-69`), or the frame's window slides and the old extreme is gone. So every `BREAK` without a later `REJECTION` must end as `EXPIRED` (or be evicted), or the battle is still broken at the end of the run.

Therefore `breaks − rejections` is **not** a count of anonymous disappearances; it is an *event-level* difference that must be absorbed by `expired_broken`-like end states. Your numbers are consistent with that: `breaks 2146`, `rejections 801`, difference `1345`; `evicted = 0`, `active = 0`, `expired = 3339` — plenty of end events to absorb them. Because a single battle can break more than once (`Tests/TestRejection.mq5:36-156`, `TestResistanceCycle`, shows exactly that), the difference is not a battle count either.

What Stage B adds is only a neutral classification: the four end classes (`expired_unbroken`, `expired_broken`, `evicted_unbroken`, `evicted_broken`). `expired_broken` will be **reported as a count only** — it is **not** a measurement of this gap and **not** an explanation of it: a break that was later rejected is already counted by `rejections`, and a break that merely ceased to be touched stays inside the unexplained remainder. The gap therefore remains **unexplained after Stage B**, and the Stage B PR must state exactly that instead of adopting either explanation.

**Prediction (UNVERIFIED):** `expired_broken > 0`; the split across the four classes is not predictable from the aggregates. It will be **reported, not interpreted**, and no value of it may be used to claim that the gap is explained.

### 5.1 The other open items — assessed only, nothing applied

| ID | Item | Assessment |
|---|---|---|
| O-1 | `MarketStateMachine` is not wired to battle events | Real but inert: `mq5:489` feeds it only `NEW_BAR`, no default rule matches it, so `[STATE] … market state=0` is structural, not a measurement. Its rules are placeholders. Deciding whether Stage C consumes a market state — and whether the machine is fed `IsControlEvent` events instead — belongs to the Stage C design, not here. (M-05) |
| O-2 | `ZoneIndex` is not used as a second level source | It is the only fully tested structure with no production consumer (`DataStructures/ZoneIndex.mqh`, tested in `TestPhase2.mq5`). Adding zones as levels changes the emitted event stream, hence `GBE_DETECTOR_LOGIC_VERSION` and the `EFAAEAF1CE71C0B0` baseline — it cannot be slipped in with another stage. Entry condition: a measured need (H-03/H-04 churn) **plus** a new detector logic version. (L-07) |
| O-3 | Breaks − Rejections = 1345 | Section 5: enumerable mechanisms, no proof — and **no plan to explain it in Stage B** (A-4). Stage B reports `expired_broken` as a count without interpreting it; the gap stays unexplained afterwards. |
| O-4 | Control carries only the last 32 ids (M-09) | Confirmed and more specific than "32 ids": `GBE_CONTROL_MAX_IDS 32` (`ControlAnalyzer.mqh:49`), filled newest-first then reversed (`:277-288`), so `ids[]` holds the **32 most recent** contributing events (oldest of those first), while `first_id`/`last_id` (`:270-271`) span the whole window. Your baseline has `in window = 26`, so nothing is truncated today. Consequence for Stage C: when `event_count > 32`, a decision cannot enumerate every contributing event; it must either treat `(first_id, last_id, event_count)` as the evidence span, or the constant must be raised — and that is a change to a **closed** file, so it needs your explicit authorisation before it can even be proposed. `Recompute` reproduces the same truncation (`:357-358`), so the replay `MATCH` is unaffected. Recorded as **M-09**. |
| O-5 | The live event file is v1 and gets archived on first run | Confirmed and by design: `OpenWithFingerprint` moves any file whose fingerprint differs — including every v1 file, which has none — aside (`EventStore.mqh:165-181`, name built at `:113-150`) and starts a new v2 file; the EA prints `[STORE] config changed (old=v1 (legacy, no fingerprint)) -> old file archived as …` (`mq5:415-419`). Consequences: older live data survives under a new name (good), the archived name is stamped with `TimeLocal()` and therefore non-deterministic, and any external tool that hardcodes `GBE_events_XAUUSD.bin` must be taught the archive pattern. No action proposed. Recorded as **L-17**. |

---

## 6. Performance (area 7) — hot paths and what a micro-benchmark would need

Current per-tick path: `OnTick` → `CDataManager::Update` (2 × `iTime`) → return on the gate. **No allocation, no file I/O on the gated path.**

Current per-M5-bar path (what actually costs, once per 5 minutes):

| Step | Cost model | Evidence |
|---|---|---|
| `GBE_SyncLevels` | per enabled frame: binary search over the frame's buffer (`O(log n)`) + push of bars newer than `last` (typically 0-1) | `LevelSync.mqh:24-33` |
| `CLevelBook::Collect` | O(5) | `LevelBook.mqh:59-72` |
| `CBattleTracker::OnBar` | `nlv` × (`Find`: O(cap)) + O(cap) aging + O(cap) `touched` reset ⇒ ~64×10 comparisons/bar at the default `InpMaxBattles=64` | `BattleTracker.mqh:160-238` |
| `CControlAnalyzer::OnEvent` | O(1) amortised (ring + running sums) | `ControlAnalyzer.mqh:212-238` |
| `CControlAnalyzer::OnBar` | O(`GBE_CONTROL_MAX_IDS`) = 32 | `:240-287` |
| `Record()` → `CEventStore::Append` | **one `FileSeek(SEEK_END)` + one `FileWriteStruct` per event** (~1.2 events/bar in the baseline) — file I/O on the analysis path, by far the largest per-event cost | `EventStore.mqh:187-196` |
| `PrintFormat` | only at deinit | `mq5:500-541` |

What a benchmark would need (do **not** optimize yet):

1. A synthetic 60 000-bar replay through the exact `OnTick` body (bar loop only) measuring µs/bar with `CPerfProbe`, split into Detect / Tracker / Control / Record — the existing probes stop at the bar boundary, so the internal split is invisible today.
2. `EventStore::Append` cost per event with the file closed vs open, `FileWriteStruct` vs buffered, to decide whether a write-back cache is worth it in live (it does not affect the tester).
3. `CBattleTracker::OnBar` at `cap = 64` and `cap = 226` with 10 levels, to know the cost of the capacity ceiling you allow.
4. A **best-case floor** for `Find`: linear scan over 64 slots dominates at 10 levels; only worth measuring, not replacing, per the "no data structure before a benchmark" rule.

No optimization is applied in this stage, and none should be applied before these numbers exist.

---

## 7. Trading surface / safety (area 8)

Confirmed by grep over every `.mq5`/`.mqh` in the repository:

- **Zero matches** for `OrderSend`, `OrderSendAsync`, `CTrade`, `MqlTradeRequest`, `PositionOpen`, `PositionClose`, `PositionSelect`, `OrderModify`, `OrderClose`, `AccountInfo*`, `TerminalInfoInteger`, `SYMBOL_TRADE_*`, `MagicNumber`.
- **No `OnTradeTransaction` handler** exists anywhere (so the architecture line "handled in TradeExecutor" is not yet implemented, as expected).
- `InpExecMode` defaults to `GBE_EXEC_DISABLED` (`mq5:23`) and `AUTO` is downgraded to `SIGNALS_ONLY` in `OnInit` (`mq5:310-315`).
- The XAUUSD guard runs first and returns `INIT_FAILED` before any subsystem is initialised (`mq5:304-308`).

Conclusion: **v1.17 has no path that can send, modify or close an order**, and no path that reads account state. The trading surface is empty, as the rules require. When Stage E lands, the gate must remain: `AUTO` + an explicit `InpAllowRealSend` (default false) + a Risk approval + demo-only default; nothing in the current code contradicts that plan.

---

## 8. Stage B preconditions — source verification of the five tracker claims

You asked me to verify these before any Stage B code. Read from `Intelligence/BattleTracker.mqh`, `Intelligence/BattleDetectors.mqh`, `Intelligence/LevelBook.mqh`:

| # | Claim | Verdict | Evidence / caveat |
|---|---|---|---|
| 1 | A battle is created **only** by `Attack` or `Defense` | **CONFIRMED** | `Acquire` is called only from `:177` and `:185`; the break/rejection block runs after `if(bi < 0) continue;` (`:192`). |
| 2 | Per level per bar at most `(Attack or Defense)` then `(Break or Rejection)` | **CONFIRMED, with the exact bound** | `if(!continuation && m_att...)` / `else if(m_def...)` (`:175-190`) ⇒ at most one of the two; then at most one of Rejection (`:202-211`, requires `!beyond`) or Break (`:214-220`, requires `beyond`). A level can therefore emit 2 events, plus at most one `EVICTED` from `Acquire`. Not 3 of its own. |
| 3 | `Attack + Rejection` impossible; `Defense + Break` impossible | **CONFIRMED** | Attack requires `close` beyond the level (`BattleDetectors.mqh:22-25`), Rejection requires `!beyond` (`BattleTracker.mqh:194-211`). Defense requires `close` back inside (`BattleDetectors.mqh:44-56`), Break requires `beyond` (`:172`). The `continuation` flag (`:173`) can only suppress an Attack for an already-broken battle, it cannot create either pair. |
| 4 | `EXPIRED` is emitted after all level events of the bar | **CONFIRMED** | Aging loop runs after the level loop (`:223-236`), and a battle touched by any level event has `touched = true` so it cannot expire in the same bar (`:227`). |
| 5 | `EVICTED` is emitted immediately before the new battle's first event | **CONFIRMED** | `Acquire` emits inside itself (`:103-108`) after `m_evicted++` and before `m_b[slot].Reset()`; the caller then increments and emits the `ATTACK`/`DEFENSE` (`:177-181` / `:185-189`). |

Two caveats that matter for Stage B design (not discrepancies, but they constrain the story rules):

- **C1.** A battle's first event is always `ATTACK` or `DEFENSE`, so "Attack/Defense on unknown key opens a story" and `Created()` agree **only if every event is logged**. That holds when `overflow = 0`, which is your baseline. `opened` must therefore be compared against `Created() − g_w_created`.
- **C2.** `EVICTED`/`EXPIRED` carry no kind (verified: the `MarketEvent` struct has no such field, `Core/Types.mqh:59-70`), so the `(tf, price)` match against active stories is the only option — exactly as your design says. The `ambiguous_end` rule is needed only if a resistance and a support story can be active at the same `(tf, price)`, which requires the frame's `high == low` (a zero-range window). Rare but not impossible, so keep the counter.

---

## 9. Questions — answered by the owner (Stage A closed, except A-1)

| # | Question | Owner answer | Status |
|---|---|---|---|
| A-1 | Create the rollback tag | "will tag after diffing local folder vs main" | **OPEN — blocks Stage B code** |
| A-2 | Does the tester's first `CopyRates` return pre-range bars? | "yes (tester log: 70909 M5 bars from 2025.01.02; `[WARMUP] bars=10000`, ATR ready=yes)" — then corrected: `70909` is the **pre-range** M5 cache, unrelated to the 64 281 in-range bars; warm-up took 10 000 of it. **Do not subtract.** | **ANSWERED — CLOSED**. My earlier flag (`6628 < 10000`) assumed `70909` ended at the range start and is withdrawn (§4). No total changes. |
| A-3 | What did `active battles=` print? | `0` | **ANSWERED** — `opened = 3077` and `orphan_end = 0` are now derived, not assumed (§4) |
| A-4 | Leave H-03 / H-04 untouched? | Yes, untouched — and **Stage B must not measure or explain them**, only count the four end classes; Breaks − Rejections stays unexplained | **ANSWERED — applied** to H-03, H-04, §5, O-3 and §10 |
| A-5 | Do the committed `.ex5` files stay? | No: do not commit `.ex5` or the event `.bin`; add both to `.gitignore` as a separate tiny commit, no code | **ANSWERED — applied** in a separate commit on this branch (`.gitignore`); untracking the nine existing `.ex5` files is still open and needs your go-ahead |

Two doc fixes you asked for are applied: **L-15** now reads "keep the exact comparison, print both values on MISMATCH only, no tolerance", and **H-01** now reads "no direct unit test; exercised indirectly by `TestLevels`".

**Stage B is not started and will not start until you write "Stage B approved" and the tag exists.**

---

## 10. Recommended order of fixes (nothing applied here)

1. **You:** create the `v1.17-verified` tag (A-1). Nothing else starts before it exists.
2. **H-01 + M-08** together: a testable feed seam for the data layer and an explicit warm-up guard, with no behaviour change (same events, same fingerprints). This is the only "must fix before Stage B" item, because Stage B's identity checks (`opened == Created() − g_w_created`) depend on the data layer not losing or duplicating a bar.
3. **H-02** but *measurement first*: add the `[DATA] late frames` counter, run, and only then decide about the retry.
4. **M-03 / L-13**: move the Control oracle into the test file and stop comparing hysteresis-driven `control` against a one-step classification. Test-only change; no fingerprint moves.
5. **M-06**: add the `IsControlEvent` truth table and the "END never reaches Control" test — Stage B's `skipped = 0` requirement deserves a test, not only a log line.
6. **Stage B** as specified (Story Engine), unchanged by this review, with the addition of A-2/A-3 cross-checks. M-09 (the 32-id evidence span) is an input to the Stage C design, not a fix: Control is closed.
7. **H-03 / H-04**: untouched, and **not measured by Stage B** (A-4). Stage B's four end classes are reported as neutral counts only. Any change to the level key needs its own stage, its own `GBE_DETECTOR_LOGIC_VERSION` bump and an explicit decision from you.
8. **M-01 / M-02** (session continuity, warm-up logging) when live operation becomes real, before Stage F.
9. **L-01 … L-17** as hygiene, in batches, never mixed with a logic change.

Closing statement, in line with your own rule: everything above is engineering. None of it says anything about profitability, and the Control score has no trading meaning until it is calibrated (weights 1.0, threshold 0.20, hysteresis 0.05 are placeholders).
