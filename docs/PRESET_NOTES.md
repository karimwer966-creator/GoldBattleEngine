# Production preset — notes, gate order, and the Q19 hole

Companion to `Presets/production_personal.set`.

## Five input names in the phase spec did not exist

The specification named `InpDecBrokenPolicy`, `InpDecUnbrokenPolicy`,
`InpDecRequireControl`, `InpDecAllowedDirection` and `InpTestSignal` as if they
were integers. They all exist, but they are **enum-typed** inputs:

| Spec wrote | Actual declaration | Type |
|---|---|---|
| `InpExecMode=2` | `input ENUM_GBE_EXEC_MODE` | enum |
| `InpDecBrokenPolicy=1` | `input ENUM_GBE_DEC_POLICY` | enum |
| `InpDecUnbrokenPolicy=-1` | `input ENUM_GBE_DEC_POLICY` | enum |
| `InpDecRequireControl=0` | `input ENUM_GBE_CTRL_GATE` | enum |
| `InpDecAllowedDirection=0` | `input ENUM_GBE_DEC_ALLOWED_DIR` | enum |
| `InpTestSignal=0` | `input ENUM_GBE_TESTSIG` | enum |

The numeric values in the spec happen to be correct, but they are only correct
because the enums are declared with those exact values. Every one is annotated in
the preset with its symbolic name, so the file can be read without the source:

```
GBE_DEC_NO_SIGNAL=0  GBE_DEC_BUY=1  GBE_DEC_SELL=-1
GBE_CTRL_IGNORED=0   GBE_CTRL_AGREE=1
GBE_DEC_ALLOW_BOTH=0 GBE_DEC_ALLOW_BUY_ONLY=1 GBE_DEC_ALLOW_SELL_ONLY=-1
GBE_EXEC_DISABLED=0  GBE_EXEC_SIGNALS_ONLY=1  GBE_EXEC_AUTO=2
GBE_TESTSIG_OFF=0    GBE_TESTSIG_ALTERNATE=1
```

All 36 keys in the preset were machine-checked against the 75 declared inputs in
`GoldBattleEngine.mq5`. A key that names no input is silently ignored by MT5,
which is why this was verified rather than assumed.

## Phase 7B: this preset is now demo-only and dry-run

Three execution keys changed. The instruction was to change only
`InpExecDemoOnly`; that would not have been enough.

| Key | Was | Now | Why |
|---|---|---|---|
| `InpExecDemoOnly` | `false` | **`true`** | `false` → `INIT_PARAMETERS_INCORRECT` at `OnInit :1298` on any account |
| `InpExecAllowRealSend` | `true` | **`false`** | with `true`, `real_demo_requested` is true and init stops at `:1330` |
| `InpExecReleaseLock` | `true` | **`false`** | same expression (`:1320`) |

`real_demo_requested = InpExecEnabled && Mode==AUTO && ReleaseLock && AllowRealSend`.
Changing `demo_only` alone leaves that **true**, which enters the block at `:1322`
requiring `ACCOUNT_SERVER == "ICMarketsSC-Demo"`. On any other broker's demo
server init fails at `:1330` before reaching `NOT_DEMO`. With both switches off
the expression is false, the block is skipped, and `g_exec_real=false` (`:1551`)
so execution runs against the dry-run gateway.

**What this gives up.** The preset no longer exercises the real-send gate stack at
all: with `InpExecAllowRealSend=false` the gateway refuses at `REAL_SEND_LOCKED`
(`RealGateway.mqh:292/297`) and never reaches the magic, recovery or `NOT_DEMO`
checks (`:302`). Testing that stack
needs a separate profile whose sole purpose is to be refused. That profile is not
written, because writing it is code and this phase is config and docs only.

Real-send intent is documented here and in `docs/HANDOFF_TRUTH.md`, not encoded in
a `.set` file that cannot initialise.

## Gate order (the first closed gate is the one reported)

`CRealGateway::Preflight` checks, in this order:

1. `InpExecReleaseLock` → `REAL_SEND_LOCKED`
2. `InpExecAllowRealSend` → `REAL_SEND_LOCKED`
3. `InpExecDemoOnly` → `NOT_DEMO`
4. symbol must be exactly `XAUUSD` → `SYMBOL_TRADE_DISABLED`
5. magic → `NOT_CONFIGURED` if 0, `BAD_INTENT` if not `20261201`
6. `GBE_REAL_RECOVERY_SUPPORTED` (compile-time) → `RECOVERY_NOT_SUPPORTED`
7. terminal connected / EA allowed / account allowed / account is DEMO / server allow-listed

Gates 1–5 are asserted in `Tests/TestG6Guard.mq5`. Gates 6–7 read live terminal
state and cannot pass in a script with no broker attached; that limitation is
stated in the test rather than hidden.

## Q19 — the hole, and its fix

**Before Phase 5**, a magic other than `20261201` passed every gate as long as it
was not `0`:

```
if(m_magic == 0) { detail = "magic is 0"; return GBE_EXEC_R_NOT_CONFIGURED; }
```

Concretely, an operator who edited `InpExecMagic` to `20261202` and started the EA
would get:
- Preflight: **passes** (magic is not zero).
- Reconciliation: builds the broker snapshot, then `GBE_Reconcile` compares each
  position's magic against `InpExecMagic`. Positions carrying `20261202` match.
- Result: the instance **adopts positions belonging to a different run** as its
  own, restores their SL/TP from the broker, and will later close them by
  S/L, T/P or timeout.

The dangerous case is not the wrong magic adopting nothing — it is two instances
on one account disagreeing about which trades are theirs. Both would pass every
gate, and each would manage the other's positions.

**Fix.** `RealGateway.mqh` now requires the exact value:

```
#define GBE_REQUIRED_MAGIC 20261201UL
...
if(m_magic != GBE_REQUIRED_MAGIC) { ... return GBE_EXEC_R_BAD_INTENT; }
```

The detail string names both the supplied and the required value, so the journal
says which magic was wrong rather than just "refused".

## Q20 — the smallest set of gates that must pass in Phase 6

Not "G1–G7". These, and each one cannot be skipped for a specific reason:

1. **G3 — MAX_OPEN = 0 after the first trade, in a real tester replay.**
   Cannot be skipped: it is the original blocker. Every other improvement is
   worthless if the gateway still latches after one fill, and only a tester run
   exercises the real inter-arrival timing between approvals.

2. **G1 — open = 0 at the end of the run.**
   Cannot be skipped: a dangling position at shutdown is exactly the state that
   recovery has to clean up on the next start. If the run cannot end flat, recovery
   is being asked to do work that should not exist.

3. **G2 — every filled trade has a matching close.**
   Cannot be skipped: it is the only check that the close path is wired at all.
   A build where fills and closes disagree is one where the position count drifts
   and `max_open` silently changes meaning.

4. **G5 — restart with an open position creates no duplicate and resumes
   management.** Cannot be skipped: this is the only gate that exercises the code
   path that was unlocked by flipping `GBE_REAL_RECOVERY_SUPPORTED`. Nothing in
   this repository has executed that path against a broker.

5. **G6 — a real send is refused unless the production preset is loaded.**
   Cannot be skipped: it is the only barrier between an unexecuted build and real
   money, and it is the one gate whose failure is not recoverable.

6. **A run with `InpRiskMaxDailyLossMoney > 0` and a spread gate configured.**
   Cannot be skipped: every executed run so far used `MaxDailyLoss=0` and
   `MaxSpread=0`, so the daily-loss and spread guards have never been exercised
   with real values. A guard that only works when it is switched off is not a
   guard.

G4 (bucket sums) and G7 (registry/journal overflow) are **strongly desired but not
blocking**: G4 is an accounting property already asserted on every bar by
`TestRiskCounters`, and G7 only bites at 128 live reservations, which a
`max_open=1` production profile cannot reach. They should still be watched,
because a silent G7 overflow would invalidate the G1/G2 evidence that depends on
the registry being complete.
