# The build record

`hearth.gate-build/1` (HE-116, E-GATE-5). What the gate's build step built: written by `recorded_build` of
`scripts/harness.py` after every green build, as `hearth-harness.gate-build.json` beside the binary in the folder
`swift build --show-bin-path` names, and read by `python3 -I scripts/harness.py <arguments>`, which runs the binary
only while the record holds (`docs/process/README.md` *The gate*, "Running the harness by hand"). Nothing else
writes one and nothing else reads one; it lives under `.build/` and is never committed.

A JSON object, keys sorted, one-space indent, a closing newline. It holds no date, no host and no commit: the
record is of content.

| Key | Type | Meaning |
|---|---|---|
| `schema` | string | `hearth.gate-build/1` |
| `binary` | string | The SHA-256 of the bytes of `hearth-harness`, lower-case hex |
| `bundles` | string | The tree digest of what the binary loads at run time besides itself: every file in the folders named `*.bundle` beside it (the resource bundle of each target that has resources: the engine's holds `default.metallib`, the harness's the report schemas), paths relative to the binary's folder. Taken when the record is written, after the build |
| `sources` | string | The tree digest of what the binary was built from: `Package.swift` and `Package.resolved` where they exist and every file under `Sources/`, paths relative to the checkout. Taken before the build starts, so a source that changes while the build runs leaves a record the checkout no longer matches |

A tree digest is the SHA-256, lower-case hex, of one line per entry, the entries sorted by path: the path, a NUL,
what stands for the entry, a newline. For a file that is the SHA-256 of its bytes; for a file that cannot be read
the word `unreadable`; for a link to a folder, which is an entry and is not walked, `-> ` and the place it points
to. A file or folder whose name starts with a dot is no entry. No entries: the SHA-256 of nothing.

Rules the reader holds. Each is a refusal, exit 69 with one line and nothing run, and the answer to each is
`scripts/gate fast`:

- no file, not a JSON object, another `schema`, or one of the three digests missing or not a string: the binary
  has no record. A key the reader does not know is ignored;
- `binary` is not the hash of the binary that is there: it was built again;
- `bundles` is not the digest of the bundles that are there: a build changed a resource and left the binary as it
  was;
- `sources` is not the digest of the checkout's sources: the binary is older than the checkout.

The three are asked in that order. A change of shape is a new schema name, and a record of another schema is no
record.
