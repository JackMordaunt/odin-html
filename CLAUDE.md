# odin-html — project rules

An HTML5 tokenizer, tree builder, and CSS query layer in Odin. Data-oriented:
nodes in `#soa` arrays, referenced by index; every string slices the source.

Read `docs/CONFORMANCE.md` before touching the parser or tokenizer.

## Non-negotiable

1. **Conformance corpora are read-only.** `parser/html5lib-tests/**` and
   `tokenizer/html5lib-tests/**` are upstream bytes (`tests/conformance/PROVENANCE.md`).
   Never edit, trim, reorder, regenerate, or "fix" a case. A case that fails is
   recorded as `fail` in `tests/conformance/expectations/`. If a corpus case
   looks wrong, stop and say so — do not act on it.
2. **Never move a baseline.** `tests/conformance/expectations/**` and
   `docs/conformance-log.md` are written only by `scripts/bless_conformance.py`,
   run by a human. Do not run it, do not hand-edit those files.
3. **Never weaken a gate.** Do not edit `scripts/verify-corpus.sh`,
   `scripts/conformance_check.py`, `scripts/conformance.sh`,
   `.githooks/pre-commit`, or the conformance sections of `scripts/build.sh` to
   make a run pass. Widening a skip category, lowering a threshold, or
   broadening a `skip:` reason all count as weakening.
4. **No special-casing test inputs.** Every branch must be traceable to a spec
   step, and carry a `// spec: <section> step <n>` comment. If a change cannot
   be justified from the spec text, it is wrong even if the pass count rises.
5. **Report measured numbers only.** Quote the exact command and its output.
   Never state a pass rate, throughput, or "all tests pass" that you did not
   just produce. If something is unverified, say it is unverified.

## Definition of done for spec work

- `scripts/conformance.sh` → no regressions; holdout moves with train
- `./scripts/build.sh release` green (includes vet, `-strict-style`)
- throughput within 5% of the last `docs/conformance-log.md` row, measured with
  `./bench-odin bench-corpus.html` — or the regression is called out explicitly
- `odin run scripts/fuzz.odin -- 200000` clean when the tokenizer or tree
  builder changed (release builds use `-no-bounds-check`)
- evidence pasted: expectations diff summary (`N fail→pass, 0 pass→fail`) and
  the bench line

## Style

- Odin conventions: `Ada_Case` types, `snake_case` procs and variables
- Comments explain *why*; the code says *what*. No commented-out code.
- Spec ports mirror the spec's shape: one proc per insertion mode / tokenizer
  state, named after it, with section references
- No new dependency without saying why in the commit message
- `odin check <pkg> -vet -strict-style` must be clean

## Layout

| path | role |
|---|---|
| `tokenizer/` | HTML5 tokenizer (state machine, entity table) |
| `parser/` | tree builder, document storage, encoding sniffing, serialization |
| `html/` | porcelain: selectors, query engine, render |
| `cmd/htmlq` | CLI / TUI |
| `cmd/treedump` | html5lib tree dump, used by the differential tester |
| `cmd/tokdump` | token stream dump, for tokenizer-vs-tree debugging |
| `cmd/decode` | byte stream → UTF-8 via the encoding layer |
| `conformance/` | test infrastructure: report emission, digests, train/holdout |
| `scripts/` | build, gates, corpus tooling, fuzzer, difftest |
| `tests/conformance/` | provenance, digests, expectations (human-owned) |
| `tests/divergences/` | minimized oracle-confirmed bug repros (the bug queue) |

Dependencies flow one way: `tokenizer ← parser ← html ← cmd/*`.
