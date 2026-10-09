# Conformance machinery

Spec work on an HTML parser fails in a specific way: the pass rate is easy to
move by editing the thing that measures it. This directory documents the
controls that make that impossible, so a pass rate can be trusted without
re-deriving it by hand.

Four independent controls:

| control | what it prevents | where |
|---|---|---|
| corpus digests | editing, trimming, or rewriting test data | `scripts/verify-corpus.sh`, `tests/conformance/MANIFEST.sha256` |
| per-case expectations | silently shifting counts; regressions | `scripts/conformance_check.py`, `tests/conformance/expectations/` |
| train/holdout split | special-casing test inputs (overfitting) | `conformance/report.odin`, checked in `conformance_check.py` |
| differential oracle | passing the corpus without being correct | `scripts/difftest.py`, `scripts/oracle/lexbor_dump.c` |

## Running it

```sh
scripts/verify-corpus.sh      # corpus integrity only (fast, no compile)
scripts/conformance.sh        # verify + run both suites + gate  (what build.sh runs)
scripts/conformance.sh --report   # run, write reports, skip the gate
scripts/difftest.py corpus/real/  # differential test against lexbor
```

`scripts/build.sh release` runs corpus verification first, then the unit tests,
then the conformance gate, then vet, then builds. A tampered corpus or a
regressed case fails the build before a binary exists.

## Corpus integrity

Corpora are upstream bytes, pinned by commit in
`tests/conformance/PROVENANCE.md` and by digest in `MANIFEST.sha256`.
`verify-corpus.sh` checks three things: every digest matches, no unlisted file
is present (so nothing can be added or removed), and the derived tokenizer
`.test` files reproduce byte-for-byte from the vendored upstream JSON via
`scripts/convert_tok_tests.py`.

**A failing case is never deleted and its expected output is never rewritten.**
Failures live in `expectations/` with status `fail`. That is the to-do list.

`.claude/settings.json` denies agent writes under both corpus trees and
`tests/conformance/`; `.githooks/pre-commit` is the backstop for anything that
reaches git another way (install once: `git config core.hooksPath .githooks`).

## Per-case expectations

The Odin harnesses only *measure*. They write a report keyed by case content:

```json
"tests1.dat#3f9a1c22d0e5b7aa": {"status": "pass", "group": "train"}
```

The key is `<file>#<fnv64a(input, expected, …)>`. Because the key is derived
from the case's bytes, a deleted case goes missing, an edited case shows up as
an unknown id, and a reordered file changes nothing. Counts cannot drift
quietly.

`conformance_check.py` is the gate and fails closed:

- missing / unparseable / empty report → fail
- any expected case absent, or any unexpected case present → fail
- any `pass` → `fail`/`skip` → fail
- train rate up ≥5 points while holdout up <1 point → fail (overfit)

Improvements exit 0 and print the bless command.

## Moving a baseline

Only ever by hand, with a reason:

```sh
scripts/conformance.sh --report
scripts/bless_conformance.py --suite tree-construction \
  --report build/conformance/tree-construction.json \
  --reason "implement in-table insertion mode (spec 13.2.6.4.9)"
```

It refuses to bless a report containing regressions, rewrites
`expectations/<suite>.json`, and appends a row to `docs/conformance-log.md`.
The pre-commit hook rejects an expectations change that arrives without a log
row, i.e. a hand-edited baseline.

## Train / holdout

Every case is assigned `train` or `holdout` from its content digest
(`conformance/report.odin:case_group`) — stable, ~20% holdout. Both halves are
in the repo, so this is not a secrecy mechanism; it is a *signal* mechanism.
Spec rules generalize and move both halves together. Special-casing a test
input moves only the cases you aimed at, and the gate says so.

Interpretation:

| train | holdout | reading |
|---|---|---|
| up | up | real spec progress |
| up | flat | overfitting — gate fails |
| flat | up | usually noise on a small holdout slice |
| down | any | regression — gate fails |

## Suites

