# Stage C — Decision layer, design v1

**Status: APPROVED by the owner ("Stage C approved") and implemented on the Stage C branch.**
The owner approved without answering the six questions of §12 individually; they were taken as answered by their
stated recommendations (C‑1 mechanism/policy split, C‑2 additive Story ids, C‑3 eight ids, C‑4 summary only,
C‑5 replays driven by Control and Story, C‑6 memory-only). Any of those can be reversed on request.
Implementation: `Intelligence/StoryEngine.mqh` (v1.1, additive ids), `Intelligence/DecisionEngine.mqh`,
`Tests/TestDecision.mq5`, `GoldBattleEngine.mq5` v1.19.
Branch: `arena/7c06cb86-goldbattleengine` (based on `main` @ `9a14de9`).

Answers already fixed by the owner that this design obeys: A-2/A-3 (bar arithmetic), A-4 (end classes are counts only), A-5 (`.ex5`/`.bin` out of git), L-15 (exact comparison, print both values on MISMATCH), and the 16 hard rules of the brief.

---

## 0. Where this layer sits

```
CMarketData ──► ATR / LevelBook ──► BattleTracker ──► events ──┬──► ControlAnalyzer ──► ControlResult
                    (CopyRates)        (state, ids)            │                          │
                                                              └──► StoryEngine ─────► StoryResult
                                                                                          │
                                                                    DecisionEngine ◄───────┘
                                                                          │
                                                                   DecisionResult  ──►  (Stage D) Risk  ──►  (Stage E) Executor
```

Decision reads **two finished read-only views** and nothing else. It does not read candles, levels, the tracker, the event store or the terminal. It never writes an event, never allocates, and never talks to the trade server.

## 1. Boundaries — what Stage C may and may not do

**May:**
- read `StoryResult` (and the story ring / active slots through the existing accessors) and `ControlResult`;
- decide, at most once per closed M5 bar, whether there is a **candidate setup**, and describe it;
- keep its own counters, its own `GBE_DECISION_LOGIC_VERSION`, its own `CFingerprint`, its own log lines;
- cite evidence by event id, so a decision can be audited against the log.

**May not (hard):**
- send, modify or even build an order (`OrderSend`, `CTrade`, stop/target/volume are **not** named anywhere in this layer);
- compute size, risk, R, stop, target, expectancy — those are Stage D;
- change `Types.mqh` layout, enum numbering or `sizeof(MarketEvent)`;
- change or add to `EFAAEAF1CE71C0B0` or `6F32040EB3005BAE`;
- change any existing log line (new `[DECISION]` lines only);
- **write to `EventStore`** and **consume ids from `g_ids`** — both would move the 75 884 baseline and shift every later event id (see §5);
- invent a trading rule, threshold, weight or directional bias. See §4 — this is the spine of the design, not a footnote.

## 2. The contract

### 2.1 Owner-supplied directional policy (the only place a direction comes from)

A direction is never derived from a number I chose. It is an **input** with an inert default:

```
enum ENUM_GBE_DEC_POLICY
{
   GBE_DEC_NO_SIGNAL = 0,   // default: this situation produces no candidate at all
   GBE_DEC_BUY       = 1,
   GBE_DEC_SELL      = -1
};
```

```
input ENUM_GBE_DEC_POLICY InpDecBrokenPolicy   = GBE_DEC_NO_SIGNAL;  // what a BROKEN story means (if anything)
input ENUM_GBE_DEC_POLICY InpDecUnbrokenPolicy = GBE_DEC_NO_SIGNAL;  // what an UNBROKEN, still-touched story means
```

With the defaults above the layer is **inert**: it never produces a candidate, so it cannot influence anything downstream. That is the rule-9-compliant way to host a strategy rule I am not allowed to invent. You (or a later stage with your numbers) set the two values; everything else is mechanism.

### 2.2 Result record (returned by value, fixed size)

```
struct DecisionResult
{
   bool              has_setup;      // false => everything below is zeroed
   ENUM_GBE_DECISION decision;       // GBE_WATCH / GBE_BUY / GBE_SELL (enum already exists in Types.mqh)
   ENUM_TIMEFRAMES   tf;             // timeframe of the chosen story's level
   int               kind;           // GBE_LEVEL_RESISTANCE / GBE_LEVEL_SUPPORT
   double            price;          // the story's frozen level price
   datetime          bar_time;       // the closed M5 bar this decision belongs to
   datetime          story_first_time;
   datetime          story_last_time;
   int               story_events;   // Attack+Defense+Break+Rejection seen for that story
   int               story_breaks;
   int               story_rejections;
   bool              story_broken;
   ENUM_GBE_CONTROL  control;        // Control's classification at that bar (copied, not used as a threshold)
   double            control_score;  // copied verbatim, for the log and for replay comparison
   int               reason;         // ENUM_GBE_DEC_REASON (below), diagnostic only
   int               evidence_count; // <= GBE_DEC_EVIDENCE
   ulong             evidence[GBE_DEC_EVIDENCE];  // event ids, oldest first
   void Reset();
};
```

