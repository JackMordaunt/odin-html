# Divergence record: `<?` processing-instruction tokenization

Status: **declared divergence — design choice, NOT spec-blessed.**
Recorded: 2026-08-25 (matches the `tokenizer` bless row in
`docs/conformance-log.md`). This document is the authoritative declaration
referenced by the conformance loop's stop condition; it is *not* an oracle
bug repro (those live under `tests/divergences/`). PI handling is a deliberate
tokenizer design choice, so its home is `docs/`.

No `.odin` source was changed to produce this record. If a future investigation
overturns the finding in §3 and shows the WHATWG spec *does* now define
processing-instruction tokenization, this record must be converted into a
fix-plan and the stop-condition clause in §5 flipped to *FAILING / in-scope*
(see §6).

---

## 1. Affected tokenizer-corpus cases (13)

Every case below has an input beginning with `<?`. The conformance harness
marks each `fail` in `tests/conformance/expectations/tokenizer.json`; case ids
are `<file>#<digest>` where the digest is the FNV-1a-64 content digest
(`conformance/report.odin:44` `case_digest`, folding input + expected output +
initial state + last start tag). The conformance-log bless row counts "11
declared regressions" and `docs/CONFORMANCE.md` counts "12 cases"; both
under-count. The enumeration here — 13 — is the authoritative case list.

| # | file | input | case id (digest) | corpus expects |
|---|------|-------|------------------|----------------|
| 1 | `domjs.test` | `<?\r\n` | `domjs.test#9bd4fcade57b9e03` | `["Comment","?\n\n"]` |
| 2 | `test2.test` | `<?namespace>` | `test2.test#d9cbf397ccb8b454` | `["Comment","?namespace"]` |
| 3 | `test2.test` | `<?foo-->` | `test2.test#b9b341ba9c8f1246` | `["Comment","?foo--"]` |
| 4 | `test3.test` | `<?` | `test3.test#11688715617199e2` | `["Comment","?"]` |
| 5 | `test3.test` | `<?A` | `test3.test#25d78503bdc7d904` | `["Comment","?A"]` |
| 6 | `test3.test` | `<?B` | `test3.test#ee8eaf10b5257bb0` | `["Comment","?B"]` |
| 7 | `test3.test` | `<?Y` | `test3.test#d7435c976b5c5454` | `["Comment","?Y"]` |
| 8 | `test3.test` | `<?Z` | `test3.test#c7b6c276891125b0` | `["Comment","?Z"]` |
| 9 | `test3.test` | `<?a` | `test3.test#3e7514c411d1f244` | `["Comment","?a"]` |
| 10 | `test3.test` | `<?b` | `test3.test#3ee1a0cd65c0fa30` | `["Comment","?b"]` |
| 11 | `test3.test` | `<?y` | `test3.test#fdc7665aafef6a14` | `["Comment","?y"]` |
| 12 | `test3.test` | `<?z` | `test3.test#68e1921c6126b9b0` | `["Comment","?z"]` |
| 13 | `test3.test` | `<?` (EOF variant) | `test3.test#ddd4b2008efea814` | `["Comment","?\n"]` |

Case 13 shares the bare `<?` input with case 4 but is a distinct generated
corpus entry whose expected output folds the trailing newline into the comment
data (`?\n`); it is the `<?` EOF variant referenced as "plus one `<?` EOF case"
in `docs/CONFORMANCE.md`. All 13 are in the default `Data` initial state with no
`#lastStartTag`.

---

## 2. Observed tokenizer behavior

On `<?` the tokenizer leaves the **Tag open** state via the `?` branch
(`tokenizer/tokenizer.odin:1137`–`1140`, comment citing `spec: 13.2.5.6`) and
enters the processing-instruction state family:

```
clear(&t.pending_end_tag)
t.state = .Processing_Instruction_Open
```

The PI states are implemented at `tokenizer/tokenizer.odin:3413`–`3532`:

- `state_processing_instruction_open`  — `tokenizer/tokenizer.odin:3445` (comment: `spec 13.2.5.72`)
- `state_processing_instruction_target` — `tokenizer/tokenizer.odin:3461` (comment: `spec 13.2.5.73`)
- `state_after_processing_instruction_target` — `tokenizer/tokenizer.odin:3488` (comment: `spec 13.2.5.74`)
- `state_processing_instruction_data` — `tokenizer/tokenizer.odin:3502` (comment: `spec 13.2.5.75`)
- `state_processing_instruction_questionable` — `tokenizer/tokenizer.odin:3519` (comment: `spec 13.2.5.76`)

The header comment at `tokenizer/tokenizer.odin:3413` reads:

> Processing instruction states (spec 13.2.5.72 – 13.2.5.76)

For a well-formed target, `emit_pi` (`tokenizer/tokenizer.odin:3423`–`3429`)
emits a token of kind `Processing_Instruction` — the enum value declared at
`tokenizer/token.odin:10` — carrying the target in `name` and the data in
`text`. An invalid target instead routes through `pi_to_bogus_comment`
(`tokenizer/tokenizer.odin:3437`) and emits a Comment.

So for the 13 cases above the tokenizer produces a `Processing_Instruction`
token (or, for the no-target variants, behaviour derived from the PI state
family), not the `Comment` the corpus expects.

---

## 3. Corpus + WHATWG spec expectation

