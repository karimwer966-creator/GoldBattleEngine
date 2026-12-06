# First executed run — Strategy Tester, XAUUSD M5

**This is the first compiled and executed evidence in the project.** Everything in
`STATUS_PER_TF_ATR_AND_EXEC.md` before this point was `IMPLEMENTED` (uncompiled).
This document records what the run proves, what it does not, and the defects it
exposes.

## 0. Provenance of the run

Owner-provided terminal log. Not reproduced on this branch.

| Item | Value |
|---|---|
| Terminal | MetaTrader 5 Strategy Tester, "Every tick" |
| Symbol / period | `XAUUSD`, M5 |
| Range | 2025-12-04 22:20 → 2025-12-04 23:56 (server time) |
| Data | 86,232,832 ticks; 33,189 M5 bars generated |
| Memory | 1,981 Mb, of which 1,664 Mb tick data |
| Engine | `v1.20 phase 7`, all layers on (`detect=control=story=decision=risk=exec`) |
| Execution | dry-run gateway, `max_open=1`, `timeout=5` bars, 1 intent total |
| Outcome | "Test passed", final balance 5000.00 USD |

### 0.1 This is a ~1.8-hour window, not a year

The log's first timestamp is `2025.12.04 22:20` and the last is `2025.12.04 23:56`.
That is **96 minutes**, during which 33,189 M5 bars were *generated* — a generation
count, not a count of distinct historical bars. `[STATE] bars=33189` is the
engine's processed-bar counter for the same span.

This matters for every rate quoted below: 1,530 trade approvals in 96 minutes is
a different finding from 1,530 in a year. Earlier documents in this repository
describe a "2026-01-01 → 2026-11-29, 64,530 bars" run; **this is not that run.**

## 1. What the run proves

These move from `IMPLEMENTED` to `EXECUTED` (they ran; that is not the same as
"verified correct"):

- The EA **compiles** and initialises on MT5 with every layer enabled.
- The full pipeline runs end to end: detection → control → story → decision →
  risk → execution, 33,189 bars, no crash, no assertion.
- **The event store logs 39,420 records with zero write failures** and the
  Control, Story, Decision, Risk and Execution replay checks all report
  `MATCH` from the stored records. Replay determinism is the strongest result in
  this log.
- **The battle lifecycle invariant holds**: `created=1974`,
  `created == expired + evicted + active` → `OK`, and the after-warm-up
  end-event reconciliation matches the log exactly (`1662` = `1662`).
- **The story invariant holds**: `opened == ended + active` → `OK`.
- **`NEVER_SENT` appears in the execution reason table** (`reason=NEVER_SENT
  count=0`) — the CB-09 vocabulary addition is live and correctly zero.
- Performance is not a bottleneck: new-bar path `avg 17.1 µs / max 330 µs`
  over 33,189 calls.

## 2. What the run does not prove

- **One configuration, one symbol, one 96-minute window.** No parameter sweep.
- **A dry-run gateway only.** `filled=1 (mock=1 demo=0)`. No broker round trip,
  so none of CB-02 / CB-08 / CB-09's real-gateway paths were exercised.
- **`CB-05` (per-timeframe ATR) was not active.** `InpAtrPerTimeframe` defaults
  to `false`, and with `InpWinM5=0` only D1/H4/H1/M15 levels exist. The run
  says nothing about the per-timeframe path.
- **`CB-01` (restart floor) was not exercised.** `restart guard=ledger floor bar
  -1` — status persistence is off, so no restart occurred.
- No forward test, no demo account, no real account.

## 3. Defects exposed by the run

### D-01 (HIGH) — `MAX_OPEN` fired 1,530 times because the dry-run gateway never closes a position

**Evidence.** 1,531 risk approvals produced exactly **1** execution intent.
`[EXEC] reason_count | reason=MAX_OPEN count=1530`, `intents=1`, `open=1`.

**Mechanism.** `Execution/Gateway.mqh` sets `m_open[idx] = true` on send and only
ever clears it in `Cancel()`. Nothing in the dry-run gateway closes a position on
its own. Meanwhile `CTradeExecutor::OnBar` takes
`open_now = max(reg_open, gw.OpenCount())` and refuses when
`open_now >= m_p.max_open` — with `max_open = 1`, the first fill latches the
gateway permanently shut for the rest of the session.

**Why it is not only a test artefact.** The production `CRealGateway` derives
`OpenCount()` from live positions, so in real operation a position that hits SL/TP
frees the slot. But the *dry-run path used for all research replay* has no such
release, so **every research run that enables execution is bounded at one
intent**. That makes the dry-run gateway unusable for any multi-trade study, and
it silently understates execution volume by a factor of ~1,530 in this window.

**Not fixed here.** Fixing it means deciding what a *mock* fill's lifetime should
be (close on SL/TP touch? on N bars? never?), which is a research-design decision,
not a bug fix. Recorded instead so no one reads `intents=1` as a signal-quality
result.

