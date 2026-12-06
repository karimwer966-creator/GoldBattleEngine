# A1 — Retroactive declaration audit (Phase 4b)

Required before any recovery code. This is the report the phase demands.

## The instrument had to be validated first

`Tools/decl_check.py` was written for this audit. Its FIRST version reported
`0 findings` on the known-bad tree — it was broken and would have certified a
tree that cannot compile. Three defects had to be fixed before any result meant
anything:

1. **Permissive fallback defeated the whole check.** A pattern `\bm_x\s*;` also
   matches `return m_x;` inside an accessor, so every *used* member silently
   declared itself. This is the reason the first run reported zero on `b8bced8`.
2. **Enum type names were never recorded** (only their values), producing 363
   false "unresolved constant" hits. Enum bodies also hid their LAST value,
   because the closing `}` was consumed as the regex terminator.
3. **Declaration forms it could not see:** multiple names per line
   (`ulong m_t0, m_calls;`), template parameters (`T m_data[];`), struct types
   (`MqlRates m_tmp[];`) and pointers (`CTradeExecutor *m_ex;`) — all reported
   as undeclared members.

The checker now only passes when it can *detect* the original defect. It is
validated in both directions:

    b8bced8 (the phase-3 commit)  -> detects m_closed, m_close_sl, m_close_tp,
                                     m_close_timeout, m_close_failed
    current tree                  -> 0 findings

A checker that reports zero on a tree it has never seen fail is not evidence.

## Report

    Files scanned:                47..57 (per revision, see table)
    Undeclared member references: 0 on the current tree
    Undeclared local variables:   0
    Unresolved enum values:       0
    Unresolved method calls:      0
    Duplicate member declarations:0
    Timestamp (UTC):              2026-12-06 (session, UTC)
    Command used:                 python3 Tools/decl_check.py [--rev <git-rev>]

## Per-revision result

| Revision  | Files | Findings | Meaning |
|-----------|-------|----------|---------|
| `5a28533` | 47 | **0** | merge base, pre-Phase-1 |
| `17f82a5` | 48 | **0** | after Phase 1 (F-02) |
| `65599d3` | 49 | **0** | after Phase 2 (F-01) |
| `b8bced8` | 53 | **15** | after Phase 3 — 5 undeclared members |
| `3a386d8` | 57 | **0** | after Phase 4 fix |

Phases 1 and 2 were declaration-clean. Phase 3 was not, exactly as suspected,
and the defect is confined to `TradeExecutor.mqh` (the 15 findings are the 5
symbols at 3 sites each).

## Verdict

**Pre-Phase-4 tree verified declaration-clean**, with one caveat that must not be
buried: Phase 3's commit `b8bced8` **was** non-compiling, so any Phase 3 status
that implied otherwise was wrong. It is fixed in `3a386d8`.

## What this instrument cannot do

Stated because a zero here is easy to over-read:

* It does **not** type-check. `int` vs `ulong` is invisible to it.
* It does **not** verify signatures or argument counts.
* It does **not** resolve inheritance — a base-class member used in a derived
  class passes via a repo-wide fallback.
* It is a tokenizer, not a parser. MQL5 syntax is tolerated, not understood.

A green run means "no missing DECLARATIONS were found". It is **not** a compile
and must never be reported as one.