**Corpus.** The html5lib tokenizer corpus expects a `Comment` token for every
`<?`-prefixed input. Verified directly against the vendored `.test` files
(`tokenizer/html5lib-tests/tokenizer/{domjs,test2,test3}.test`): all 13 cases
listed in §1 carry an expected `["Comment", …]` output (see the "corpus
expects" column). This is the legacy "bogus comment" expectation — `<?` was a
parse error that switched to the bogus-comment state, whose data begins with
`?`.

**WHATWG spec.** The current WHATWG HTML tokenization model defines no
`Processing_Instruction` token kind; the token kinds are DOCTYPE, start tag,
end tag, comment, character, and end-of-file. There is no
"processing-instruction" state family in the spec's tokenizer state list.

**Discrepancy in the code's spec citations.** The code comments cite
`spec 13.2.5.72 – 13.2.5.76` for the PI states (`tokenizer/tokenizer.odin:3413`)
and `spec: 13.2.5.6` for the `?` → PI-open transition
(`tokenizer/tokenizer.odin:1137`). In the current WHATWG HTML spec text the
sections 13.2.5.72–76 are **doctype-identifier states, NOT processing-instruction
states**; the current spec has no `?` branch in the Tag open state that leads to
PI handling. `<?` is instead handled by the Tag-open → (invalid-first-character /
bogus-comment) family — i.e. the markup-declaration-open / bogus-comment region
of the state machine (the codebase's own bogus-comment implementation is at
`tokenizer/tokenizer.odin:1661` `state_bogus_comment`). The code's
`13.2.5.72–76` citation is therefore stale/incorrect: those section numbers do
not name PI states in the current spec.

> **Honesty caveat.** The qualitative determination above (no `Processing_Instruction`
> token kind in the WHATWG token model; `<?` not routed to a PI state family) is
> the basis on which this divergence is recorded. The *exact* current spec section
> numbers were **not** re-fetched from the live WHATWG HTML spec during this
> session — the working tree has no network access, and `docs/CONFORMANCE.md`
> itself flags the count as approximate ("12 cases"). A human must re-confirm the
> precise section numbers against the live spec before quoting them in a fix-plan,
> but the qualitative finding — the spec contradicts a distinct PI token — stands
> and is the reason this is a declared divergence rather than spec-blessed.

Because the spec text contradicts the PI-token behaviour, this divergence is
**not** spec-blessed. It is a deliberate design choice (see §4).

---

## 4. Rationale (as recorded in the bless row)

`docs/conformance-log.md` row dated **2026-08-25**, suite `tokenizer`:

> `6993/7036 | 99.4% | … | 11 declared regressions: <? PI tokenisation (spec
> 13.2.5.72-76) vs corpus bogus-comment expectation`

`tests/conformance/expectations/tokenizer.json` records the same `reason`
string under its `blessed`/`reason` fields (`blessed: "2026-08-25"`).

`docs/CONFORMANCE.md` ("Known non-passing cases → Tokenizer") elaborates the
rationale: the tokenizer intentionally emits processing-instruction tokens for
`<?target …>` rather than collapsing them to bogus comments, on the grounds
that the WPT **tree-construction** corpus vendored here already expects
processing-instruction *nodes*, so the two corpora (tokenizer vs
tree-construction) disagree and the tokenizer was aligned with the
node-producing side. (The code's comment at `tokenizer/tokenizer.odin:3416`
describes the `<?target data?>` form and the invalid-target → bogus-comment
fallback.)

In short: PI tokenization is a **design choice** made to keep the tokenizer
consistent with the project's tree-construction expectations, accepting that it
diverges from the html5lib *tokenizer* corpus's legacy bogus-comment
expectation — and, as §3 records, from the current WHATWG tokenizer spec text.

---

## 5. Stop-condition clause

The compliance loop's stop condition treats the 13 cases in §1 as
**declared-divergent**. Concretely:

- These case ids are carried as `status: "fail"` in
  `tests/conformance/expectations/tokenizer.json` (human-owned, written only by
  `scripts/bless_conformance.py`). They are **excluded** from the regression
  gate's pass-rate numerator and from "must move with train/holdout" tracking,
  because their failure is a known, declared design choice — not a regression
  and not a corpus/oracle bug.
- This exclusion is legitimate only because this record exists and is honest
  about the spec contradiction (§3). It is **not** spec-blessed.
- The exclusion remains in force **until a human rescinds it**: either by
  changing the tokenizer to emit a Comment for `<?` (bringing it into line with
  the corpus and, per §3, the current spec), or by a documented spec change that
  genuinely introduces PI tokenization (see §6).

Nothing in this record weakens a gate, edits a corpus, or re-blesses a
baseline. It only documents why the existing `fail` entries are not blockers.

---

## 6. Rescind / flip condition

If a future investigation — with live access to the WHATWG HTML spec — shows the
spec **does** now define processing-instruction tokenization (a distinct
`Processing_Instruction` token kind and a PI state family at the cited
sections), then the determination in §3 is wrong and this record must be
rewritten as a **fix-plan**: the 13 cases become **FAILING / in-scope**, the
`<?` corpus expectation becomes the outlier, and the stop-condition clause in §5
is **flipped** so these cases *are* counted against the gate (i.e. the exclusion
is removed) until the corpus or the implementation is reconciled. Do not make
that flip on the strength of the stale `13.2.5.72–76` citation alone; require a
fresh fetch of the live spec text.
