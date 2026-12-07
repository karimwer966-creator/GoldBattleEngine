# `[DEAL]` log format — two shapes, one discriminator

Both shapes carry the `[DEAL]` prefix because both are deal-layer facts. They are
**not** interchangeable and are deliberately not unified: one reports what a
broker told us, the other reports what a local simulation decided. Collapsing
them would let a simulated close be read as a broker confirmation, which is
exactly the confusion the audit exists to prevent.

Field 2 is the discriminator. It is **never a number**.

---

## Shape A — broker deal (real/demo account)

Emitted from `GoldBattleEngine.mq5:1992`, in `OnTradeTransaction`, when the
terminal reports a deal that a reservation owns.

```
[DEAL] order=123456789 | deal=987654321 | price=2000.25000 | volume=0.10 | result=APPLIED | broker deal is the fill fact (retcode 0 is not used for deals)
```

| Field | Value |
|---|---|
| 1 | `order=<order ticket>` |
| 2 | `deal=<deal ticket>` |
| 3 | `price=<fill price, 5dp>` |
| 4 | `volume=<real volume, 2dp>` |
| 5 | `result=APPLIED` |
| 6 | trailing prose |

**Field 2 is `deal=` — a numeric deal ticket.**

## Shape B — simulated close (dry-run / mock gateway)

Emitted from `Execution/Gateway.mqh:116`, in `CDryRunGateway::Settle()`, once per
released simulated position.

```
[DEAL] sim_close | order=7 | ticket=7 | reason=CLOSED_BY_TIMEOUT | price=2001.50000 | volume=simulated | open_after=0 | simulated close is a local simulation, NOT a broker fill
```

| Field | Value |
|---|---|
| 1 | `sim_close` (bare token, no `=`) |
| 2 | `order=<simulated ticket>` |
| 3 | `ticket=<simulated ticket>` |
| 4 | `reason=<CLOSED_BY_SL\|CLOSED_BY_TP\|CLOSED_BY_TIMEOUT\|CLOSED_BY_MANUAL\|CLOSED_BY_RECOVERY\|CANCELLED>` |
| 5 | `price=<intended/simulated price, 5dp>` |
| 6 | `volume=simulated` (never a number) |
| 7 | `open_after=<simulated open count>` |
| 8 | trailing prose |

**Field 1 is the bare token `sim_close`; field 2 is `order=`.**

## Shape C — unmatched broker deal (a deal no reservation owns)

Emitted from `GoldBattleEngine.mq5:1997`. Listed for completeness because it is a
third distinct shape and would otherwise look like Shape A to a careless parser.

```
[DEAL] UNMATCHED_DEAL | order=0 | deal=987654321 | no reservation holds this order ticket (foreign, already released, or order=0) - ignored by design, counted
```

| Field | Value |
|---|---|
| 1 | `UNMATCHED_DEAL` (bare token, no `=`) |
| 2 | `order=<order ticket>` |
| 3 | `deal=<deal ticket>` |
| 4 | trailing prose |

It shares Shape B's convention — **bare discriminator token in field 1** — and
Shape A's fields from position 2 onward. That is consistent, not accidental: any
`[DEAL]` line whose first field has no `=` is a **derived or local** conclusion,
while one whose first field is `order=` is a **verbatim broker report**.

Note it is missing its `price=`/`volume=` fields entirely, which is correct: by
definition it was never applied to a reservation, so it has no fill price to
report. A parser must not assume `price=` exists on every `[DEAL]` line.

---

## Side-by-side split on `" | "`

A parser that splits on `" | "` and reads `chunk[0]`:

Shape A:
```
chunk[0] = "order=123456789"   -> key "order"   , value "123456789"
chunk[1] = "deal=987654321"    -> key "deal"    , value "987654321"
chunk[2] = "price=2000.25000"  -> key "price"
```

Shape B:
```
chunk[0] = "sim_close"         -> key "sim_close", NO value
chunk[1] = "order=7"           -> key "order"   , value "7"
chunk[2] = "ticket=7"          -> key "ticket"  , value "7"
```

The three are distinguishable by `chunk[0]` alone:

* Shape A `chunk[0]` contains `=` and its key is `order`.
* Shape B `chunk[0]` contains no `=` at all and equals `sim_close`.
* Shape C `chunk[0]` contains no `=` at all and equals `UNMATCHED_DEAL`.

A parser that instead looks only for a `deal=` key finds it in **A** and never in
**B**, because Shape B has no `deal=` field anywhere. A parser that looks only for
`order=` finds it in both, which is why `order=` alone is **not** a valid
discriminator — use `sim_close` or `deal=`.

## Rules for consumers

1. **Never treat Shape B as a broker fill.** The trailing prose says so, but do
   not rely on prose: `volume=simulated` and the absent `deal=` are the
   machine-checkable markers.
2. **Never sum `volume=` across shapes.** One is lots, the other is the literal
   word `simulated`.
3. **A simulated close is not evidence of anything a broker did.** It is
   evidence that the local state machine released capacity.
4. Counting closures: Shape A comes from the terminal, Shape B from
   `CDryRunGateway::Settle()`, which is the only place `m_open_count` is
   decremented, so Shape B lines equal simulated capacity releases exactly.

## Consumers checked

No code parses either shape. Verified `2026-12-06`:

| Location | Verdict |
|---|---|
| `Tools/def_inventory.py` | definition differ; 0 occurrences of `DEAL` |
| `Tools/` (only file) | no log parser exists |
| `docs/AUDIT_DEMO_READINESS.md:217,277` | prose only |
| `docs/DEMO_TEST_GUIDE.md:163,254` | documents Shape A |
| `docs/HANDOFF_v1.20.md:232` | prose only |
| `docs/REPLAY_AND_RECOVERY.md:85` | documents `UNMATCHED_DEAL` |
| `Tests/*` | no test references `[DEAL]` text; `OnDealFill`/`GBE_DEAL_*` are enum values, not strings; the framework has no string-equality helper |

Changing Shape B's field order is therefore safe today. It will stop being safe
the moment a log parser is written, which is why the discriminator is fixed here
rather than left implicit.