`GBE_DEC_EVIDENCE 8` — a fixed, structural size (not a tunable): enough to carry Control's most recent ids and the story's boundary ids, and small enough to stay in one cache line group. If you want more, it is a one-line change, and it is a *capacity*, not a threshold.

### 2.3 Reason codes (diagnostic, append-only)

```
enum ENUM_GBE_DEC_REASON
{
   GBE_DEC_R_NONE = 0,          // no setup
   GBE_DEC_R_DISABLED,          // layer off
   GBE_DEC_R_NO_POLICY,         // both policies are NO_SIGNAL -> nothing to do
   GBE_DEC_R_NO_STORY,          // no active story this bar
   GBE_DEC_R_STORY_TOO_YOUNG,   // filter: fewer events than InpDecMinStoryEvents
   GBE_DEC_R_CONTROL_CONFLICT,  // filter: Control disagrees and InpDecRequireControl = AGREE
   GBE_DEC_R_COOLDOWN,          // filter: inside InpDecCooldownBars
   GBE_DEC_R_CAPACITY,          // filter: more candidates than InpDecMaxCandidates
   GBE_DEC_R_POLICY_BROKEN,     // chosen by InpDecBrokenPolicy
   GBE_DEC_R_POLICY_UNBROKEN    // chosen by InpDecUnbrokenPolicy
};
```

The reason is written only to our own log line; it is never an event and never reaches Control or Story.

### 2.4 Every other input, and why its default is inert

| Input | Default | Type | Effect on the baseline | Origin |
|---|---|---|---|---|
| `InpDecEnabled` | `false` | bool | layer not compiled into the run | none — my placeholder |
| `InpDecBrokenPolicy` | `NO_SIGNAL` | enum | no candidate | **owner must set** |
| `InpDecUnbrokenPolicy` | `NO_SIGNAL` | enum | no candidate | **owner must set** |
| `InpDecRequireControl` | `NONE` | enum `NONE / AGREE` | no filtering; `AGREE` would use Control as a *veto*, never as a threshold | none — placeholder |
| `InpDecMinStoryEvents` | `1` | int | any story with ≥1 event qualifies; `1` is the mathematical minimum, not a tuned value | structural minimum |
| `InpDecMaxCandidates` | `1` | int | at most one candidate per bar | none — placeholder |
| `InpDecCooldownBars` | `0` | int | `0` = no cooldown (no invented spacing) | none — placeholder |
| `InpDecLogEveryBar` | `false` | bool | extra diagnostic line per bar only when explicitly on | none — placeholder |

There is **no** input that encodes a probability, an edge, a win rate, an R multiple, a lot, a stop distance or a target. If a later stage needs one, it arrives as an input with a default that cannot trade.

## 3. The mechanism, step by step

`CDecisionEngine::OnBar(const datetime bar_time, CStoryEngine &story, const ControlResult &ctrl, const long bar_index)` — called **once per closed M5 bar, after that bar's events have been fed to Story and after `g_control.OnBar()`** (rule 14's feed order, unchanged).

1. `bar_index` increments. If disabled or both policies are `NO_SIGNAL` → `Reset()` the result, reason `DISABLED` / `NO_POLICY`, mix the state hash, return.
2. **Candidate scan** — bounded by `story.Capacity()` over active slots, no allocation:
   - keep the story with the greatest `last_time` (`StoryBattle.last_time`);
   - tie-break deterministically: lower top-down timeframe index (D1 < H4 < H1 < M15 < M5, same order the tracker uses), then `kind` (resistance before support), then lower `price`. No randomness, no dependence on slot order, so the same snapshot always yields the same choice.
   - stories older than `InpDecCooldownBars` since the last emitted candidate are skipped (reason `COOLDOWN`), and the *choice* is still the same story — the cooldown filters the emission, it does not re-rank.
