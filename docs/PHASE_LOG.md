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
