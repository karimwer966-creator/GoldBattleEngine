# Phase Log — GoldBattleEngine audit series

A running record of phase status changes, including corrections. A phase that
was accepted on insufficient evidence is recorded as such, so a later phase
cannot inherit a false PASS.

---

## Phase 1 — F-02, simulated gateway lifecycle

Status: **ACCEPTED**
Commit: `17f82a5`

Scope: `CDryRunGateway` given a real position lifecycle
(`OPEN → CLOSED / CANCELLED`), a single `Settle()` release point, and a
direction-aware `GBE_LevelHit`.

Recorded limitation: the defect was confined to `CDryRunGateway`.
`CRealGateway::OpenCount()` is derived from live broker positions, so the real
path never had the latch. The mission asked for a lifecycle on both gateways;
adding one to `CRealGateway` would have duplicated broker truth.

Declaration status: **clean** (`decl_check.py --rev 17f82a5` → 0).

---

## Phase 2 — F-01, rejection decomposition

Status: **ACCEPTED**
Commit: `65599d3`

Scope: single `m_rejected` split into four buckets
(`refusals_genuine` / `upstream_silence` / `request_invalid` / `env_unknown`),
classified inside `EndBar()` so no call site can double-count.

Recorded deviations: no `WATCH` risk code exists (and creating one was out of
D3 scope); `DUPLICATE_SETUP` is a decision-layer code that never reaches Risk;
the genuine list's four omissions were classified genuine, making it 13 not 12.

Declaration status: **clean** (`decl_check.py --rev 65599d3` → 0).

---

## Phase 3 — status correction (2026-12-06, Phase 4b)

Phase 3 was accepted on static checks that did **not** include symbol
declaration verification. Phase 4 discovered that `TradeExecutor.mqh` had 5
undeclared members referenced by Phase 3 additions:

    m_closed, m_close_sl, m_close_tp, m_close_timeout, m_close_failed

The Phase 4 commit (`3a386d8`) fixed these. Phase 3 should be read as
**ACCEPTED-PENDING-AUDIT** until Phase 4b's A1 report confirms the tree is
clean.

**A1 outcome:** `Tools/decl_check.py --rev b8bced8` detects all five. The
current tree reports 0. See `docs/DECL_AUDIT_A1.md`.
Phase 3 is therefore **ACCEPTED**, retroactively, on re-audited evidence —
not on the original claim.

This is traceability, not blame. The original Phase 3 statement "static checks
pass" was true of braces and definition inventory, and false as an implication
of compilability. The distinction is recorded here because later phases must not
inherit a false PASS.

---

## Phase 4 — persistence + close-in-flight guard

Status: **ACCEPTED WITH 3 CONDITIONS** (A1, A2, A3 — all closed in Phase 4b)
Commit: `3a386d8`

Scope: v2 state file (slots + field checksum, v1 still readable),
dryrun capacity re-derived from slots rather than a saved counter,
`m_close_in_flight` guard so an asynchronous close holds its capacity.

Recorded defect found during Phase 4: the 5 missing declarations above.

Recorded limitation: G5 (recovery) **DEFERRED**. `GBE_REAL_RECOVERY_SUPPORTED`
remained `false` through this phase.

Declaration status: **clean** (`decl_check.py --rev 3a386d8` → 0).

---

## Phase 4b — recovery (in progress)

Conditions carried in: A1 (audit), A2 (close-confirm deadline), A3 (this file).

A1 closed: see `docs/DECL_AUDIT_A1.md`. The audit instrument itself had to be
repaired and validated before its result counted — its first version reported
zero findings on a tree that does not compile.


## Phase 4b — unverified capability flag

`GBE_REAL_RECOVERY_SUPPORTED=true` as of commit `e36eda1` (the Phase 4b commit;
the flag was flipped as its last change). Flipped without executed verification.

Any production use requires Phase 6 tester evidence. If Phase 6 cannot execute,
the flag must be reverted to `false` before shipping.

Do not treat the flip as a claim that live recovery works. It is a statement
that the code to reconcile against the broker now exists and is covered by
written tests; no test in this repository has been run against a terminal.

### Phase 5 — B1/B2/B3 resolutions