3. **Filters**, each an explicit branch with its own reason code: minimum events, Control agreement (`AGREE` = Control's classification must equal the candidate direction, `CONTESTED` never agrees), candidate capacity.
4. **Direction** comes only from `InpDecBrokenPolicy` / `InpDecUnbrokenPolicy`, selected by `story_broken`. If the selected policy is `NO_SIGNAL`, the bar ends with `NO_SIGNAL` and the reason that names the policy — *not* a fallback to the other policy.
5. **Evidence**: the story's first and last event ids (see §6) plus up to six of Control's carried ids, oldest first, deduplicated, capped at `GBE_DEC_EVIDENCE`. Ids are copied, never allocated.
6. `m_result` is filled, counters advance (`setups`, `by direction`, one counter per reason code), the state hash is mixed, and — only if `InpDecLogEveryBar` — one diagnostic line is printed. Otherwise the line is printed once at deinit plus on any state change.

One decision per bar, at most. No intra-bar updates, no second pass, no re-ranking after filters.

## 4. Why this document contains no strategy

Hard rule 9 forbids me to invent thresholds, weights or trading logic. A Decision layer *is* trading logic, so the design is split:

- **Mechanism (this document, mine to design):** where a candidate comes from, how stories are ranked, how filters are expressed, how evidence is cited, how the decision is reproduced from the log, how the layer is versioned and fingerprinted, what it costs per bar.
- **Policy (yours, one input each):** what a broken level means, what an unbroken level means, and whether Control may veto.

I will not fill the policy in, not even as a "sensible default", because a default that looks sensible is exactly the invented tuning value the rules forbid. With the shipped defaults the layer produces **no candidate at all**.

If you would rather have Stage C *with* a specific rule, write the rule in words (e.g. "a broken resistance while Control is BUYERS is a BUY candidate, at most once per 12 bars") — that sentence is a rule I can implement exactly, with every number in it as an input, and with the sentence quoted in the PR.

## 5. Determinism, versioning, fingerprints — and the two things this layer must not touch

- `#define GBE_DECISION_LOGIC_VERSION 1`, raised whenever Decision's *results* change.
- Its own `CFingerprint f; f.AddInt("dec_ver", …)` plus every input of §2.4, mixed with `AddInt`/`AddDouble` exactly like `ControlFingerprint()` does. Printed in `[DECISION] enabled …` as `dec config=<hex>`.
- **Never** enters `EFAAEAF1CE71C0B0` (the event-stream fingerprint) or `6F32040EB3005BAE` (Control's). Changing a Decision input must not archive the event file, exactly as changing a Control weight does not archive it today.
- **No `EventStore` writes.** A decision is not a market event: writing it would change `events logged` (baseline 75 884) and make every id after the first decision differ from your recorded baseline.
- **No `g_ids.Next()` calls.** Consuming ids from the shared generator would shift the ids of all later battle events, breaking every id-based comparison you have (Control's `first_id/last_id`, the `[BATTLE]` lines, the replay lines). Evidence is therefore *cited*, not *created*.
- **Replay check**, its own line, same discipline as Control's and Story's: rebuild a second `CDecisionEngine` from the archived events (`Control` replayed through its own engine, `Story` replayed through `CStoryEngine`, both already proven to reproduce), feed `OnBar` per bar, and compare every field. `MATCH` prints one line; `MISMATCH` prints **both value sets** (the owner decision on L-15 — exact comparison, no tolerance, both values visible).
- Replay obeys its own guard: `InpDecEnabled && InpLogEvents && g_store_fail == 0`. Otherwise one explicit `skipped (…)` line naming the reason.

## 6. The one dependency Stage C needs from Stage B: evidence ids

`CStoryEngine` (as delivered in Stage B) does not store event ids per story. So a decision could cite *which* level and *when*, but not *which events* — a hole against hard rule 3 ("every decision reproducible from recorded events plus a config fingerprint").

Proposal, for your approval **before** any Stage C code:

- **Story v1.1, additive only:** `StoryBattle` gains `ulong first_id` and `ulong last_id` (set from `e.id` at open and on every event), and `StoryEnd` gains the same two fields. No counter, no class, no ordering, no result field changes.
- **No `GBE_STORY_LOGIC_VERSION` bump**, on the precedent already set by Control: the per-timeframe `score_tf`/`count_tf` fields were added under version 2 *without* a version bump because results were unchanged. Storing ids changes no result.
- **F7 consequence:** `StoryEngine.mqh` is included by the EA and by `TestStory.mq5`, so **both** would need an F7 again, and nothing else.
- Alternative if you prefer zero changes to a delivered stage: Decision cites only `(bar_time, tf, kind, price, story counters)` and says so in its log line. Cheaper, but a decision cannot then name its evidence events — I recommend the additive change.

## 7. Bounds and hot path

- Per bar: one scan over `story.Capacity()` (64 by default, ≤ 226 by the EA's own limit) + one pass over Control's carried ids (≤ 32) + one pass over `GBE_DEC_EVIDENCE` (8). Constant work, no loops over history, no `ArrayResize`, no strings built unless a line is actually printed.
- Memory: `DecisionResult` only, as a member. No arrays larger than `GBE_DEC_EVIDENCE`.
- Worst case is ~64 × (a few comparisons) per bar, once per bar — the same order as Control's eviction scan. Nothing here is on the tick path; `OnTick` only forwards the already-closed bar.
- No micro-benchmark is claimed. §10 states exactly what one would measure.

## 8. Planned log lines (new only; nothing existing changes)

```
[DECISION] enabled | decision v=1 | enabled=%s | broken_policy=%s | unbroken_policy=%s | control=%s | min_events=%d | max_candidates=%d | cooldown=%d bars | dec config=%s
[DECISION] bars=%I64d | setups=%I64d | buy=%I64d | sell=%I64d | last=bar:%s tf:%s kind:%s price:%.3f dir:%s reason:%s | evidence=%s | fp=%s
[DECISION] replay from store: MATCH | bars=%I64d | setups=%I64d | fp=%s | %.1f ms
[DECISION] replay from store: MISMATCH |…|<field> | live: … | replay: …    (both value sets, exact comparison)
[DECISION] replay from store: skipped (InpLogEvents=false | store failures=N | disabled)
```

Existing lines (`GoldBattleEngine vX.XX (phase N) …`, `[STORE]`, `[WARMUP]`, `[BATTLE]`, `[BATTLE] lifecycle`, `[STATE]`, `[CONTROL]`, `[CONTROL] replay`, `[STORY]`, `[STORY] replay`) stay **byte-identical**, including when the layer is disabled (then exactly one `[DECISION]` line appears, the `enabled` one with `enabled=false`).

The EA banner will need a version token change again at that stage (`v1.19`, `(phase 5)`); that is the only existing-line edit, and it will be disclosed the same way it was in Stage B.

## 9. Tests — `Tests/TestDecision.mq5` (planned, named)

Each test uses explicit expected values. None uses the class under test as its own oracle.

1. `TestDecisionInert` — defaults (`NO_SIGNAL`/`NO_SIGNAL`, or `InpDecEnabled=false`): N bars in, `setups == 0`, `has_setup == false`, reason `NO_POLICY`/`DISABLED`; every direction counter zero.
2. `TestDecisionPolicyMapping` — with `BrokenPolicy = BUY` and `UnbrokenPolicy = SELL`: a broken story yields BUY, an unbroken one yields SELL, and a `NO_SIGNAL` policy never falls back to the other.
3. `TestDecisionRanking` — three active stories with different `last_time` (and one deliberate tie): the most recent wins; the tie is resolved by timeframe, then kind, then price, and the outcome does not depend on slot order (verified by inserting them in the reverse order).
4. `TestDecisionFilters` — `min_events`, `RequireControl=AGREE` (agree, disagree, `CONTESTED`), `max_candidates`, `cooldown`: each produces exactly its own reason code and zero setups; then the same bar with the filter relaxed produces the setup.
5. `TestDecisionEvidence` — cited ids are exactly Control's carried ids plus the story boundary ids, oldest first, deduplicated, capped at 8; with zero ids the field is zeroed and `evidence_count == 0`.
6. `TestDecisionDeterminism` — a 2 000-bar synthetic sequence built from a fixed seed, run twice: identical `DecisionResult` sequence and identical state hash; plus `Setups == buy + sell` and `bars == number of OnBar calls`.

## 10. Micro-benchmark — what would be measured, and what I will not claim

Before any optimisation (rule 7), and only after the correctness tests pass: run 20 000 `OnBar` calls over a synthetic 64-story snapshot inside `Tests/TestPerformance.mq5`'s style, report ns/bar, and compare against a no-op baseline. Until that number exists I claim nothing about speed; the design only argues the *shape* (§7) is constant-time per bar.

## 11. Trading surface

Unchanged and unchangeable from this layer: no `OrderSend`, no `CTrade`, no lot/stop/target field anywhere in §2. `InpExecMode` keeps its default `GBE_EXEC_DISABLED`, and `AUTO` keeps falling back to `SIGNALS_ONLY`. A `DecisionResult` is a value in memory and a line in the log — nothing else.

## 12. Open questions — these block Stage C code

| # | Question | My recommendation |
|---|---|---|
| C-1 | Do you accept the split in §4 (mechanism now, directional policy as your inputs, inert defaults)? Or do you want to give the rule in words so it is implemented exactly? | Accept the split; give the rule when you are ready |
| C-2 | §6: additive `first_id`/`last_id` in Story (recommended, needs a re-F7 of the EA and `TestStory`), or no Story change and weaker evidence? | Additive change |
| C-3 | Evidence size `GBE_DEC_EVIDENCE = 8` — enough? | 8 |
| C-4 | Should `[DECISION]` print one line per bar (`InpDecLogEveryBar`) in the full run, or only the summary + state changes? (A per-bar line for 64 281 bars is a very large log.) | Summary only, per-bar off |
| C-5 | Replay: compare against a Decision replay driven by Control **and** Story replays (recommended — closes the chain), or against Control's live result and Story's live result? | Driven replays |
| C-6 | Confirm Stage C stays memory-only: no `EventStore` write and no id consumption (§5). | Confirm |

Nothing in Stage C starts before those six are answered and the word **"Stage C approved"** arrives — and, practically, before Stage B has been through one real run, because Decision consumes Story's numbers.

## 13. When it is approved — implementation order and gate

1. (If C-2 = yes) additive Story v1.1 change + re-F7 of `TestStory` and the EA; PR contains only that.
2. `Intelligence/DecisionEngine.mqh`, `Tests/TestDecision.mq5`, EA `v1.19` full-file replacement with every changed line listed.
3. F7 list: `GoldBattleEngine.mq5`, `Tests/TestDecision.mq5` (plus `Tests/TestStory.mq5` if C-2 = yes). No other program includes the new header, so nothing else needs rebuilding — and a changed include does not rebuild anything by itself.
4. Owner steps, log lines to paste, prediction table marked UNVERIFIED with the baseline that must not move (75 884 events, `EFAAEAF1CE71C0B0`, `6F32040EB3005BAE`, `opened=3077`, Control `0.4067/BUYERS/26/8526/362/0`), then **STOP**.
5. `main` is never pushed by me; the rollback tag is yours to create.

## 14. What this design refuses to do

- invent the strategy, a threshold, a weight, a risk limit or a tuning value;
- emit, size or route an order, or name a broker/execution API;
- change the event stream, its fingerprint, Control's fingerprint or any existing log line;
- touch `ControlAnalyzer.mqh`, `TestControl.mq5`, `Types.mqh` layout or `sizeof(MarketEvent)`;
- claim a speed, a win rate, a profitability or any measured result that has not been measured;
- start before **"Stage C approved"** — and, per the stage order you set, before Stage B has one real run behind it.

## عقد القرار v2 (v1.20.4) — ملحق

الطبقة كانت في v1 تأخذ الاتجاه من السياسة وحدها. v2 يضيف قيدين (تفاصيلهما الكاملة في
`docs/HANDOFF_v1.20.md` §9):

| القيد | المدخل | الأثر |
|---|---|---|
| اتساق بنيوي | `InpDecRequireCoherence` | اتجاه السياسة يجب أن يوافق هندسة المستوى: `RES+مكسور=صعود`، `SUP+صامد=صعود`، `SUP+مكسور=هبوط`، `RES+صامد=هبوط`. المخالفة ⇒ `INCOHERENT` |
| فلتر اتجاه | `InpDecAllowedDirection` | `BUY_ONLY`/`SELL_ONLY` يرفض المرشّح المعاكس بـ`DIRECTION_BLOCKED` قبل المخاطرة |

الترتيب: `enabled` ← `policy` ← أفضل قصة ← `min_events` ← `cooldown` ← السياسة ← **الاتساق** ←
**فلتر الاتجاه** ← فيتو التحكّم ← `max_candidates`. الإصدار `GBE_DECISION_LOGIC_VERSION = 2`،
والأسباب `INCOHERENT = 10` و`DIRECTION_BLOCKED = 11` (append-only، والعدد 12).

**سلسلة ضمان «لا SELL في BUY_ONLY»:** `CDecisionEngine` هو المصدر الوحيد للاتجاه (ومسار
`InpTestSignal` الصناعي يمرّ بالفلتر نفسه) ⇒ `CRiskManager` ينسخ الاتجاه من نتيجة القرار ⇒
`CTradeExecutor` ينسخه من نتيجة المخاطرة. لا توجد طبقة ثانية تخترع اتجاهاً، ولذلك لا فلتر مكرر.
