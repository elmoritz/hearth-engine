# The receipt

`hearth.receipt`, version 1 (HE-28, E-PROOF-2). What a run of the test suite proved: written by
`hearth-harness verify --results FILE --receipt OUT --commit SHA [--references DIR]`, read by `Receipt(data:)` and
by `hearth-harness verify --receipt FILE [--ids LIST]`, the done-check. The gate writes one per run, as
`<run>/receipt.json`.

The bytes are the scene file's JSON spelling: keys sorted by their UTF-8 bytes, two-space indent, a container that
is empty or holds only scalars on one line. One receipt is one sequence of bytes. It holds no date and no host; the
commit is whatever the caller names (the gate: the head, with `-dirty` when the tree was not clean).

| Key | Type | Meaning |
|---|---|---|
| `format` | string | `hearth.receipt` |
| `version` | integer | `1` |
| `commit` | string or null | The commit that was run |
| `gpu` | string or null | The Metal device the run had; `null` when it had none |
| `complete` | boolean | Derived, never set: `gpu` is not null, `ids.passed` is not empty, and nothing was skipped or failed, by id or by test |
| `ids` | object | `passed`, `skipped`, `failed`: catalogue ids, each list sorted. An id is in exactly one list: the worst outcome of its tests |
| `tests` | object | `passed`, `skipped`, `failed`: how many tests ended each way, with or without an id |
| `references` | array | Per stored reference image: `file` (its path), `sha256` (of its bytes), `approved` (an approval record carries that hash, E-PROOF-1) |

Rules the reader holds, each a refusal with the path of the value (`invalidReceipt`):

- unknown, missing and duplicate keys and wrong types;
- a count below zero; an id listed twice;
- `complete` that is not what the rest of the file says. A receipt with any skip is marked incomplete, and a file
  edited to say otherwise is not a receipt.

The done-check accepts a receipt only when it is complete and every id it is asked for (`--ids`) is in
`ids.passed`. An unapproved reference does not make a receipt incomplete: it is a candidate waiting for the owner
(`docs/process/README.md`, *What the owner decides*), and `hearth-harness verify --references DIR` is the check
that fails on it.

A test's ids are read from its function name, as `scripts/catalogue.py` reads them: a letter of `EDBKCU`, a
section in letters and a number, joined by `-` or `_`, in either case.

The results the receipt is built from are `{"tests": {"<test name>": "passed" | "skipped" | "failed"}}`.