- **B1 closed.** Recovered positions now get a real bar anchor from
  `POSITION_TIME` via `GBE_ComputeOpenBar()`. The `if(opened_bar < 0) continue;`
  guard in `ManageOpenPositions` — which silently disabled the timeout for every
  recovered position — is removed. Without this, one distant-SL position would
  hold the single `max_open` slot forever: F-02 reproduced on the live path.
- **B2 closed (Option A: delete).** `stale_inflight_kept` / `stale_inflight_closed`
  and the `inflight[]` parameter are deleted, not persisted. They could never
  fire, because `m_close_in_flight` is not persisted and every restart therefore
  presented an empty set. R8 was rewritten to assert the state is now
  unrepresentable rather than constructing it by hand.
- **B3 closed.** This section.

### Phase 5 — G6 observation

`CRealGateway::Preflight` rejects `magic == 0` only. A non-`0`, non-`20261201`
magic passes every gate, and reconciliation would then adopt positions carrying
that magic as our own. See `docs/PRESET_NOTES.md`.

---

## Phase 6 — Strategy Tester execution: NOT EXECUTED

**Date:** 2026-12-06. **Status: READY-FOR-COMPILE.** Recovery flag reverted to `false`.

### Toolchain check (the check this phase was gated on)

```
$ for b in metaeditor64 metaeditor64.exe metaeditor metaeditor.exe wine wine64 mql5 mt5 terminal64
      do command -v "$b"; done
metaeditor64       -> NOT FOUND      metaeditor         -> NOT FOUND      mql5        -> NOT FOUND
metaeditor64.exe   -> NOT FOUND      metaeditor.exe     -> NOT FOUND      mt5         -> NOT FOUND
wine               -> NOT FOUND      wine64             -> NOT FOUND      terminal64  -> NOT FOUND

$ find / -xdev \( -iname 'metaeditor*' -o -iname 'terminal64*' -o -iname 'wine*' -o -iname 'mql5*' \)
<no output>

$ ls ~/.wine /opt/wine* /usr/lib/wine
no wine prefix
$ dpkg -l | grep -icE 'wine|mono'   -> 0
```

I also ruled out *acquiring* a toolchain, because "I cannot find it" is a weaker
claim than "it cannot be installed here":

```
$ apt-get download wine64        -> E: Unable to locate package wine64
$ apt-get update                 -> E: List directory /var/lib/apt/lists/partial is missing.
                                    - Acquire (13: Permission denied)     [no root]
$ curl https://www.mql5.com      -> SSL_ERROR_SYSCALL                      [blocked]
$ curl https://download.mql5.com -> SSL_ERROR_SYSCALL                      [blocked]
$ curl https://github.com        -> http=200                               [control: allowlisted hosts only]
```

Egress exists only to `github.com`, `codeload`, `api.github.com` and
`registry.npmjs.org`/`pypi`. MetaEditor is distributed by mql5.com, which is
unreachable, and there is no root to install a wine prefix even if it were
downloadable. **The toolchain cannot be obtained in this environment.** That is
the basis for DG, not merely the absence of a binary.

### The compile command (Q21)

`metaeditor64` has **no** command here; the exact check and output are above.
For the record, the command Phase 6 *would* run, per MQL5's documented CLI:

```
metaeditor64.exe /compile:"%T%" /log:"%T%.log" /inc:"<repo>" GoldBattleEngine.mq5
```

I have deliberately not presented this as verified. **`/inc:` is not a flag I
have been able to confirm against documentation in this environment** (see
`Errors` below), so even the command line is unproven. What is certain is that
it has never been run.

### What this means for every gate

All gates remain **CONDITIONAL PASS, reason "toolchain absent"**. No gate was
upgraded. Specifically, nothing in Phases 1–5 has been compiled: the claim
"0 errors" has never been true, only "0 errors found by static checks that
cannot see type errors, API misuse, or an unbalanced `#include`".

### Decision Gate executed

- **DG-1** — `GBE_REAL_RECOVERY_SUPPORTED` reverted to `false`
  (`Execution/RealGateway.mqh:52`). The recovery code still exists; nothing can
  now reach it. `CRealGateway::Preflight` will return
  `RECOVERY_NOT_SUPPORTED` for every real send, permanently, until a session with
  a compiler flips it back with execution evidence.
- **DG-2** — preset header rewritten with the hard warning (see
  `Presets/production_personal.set`).
- **DG-3** — build status is **READY-FOR-COMPILE**. Not PRODUCTION-READY.