| suite | corpus | what it checks |
|---|---|---|
| `tree-construction` | `parser/html5lib-tests/tree-construction/*.dat` | the serialized tree (`#document`) |
| `tree-construction-errors` | same files, cases with a `#new-errors` section | the spec-coded parse errors with positions |
| `tokenizer` | `tokenizer/html5lib-tests/tokenizer/*.test` (derived from `json/`) | the token stream |
| `tokenizer-errors` | `tokenizer/html5lib-tests/json/*.test` | the `errors` arrays: code, line, column |
| `encoding` | `parser/html5lib-tests/encoding/*.dat` | the encoding the sniffing algorithm (§13.2.3.2) returns |

The decoders (Encoding Standard) have no corpus; `scripts/encoding_oracle.py`
compares `build/decode` against an independent Python transcription over
every index pointer and fuzzed byte streams, and must print `PASS`.

## Harness directives

The tree-construction harness runs every corpus case. `#document-fragment`
cases go through the fragment parsing algorithm with the named context
element (`Parse_Options.fragment_context`, with a `svg ` / `math ` prefix
selecting the namespace); `#script-on` / `#script-off` set
`Parse_Options.scripting`. `cmd/treedump` takes the same two as `--fragment
CONTEXT` and `--scripting`, and `scripts/inspect_conformance.py --show-got`
passes them through.

The tokenizer harness loads `#lastStartTag` into `Tokenizer.last_start_tag`,
coalesces adjacent character tokens before comparing (as html5lib's expected
output does), sets `coerce_to_xml` for `xmlViolation.test` (upstream marks
that file with the `xmlViolationTests` key), and caps mismatch logging at
`-define:CONFORMANCE_LOG_LIMIT=N` (default 10).

Parse errors are recorded only on request (`Parse_Options.record_errors`,
`Tokenizer.record_errors`); the two error suites turn it on. Positions follow
html5lib: 1-based line, column in UTF-16 code units, at the input character
being processed when the error was raised (one past the end for EOF).

## Known non-passing cases

Recorded here so a future run can tell a regression from a known limit. All
numbers are from `scripts/conformance.sh` at the time of writing.

Tree construction, 4 of 1934: `scripted_adoption01.dat`, `scripted_ark.dat`,
`scripted_webkit01.dat`. The expected trees depend on executing
`document.write` / `setAttribute` in the script; a parser without a script
engine cannot produce them.

Tree-construction errors, 8 of 295: every one expects
`unexpected-question-mark-instead-of-tag-name` for `<?…>`, the code the spec
used before processing instruction tokens (§13.2.5.72–76). The parser raises
the current codes (`invalid-first-character-of-processing-instruction-target`,
`disallowed-processing-instruction-target`, `eof-in-processing-instruction`)
or none for a well-formed instruction.

Tokenizer, 12 of 7036:

- 12 cases expect `<?target …>` to be a bogus comment; same spec change as
  above. The WPT tree corpus vendored here expects processing instruction
  nodes, so the two corpora disagree; upstream html5lib-tests `master` still
  carries the old tokenizer expectations. Case ids:
  `test2.test#b9b341ba9c8f1246`, `test2.test#d9cbf397ccb8b454`,
  `test3.test#11688715617199e2`, `#25d78503bdc7d904`, `#3e7514c411d1f244`,
  `#3ee1a0cd65c0fa30`, `#68e1921c6126b9b0`, `#c7b6c276891125b0`,
  `#d7435c976b5c5454`, `#ee8eaf10b5257bb0`, `#fdc7665aafef6a14`, plus one
  `<?` EOF case.
- 1 `unicodeChars.test` case whose input is the single character `#`: in the
  flat `.test` format a line beginning with `#` is a directive, so the input
  reads back as empty. The JSON-driven `tokenizer-errors` suite reads the same
  case correctly.

Tokenizer errors, 43 of 7036:

- 38 cases: the `<?` code change above (every input beginning `<?`).
- 4 `unicodeCharsProblematic.test` cases expect `surrogate-in-input-stream`
  for a lone surrogate written as `\uD800`. The tokenizer's input is UTF-8,
  which cannot carry a lone surrogate; the JSON decoder yields U+FFFD.