### D-02 (MEDIUM) — `[RISK] rejected` counts "no request" as a rejection

**Evidence.** `[RISK] bars=33189 | approved=1531 | rejected=31658`, and
`reason=NO_REQUEST count=31658`. `1531 + 31658 = 33189` exactly.

**Mechanism.** `Risk/RiskManager.mqh::EndBar()` increments `m_rejected` for every
refusal path, and the `NO_REQUEST` path (`!req.has_candidate`) is one of them. So
`rejected` is not "trades refused by risk" — it is "every bar that produced no
trade", including the 15,685 `NO_STORY` and 15,973 `DUPLICATE_SETUP` bars
upstream.

**Consequence.** Any report quoting `rejected=31658` as a risk-statistic is
wrong by three orders of magnitude. Risk *actually* rejected **zero** trades in
this run: all 1,531 approvals are counted `reason=OK`, and the only gate that
stopped anything downstream was execution's `MAX_OPEN` (D-01).

### D-03 (LOW) — three orphaned story ends

`[STORY] orphan_end=3 | unmatched=0`. An orphan end is a story-close whose open
event was never seen. Three out of 1,659 ends (0.18%) is small and the replay
reproduces them exactly (`MATCH`), so they are deterministic, not a race. Worth a
follow-up only to confirm the warm-up boundary explains them: stories alive at
the start of the window have no visible open by construction.

## 4. Contradiction to reconcile: duplicate ratio vs approval rate

`DUPLICATE_SETUP` fired on 15,973 of 33,189 bars (48%) and `NO_STORY` on 15,685
(47%), leaving only 1,531 approvals (4.6%). A duplicate-suppression guard
rejecting roughly half of all bars means the guard is doing most of the work.

There is a plausible benign explanation — with `InpWinM5=0` there are only four
level timeframes, so setups cluster on a handful of levels and the same
(story, level) pair recurs until the story ends. But it should be confirmed
before any study treats these bars as independent observations: **overlapping
train/eval windows and non-independent observations are exactly what research
integrity rules 13 forbids.**

## 5. Fingerprints — one claim corrected

The log prints `[STORY] fp=4513AD322CC6AD29` and `[DECISION]
fp=EFC862C13241C2D6`. An independent reimplementation of `CFingerprint` does
**not** reproduce them, and that is **correct behaviour, not a defect**:

- `[STORY] fp` is `StoryEngine::Fp()` — a live FNV-1a stream over per-event
  mixes (`MixEvent`), seeded with logic version and capacity. It cannot be
  recomputed from the log because the per-event type/tf/kind are not logged.
- The *config*-style `StoryFingerprint()` does reproduce: `story_ver=1`,
  `story_cap=64` → `4B5673A01BAA9D51`, matching the documented value.
- Likewise the event-stream config fingerprint `EFAAEAF1CE71C0B0` is unaffected
  by this run.

So the two "unexpected" values in the summary lines are live-state hashes. Do not
diff them against the documented config fingerprints.

## 6. Reproduction recipe

To reproduce **exactly** this run:

1. MT5 Strategy Tester, symbol `XAUUSD`, period `M5`, model **Every tick**.
2. Date range `2025.12.04 22:20` → `2025.12.04 23:56` (server time).
3. All layers enabled; `InpExecMaxOpen=1`, `InpExecTimeoutBars=5`,
   `InpExecPersistState=false`, dry-run gateway, `InpWinM5=0`, `InpWinD1..M15`
   per preset.
4. Expect: `bars=33189`, `events=39420`, `setups=1531`, `intents=1`,
   `reason_count MAX_OPEN=1530`, and `MATCH` on all five replays.

Any study that reports numbers must state these five fields, per research
integrity rule 19. A result quoted without them is not reproducible.

## 7. Status after this run

| Item | Before | Now |
|---|---|---|
| EA compiles | unknown | **EXECUTED (this configuration)** |
| Pipeline end-to-end | `IMPLEMENTED` | **EXECUTED** |
| Replay determinism | `IMPLEMENTED` | **EXECUTED, all 5 layers MATCH** |
| Battle / Story invariants | `IMPLEMENTED` | **EXECUTED, both OK** |
| CB-02/08/09 real-gateway paths | `IMPLEMENTED` | still `UNEXERCISED` |
| CB-05 per-timeframe ATR | `IMPLEMENTED` | still `UNEXERCISED` (flag off) |
| CB-01 restart floor | `IMPLEMENTED` | still `UNEXERCISED` (persistence off) |
| Execution volume correctness | assumed | **DEFECTIVE in dry-run (D-01)** |
| Risk rejection statistics | assumed | **MISLEADING (D-02)** |

**Verdict: the engine runs and is deterministic. It is not yet trustworthy for
execution studies**, because the dry-run gateway admits only one intent per
session (D-01) and the risk rejection counter does not mean what its name says
(D-02).