### Where I did not write what DG told me to write

DG-2 specified this expected behaviour: *"EXPECTED BEHAVIOUR: INIT_FAILED on
real account."* **That is not what the code does**, and writing it would have put
a false statement in a file whose entire purpose is to stop someone trusting it.
Checked against `OnInit`:

1. `GoldBattleEngine.mq5:1297` — `if(!InpExecDemoOnly) return INIT_PARAMETERS_INCORRECT;`
   runs **before every other execution gate**. The preset sets
   `InpExecDemoOnly=false`, so initialisation stops here. The result is
   **`INIT_PARAMETERS_INCORRECT`, not `INIT_FAILED`**.
2. The cause is the **demo-only input**, not the recovery flag. Reverting
   `GBE_REAL_RECOVERY_SUPPORTED` to `false` changes nothing about init, because
   init never gets that far. My own Phase 5 report said the preset's
   `InpExecDemoOnly=false` "is the single most consequential line" — it is
   consequential in the opposite direction from the one implied, because the EA
   refuses it outright.
3. If a later change relaxed that guard, the next stop is
   `GoldBattleEngine.mq5:1326`, which requires `ACCOUNT_SERVER ==
   "ICMarketsSC-Demo"`. So a real account is still refused — by identity, not by
   the flag.

The header states the verified outcome. The consequence is recorded here rather
than smoothed over: **`Presets/production_personal.set` cannot start the EA on
any account, real or demo.** It is a description of intent, which is what the
status READY-FOR-COMPILE already implies.

### Condition tracking

- **C1 (MaxSpread / MaxDailyLoss tested only OFF) — OPEN.** Requires CG-4a/4b.
  Cannot close without a tester. Both guards remain evidenced only by "does not
  fire when disabled".
- **C2 (recovery unverified) — OPEN, and now DISABLED.** Requires CG-5. Reverted
  to `false` per DG-1.
- **C3 (`iBarShift` cold start) — OPEN.** Requires CG-5's history-purge step.
  Note the code makes this safe by construction (`RECOVERY_FALLBACK`, age 0, a
  fresh lease), but "safe by reading" is not "observed".

### Four defects found by reading, that no static check reported

Writing Phase 6 code was forbidden without a toolchain, and that is the right
rule. But the *reasoning* Phase 6 forces — "what would happen if this ran?" —
surfaced four problems that the Phase 1–5 static gate reported as clean, two of
them introduced by my own Phase 5 work:

1. **`Tests/TestRecon.mq5` asserted a verdict its own setup can no longer
   produce.** `TestRealGatewayGuards` configured magic `12345` and expected
   `RECOVERY_NOT_SUPPORTED`. After the Q19 fix, magic `12345` stops at
   `BAD_INTENT` one gate earlier. The test would have **failed the moment anyone
   compiled it** — that is, the Q19 fix silently invalidated an existing
   assertion. Fixed: the case now asserts `BAD_INTENT` *and* a second case with
   `GBE_REQUIRED_MAGIC` asserts the recovery verdict, plus a new `Send()` case
   proving a wrong magic cannot reach the terminal.
2. **`TestRecon` line 1203 pins `GBE_EXEC_R_RECOVERY_NOT_SUPPORTED == 21`.** Still
   true, and now load-bearing: this enum value must not move while the gate
   returns it.
3. **No test calls `OnInit`.** Every init-time gate — the demo-only refusal, the
   server-identity check, the `INIT_PARAMETERS_INCORRECT` at 1297 — has **zero**
   test coverage of any kind. The preset's entire safety story rests on a
   function no test has ever entered.
4. **The recovery flag is inert on the init path** and only meaningful inside
   `Preflight`. Reverting it per DG-1 closes C2 by disabling capability; it does
   not make initialisation safer, because initialisation was already refusing.

Defects 1 and 2 are fixed. Defects 3 and 4 are recorded as open findings — they
are exactly the kind of "green because never entered" gap this phase exists to
expose, and fixing them needs a compiler, not more prose.

### Errors made and corrected in this phase

- I nearly wrote DG-2's `INIT_FAILED` into the preset header verbatim. The only
  reason I did not is that I opened `OnInit` to check. Copying a spec's expected
  behaviour into a safety file without reading the code that produces it is the
  same failure mode as an unrun test claiming PASS.