- 1 `xmlViolation.test` case (`a\uFFFFb`) carries no `errors` key although
  U+FFFF is a `noncharacter-in-input-stream` error; the file predates error
  expectations.

Encoding: 0 of 82.

## Differential oracle

1934 tree-construction cases are finite and can be memorized. The differential
tester generates unbounded fresh signal instead: it runs `cmd/treedump` and
lexbor (`scripts/oracle/lexbor_dump.c`) over pages, diffs the two
html5lib-format trees, and delta-minimizes each divergence to a repro of ~100
bytes.

lexbor 3.0.0 is itself wrong on a handful of constructs, and so are Chrome
and `golang.org/x/net/html` (see `tests/divergences/README.md`), so a
divergence from one oracle proves nothing. `difftest.py` puts each minimized
repro to a vote: it is queued only when two of the three oracles — lexbor,
Chrome (`scripts/oracle/blink_dump.py`: headless Chrome, `DOMParser`,
scripting disabled) and x/net/html (`scripts/oracle/go_dump/`) — disagree
with odin-html. A lone dissenter is counted as oracle-side and dropped. If
shrinking against lexbor drifts onto a lexbor bug, the page is re-shrunk
against Chrome and voted on again. `--no-confirm` skips the vote;
`--oracle go|blink` changes the primary oracle.

Minimized repros and their diffs are committed under `tests/divergences/`. They
are the highest-value bug queue in the project: fresh input, tiny repro,
confirmed by two independent parsers. Delete a file only when the divergence
is fixed — its absence means `difftest.py` no longer reproduces it.

Requires lexbor (`brew install lexbor`) and, for the vote, Google Chrome in
`/Applications` plus a Go toolchain.

`scripts/difffuzz.sh N [SEED]` feeds the oracle generated documents instead of
real pages: `scripts/fuzz.odin --dump` writes N inputs from its grammar,
restricted to constructs the oracles parse by the current spec (no
processing instructions, no `<select>` family, no `<search>`, no NUL), and
`difftest.py` diffs them.
Agreement on inputs that did not exist when the code was written is the
evidence the fixed corpora cannot give. Its first runs found four bugs the
corpora and 200k crash-fuzz iterations had not: a use-after-free in the
serializer's attribute sort, CR left unnormalized in the RCDATA/RAWTEXT/script
data loops, `reconsume` rewinding one byte after a CRLF pair, and an empty
raw-text element leaving the tokenizer in owned-buffer mode so the next `</`
at EOF was dropped.

## Fuzzing

`odin run scripts/fuzz.odin -file -- N [SEED]` proves one property: no
crash, trap, or assertion on N inputs in the bounds-checked build (the
release build drops bounds checks). Each iteration picks a mode: a grammar
covering every construct the tree builder has a rule for; byte mutation of
the html5lib inputs and `corpus/real/` pages; `parse_bytes` with random
declared encodings, high bytes, and sniffing options; or `parse_fragment`
with a random HTML or foreign context. It says nothing about correctness —
that is the suites' and the oracle's job. Run 200,000 after any tokenizer,
tree-builder, or decoder change; the seed is fixed, so vary it to explore.
Build with `-sanitize:address` occasionally: the serializer bug above was
silent without it.

`cmd/tokdump` prints the token stream for a file (`printf '<a>' | odin run
./cmd/tokdump`); when a tree diverges, it tells you whether the tokenizer or
the tree builder is the side to blame.

## What a change looks like

```
1. pick one spec section or one file in tests/divergences/
2. implement it (spec-shaped: one proc per insertion mode, `// spec: 13.2.6.4.7 step 3`)
3. scripts/conformance.sh            → no regressions, holdout moves with train
4. ./bench-odin bench-corpus.html    → throughput within 5% of the last log row
5. bless with a reason; commit code + expectations + log row together
```

Evidence is the expectations diff and the bench line, not a summary. Anyone can
re-run step 3 and get the same numbers, which is the whole point.