- I also nearly reported "no toolchain" on the strength of `command -v` alone.
  `command -v` proves a binary is not on `PATH`; it does not prove the toolchain
  is unobtainable. The apt/curl/`find` checks above are what make the claim
  defensible.

### What the next session must do, in order

1. Obtain a toolchain (MetaEditor on Windows, or wine + MT5 on Linux with mql5.com
   reachable). Nothing else can start.
2. Fix whatever `metaeditor64 /compile:` reports. **Expect errors**, especially
   in `Tests/TestRecoveryRealPositionTimeout.mq5` and `Tests/TestG6Guard.mq5`,
   which have never been compiled and whose API assumptions were written from
   reading headers.
3. Run all 15+ test binaries. Any test not found is FAIL.
4. Only then the tester pass, CG-4a/4b/4c, and CG-5.
5. Flip `GBE_REAL_RECOVERY_SUPPORTED` to `true` **last**, with CG-5 evidence in
   hand. Not before.

---

## Phase 7A — blocked at the first action, returned to DG

**Date:** 2026-12-06T23:52:56Z. **Outcome: STOPPED AT TOOLCHAIN GATE. No code changed.**

Phase 7A's first action was to verify the toolchain and to stop if any check
failed. All three failed:

```
$ which metaeditor64
exit=1

$ ls "/home/user/.wine/drive_c/Program Files/MetaTrader 5/metaeditor64.exe"
ls: cannot access '...': No such file or directory
   (also tried /opt/metatrader5, /opt/mt5, /usr/share/metatrader5,
    ~/.mt5, /mnt/c/Program Files/MetaTrader 5 — none exist)

$ "<path>/metaeditor64.exe /? 2>&1 | head -5"
bash: <path>/metaeditor64.exe: No such file or directory
exit=127
```

Nothing changed between Phase 6 and 7A: same host, same sandbox, no package
manager access, and mql5.com still unreachable, so the toolchain was not merely
missing but still unobtainable. Phase 6's DG actions remain in force and were
re-verified rather than assumed:

- `Execution/RealGateway.mqh:52` — `#define GBE_REAL_RECOVERY_SUPPORTED false`
- `Presets/production_personal.set:1-8` — hard warning intact
- Status — READY-FOR-COMPILE

### C1–C13: none executed

Every item in Phase 7A depends on a compiler or a terminal. C1 (compile) has
nothing to run. C3 (execute tests) needs EX5 binaries that C2 could not produce.
C5–C9 need the Strategy Tester. C13 is explicitly conditional on C9 evidence, so
the flag does not flip — which is the gate working as designed, not a failure to
perform.

Recording this as a stopped attempt rather than an omission matters: it is the
third consecutive phase where the same wall was hit, and each time the correct
response was to stop and say so rather than to substitute static checks for
execution evidence.

### C10 needs a decision before it can be implemented

C10 offers two ways to close F1, and the choice is consequential enough that it
should be made deliberately rather than while blocked:

- **(a) preset → `InpExecDemoOnly=true`.** The file becomes loadable. But it also
  becomes a preset that cannot place a real order, so the production-intent
  document would describe sending while forbidding it.
- **(b) relax `OnInit:1297`** to accept `false` on a real account with an explicit
  operator acknowledgement.

I lean to **(a)**, on the grounds that a safety gate should be closed by changing
the configuration, not by adding an acknowledgement that turns the gate off. But
(b) is defensible if the intent is that this preset must eventually place real
orders. **This will be implemented when a toolchain exists**, because either
option needs a compile to confirm it did not break init, and F3's test
(`Tests/TestOnInit.mq5`, C11) is precisely the thing that cannot be written
honestly without being able to run it.

### C12 — design objection recorded now

C12 asks to replace the unconditional fail-closed block at `:1344` with
`if(!GBE_REAL_RECOVERY_SUPPORTED) return INIT_FAILED;` so the flag becomes
load-bearing. The change is correct in intent, and I have not made it because it
cannot be compiled or run. One consequence should be on the record before it is
made: **that edit is the one that makes a real send reachable by flipping a
single `#define`.** Today init refuses real sessions unconditionally; after C12,
init succeeds when the flag is true. Flipping the flag must therefore stay gated
on CG-5 executed evidence (C13), and the two changes should not be committed
close together, or the flip becomes a one-line action with no visible review.
