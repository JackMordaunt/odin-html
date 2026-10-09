# Insertion Modes, Adoption Agency, Foster Parenting & Template Content — Design

> Status: **implemented** — `parser/tree_builder.odin` is the Option A state
> machine this document proposed. Kept as the record of the analysis and the
> alternatives that were rejected.
> Scope: analyze what it would take to bring the tree builder in
> `parser/parser.odin` up to the HTML5 tree-construction algorithm
> (insertion modes, active formatting elements, the adoption agency
> algorithm, foster parenting, and `<template>` content).

This document is deliberately self-contained: it describes the current
architecture, summarizes the relevant parts of the HTML5 spec, performs a
gap analysis against the measured conformance baseline, proposes three
implementation strategies with effort estimates, and lists the prerequisite
work that must land first.


## 1. Current architecture summary

The parser is a **recursive-descent tree builder** that consumes the pull-based
token stream from `tokenizer.Tokenizer` and appends immutable nodes into a
DOD-styled arena. The whole build is driven by a single `Builder` struct
defined in `parser/parser.odin`.

### 1.1 Data flow

```
parse(text)
  └─ Builder (arena-allocated nodes/attrs/names/class tables)
     └─ parse_document(b, l)            // root + implied head/body + preamble
        └─ parse_children(b, l, parent) // recursive: one call per open element
           └─ dispatch_token(b, l, parent, token)  // one token at a time
              ├─ Character  → append_text (coalesces adjacent runs)
              ├─ Start_Tag  → generate_implied_end_tags? → alloc_node → parse_children
              ├─ End_Tag    → close_element (searches open_names, sets unwind_to)
              ├─ Comment    → alloc_node(Comment)
              ├─ Doctype    → alloc_node(Doctype)
              └─ EOF        → .Stop
```

`parse` (`parser/parser.odin`) owns the arena (`virtual.Arena`), the
transposed `#soa[dynamic]Node`/`[dynamic]Attribute`/interned-name tables, and
freezes them into `Document` on return. The arena is the only long-lived
allocation; the `Builder.nodes` AoS array is scratch and is dropped after the
freeze transpose.

### 1.2 The `Builder` struct

Key fields relevant to tree construction (see `parser/parser.odin`):

| Field | Role |
|---|---|
| `nodes`, `attrs`, `names`, `name_void` | arena + interned tag-name table (with a parallel `bool` marking void elements) |
| `tag_ids` | `map[string]u32` canonical lowercase name → id (parse-time only) |
| `class_ids`, `class_names`, `class_map` | class interning (SoA-friendly class storage) |
| `id_names`, `id_map` | id-attribute interning |
| `open_names` | **the open-elements stack**, but stored as interned *name ids* and parallel to the call stack — `parse_children` pushes on entry, pops on exit. There is no separate structural stack. |
| `unwind_to` | index in `open_names` an end tag is closing *while the recursion unwinds*; `-1` when idle. This is the mechanism by which `</b>` closes through `<i>` etc. |
| `reprocess_token` / `has_reprocess` | when a start tag auto-closes the current element, the token is staged here and re-dispatched at the parent scope after the unwind |
| `pending_text` / `pending_node` | adjacent-text coalescing buffer (avoids O(n²) on stray `<` runs) |
| `html_idx`, `head_idx`, `body_idx` | the *implied* root trio, created up front in `parse_document` |
| `in_head` | a single boolean standing in for the entire "in head" / "after head" / "in body" insertion-mode distinction |
| `doctype_name`, `has_doctype`, `doctype_idx` | DOCTYPE capture (first one wins) |
| `preamble_comments`, `preamble_comment_texts` | document-level comments (siblings of `<html>`) |

The `open_names` stack is the single most important structural fact: **it is
not a standalone data structure, it is shadowed by the call stack of
`parse_children`.** Each `parse_children` frame corresponds to exactly one
open element, and end tags unwind the stack by setting `unwind_to` and
returning `.Stop`/`.Reprocess` up the recursion. This is the deepest coupling
to recursive descent and the central obstacle to a spec-faithful rewrite
(see §4).

### 1.3 `dispatch_token`

`dispatch_token` is the per-token switch. Its notable behaviors:

- **Character tokens** at the document root are routed to `<body>`; whitespace
  while `in_head` is dropped (this is the entire "before head / in head /
  after head" handling collapsed into one `if`).
- **Start tags** run `generate_implied_end_tags` first (auto-close), then a
  head/body redirection block (explicit `<html>`/`<head>`/`<body>` adopt the
  implied node by copying attributes; head-only elements route to `<head>`,
  everything else flips `in_head` to false and routes to `<body>`), then an
  implied-`<tbody>` special case for `<tr>`/`<td>`/`<th>` directly inside
  `<table>`, then `alloc_node` + `parse_children`.
- **End tags** special-case `</head>` (flip `in_head` off), `</body>`,
  `</html>` (ignore — the implied trio is never on the stack), then delegate
  to `close_element`.
- **Comments** and **Doctypes** are appended at the current parent.

### 1.4 `generate_implied_end_tags`

Despite the name, this is **not** the spec's "generate implied end tags"
procedure. It is a hand-rolled auto-close dispatcher keyed on the innermost
open element and the incoming start tag:

- `<p>` is closed by a list of block-level start tags (`is_closing_p_element`
  — `address`, `article`, …, `table`, `form`, headings).
- `<li>` closes a previous `<li>`.
- `<dd>`/`<dt>` close each other.
- `<option>` closes `<option>`; `<optgroup>` closes `<option>`/`<optgroup>`.
- Headings close any open heading.
- `<tr>` closes `<tr>`; `<td>`/`<th>` close `<td>`/`<th>`.
- `<thead>`/`<tbody>`/`<tfoot>` close any open cell/row/section.
- `<caption>` closes open cells/rows.

Each match stages the token in `reprocess_token`, sets `unwind_to` to the
innermost index, and returns `.Reprocess`. The re-dispatch then happens one
level up in `parse_children`. This produces *approximately* the right tree for
common inputs but diverges from the spec in dozens of edge cases (no
"generate implied end tags except for" list, no scope tracking, no
`<button>`/`<form>`/`<li>`-in-`<ul>`-without-`<li>` rules, etc.).

### 1.5 `close_element`

Linear scan of `open_names` from the top for a matching name id. If found,
sets `unwind_to` and returns `true` (caller returns `.Stop`, unwinding the
recursion). If not found, the end tag is silently dropped (spec: parse error,
ignored). There is **no scope checking** (the spec's "button scope", "table
scope", "list item scope", "select scope" are absent), so `</p>` inside a
`<select>` or `</td>` inside a `<table>` behave incorrectly.

### 1.6 Implied head/body generation

`parse_document` unconditionally creates `<html>`, `<head>`, `<body>` up
front. `parse_preamble` consumes leading DOCTYPE, whitespace, and pre-`<html>`
comments. Explicit `<html>`/`<head>`/`<body>` start tags *adopt* the implied
node (copy attributes onto it) instead of creating a new one. This is a
reasonable approximation of the spec's "before html" / "before head" / "in
head" / "after head" modes but it cannot reproduce, e.g., a stray `<head>`
appearing after body content has started, or attributes on a second `<html>`
being merged rather than replaced.

### 1.7 What is deliberately *not* modeled

- **No insertion-mode state machine.** `in_head` is a single boolean.
- **No active formatting element list.** There is no reconstruction of
  formatting elements (`a`, `b`, `i`, `em`, `strong`, …) and no adoption
  agency algorithm.
- **No foster parenting.** Mis-nested content inside `<table>` is inserted
  as a child of the table (or implied `<tbody>`) rather than before it.
- **No `<template>` content** document fragment. `<template>` is treated as
  a generic element whose children are inserted into the tree.
- **No scope types.** End-tag matching is global, not scoped.
- **No scripting flag** (the conformance harness skips `#script-on`/`#script-off`
  cases).
- **No fragment parsing** (`#document-fragment` cases are skipped).

### 1.8 Measured conformance baseline

Running the html5lib tree-construction corpus through the harness in
`parser/conformance_test.odin`:

```
conformance: parser/html5lib-tests/tree-construction:
  595/1565 passed (38.0%), 227 skipped
```

227 cases are skipped because they require fragment parsing or the scripting
flag (neither is supported). Of the 1565 *runnable* cases, **38.0%** pass.
This is the baseline against which any insertion-mode work must be measured.
The `CONFORMANCE_RATCHET` in `conformance_test.odin` is currently `0.0`
(i.e., the suite never fails the build; it only reports), so there is no
regression guard yet — see §6.


## 2. What the HTML5 spec requires

The HTML5 tree construction algorithm is defined in
[WHATWG HTML §13.2.6](https://html.spec.whatwg.org/multipage/parsing.html#tree-construction).
It is a **single-token state machine** driven by an **insertion mode**, an
**open-elements stack**, a list of **active formatting elements**, and a
**stack of template insertion modes**. There is no recursion: the parser is
a loop that reads one token, dispatches on the current insertion mode, and
mutates the stacks.

### 2.1 Insertion modes

There are 21 insertion modes (the spec lists them in a fixed order; the
parser tracks a single `current` mode plus the template-mode stack):

| # | Mode | When active |
|---|---|---|
| 1 | **initial** | before anything else; handles DOCTYPE, BOM, leading whitespace, comments |
| 2 | **before html** | after DOCTYPE (or start); creates the `<html>` element |
| 3 | **before head** | creates `<head>` on demand |
| 4 | **in head** | parsing head content (`title`, `base`, `link`, `meta`, `style`, `script`, `noscript`, `template`) |
| 5 | **in head noscript** | scripting-disabled `<noscript>` in head |
| 6 | **after head** | head closed; body not yet started |
| 7 | **in body** | the bulk of document parsing |
| 8 | **in table** | `<table>` content; fosters mis-nested content |
| 9 | **in table text** | pending character tokens inside a table (whitespace accumulation) |
| 10 | **in caption** | `<caption>` |
| 11 | **in column group** | `<colgroup>` |
| 12 | **in table body** | `<thead>`/`<tbody>`/`<tfoot>` |
| 13 | **in row** | `<tr>` |
| 14 | **in cell** | `<td>`/`<th>` |
| 15 | **in select** | `<select>` (and `in select in table`) |
| 16 | **in select in table** | `<select>` nested in a table |
| 17 | **in template** | `<template>` content; uses the template-mode stack |
| 18 | **after body** | `</body>` seen but `</html>` not yet |
| 19 | **in frameset** | `<frameset>` content |
| 20 | **after frameset** | `</frameset>` seen |
| 21 | **after after body** / **after after frameset** | trailing comments/whitespace |

Each mode has explicit rules for each token kind (Character, Comment,
Doctype, Start_Tag, End_Tag, EOF). Transitions are explicit "switch the
insertion mode to X" statements. Many transitions depend on the
**top of the open-elements stack** (e.g., "if the stack of open elements has
a `td`/`th` element in table scope, switch to in cell").

### 2.2 The open-elements stack

A stack of element nodes (not names — full node references). It supports:

- `push`, `pop`, `top`.
- **Scope checks**: "has an element in *specific scope*". There are six scope
  types: *default*, *list item*, *button*, *table*, *select*, *plain*.
  `has_in_scope(name, scope)` walks the stack from the top, stopping at a
  *scope marker* (`<applet>`, `<caption>`, `<html>`, `<table>`, `<td>`,
  `<th>`, `<marquee>`, `<object>`, `<template>`, plus `<ol>`/`<ul>` for list
  scope, `<button>` for button scope). This is what makes `</p>` inside a
  `<select>` not close a `<p>` outside the select.
- **Generate implied end tags**: pop elements whose name is in a fixed set
  (`dd`, `dt`, `li`, `optgroup`, `option`, `p`, `rb`, `rp`, `rt`, `rtc`,
  `opt`, …) until a non-matching element is reached, optionally with an
  exception list.

The current parser's `open_names` is a parallel array of name ids shadowed by
the call stack; it has **no scope markers and no scope-aware lookup**.

### 2.3 Active formatting element list

A separate list (not the open-elements stack) that records formatting
elements (`a`, `b`, `big`, `code`, `em`, `font`, `i`, `nobr`, `s`, `small`,
`strike`, `strong`, `tt`, `u`) so they can be **reconstructed** when a
character token appears after a formatting element was closed without being
reopened. Example:

```html
<b>foo<p>bar</p>baz
```

The spec keeps `<b>` on the active formatting list; the `bar` text is
reconstructed inside `<b>` (the `<p>` closes the `<b>` per in-body rules, but
the formatting element is reopened for `baz`). Without reconstruction the
current parser produces a flat tree that loses the formatting propagation.

The list also contains **markers** (pushed when entering scopes like
`<table>`, `<caption>`, etc.) which bound reconstruction.

The list is maintained with a Noah's Ark clause: when pushing a formatting
element, if there are already three entries (since the last marker) with the
same tag, attributes, and attribute values, the earliest is dropped —
preventing unbounded growth on `<b><b><b>…`.

### 2.4 The adoption agency algorithm (AAA)

The 8-step algorithm triggered by an end tag whose name is a formatting
element (and a few other cases). It handles mis-nested formatting like:

```html
<b>foo<i>bar</b>baz</i>
```

The naive "close to matching" approach produces an incorrect tree; the AAA
reparents nodes so the formatting elements end up correctly reopened in the
right scope. The steps (summarized):

1. If the current node is not an formatting element and is not `a`, and there
   is no element in scope with the tag → parse error, ignore.
2. Let *subject* = the end tag name. Let *formatting element* = the last
   element ≤ the furthest block in the active formatting list with that tag
   (or abort).
3. Let *current node* = top of stack. If *current node* ≠ *formatting
   element*, parse error.
4. Let *furthest block* = the topmost element below *formatting element* that
   is not formatting (or abort — just pop the formatting element).
5. Let *common ancestor* = the element below *formatting element* on the
   open-elements stack.
6. Let a *bookmark* mark *formatting element*'s position in the active
   formatting list.
7. **The inner loop**: walk from *furthest block* upward, finding candidate
   nodes. For each, if it is a formatting element, remove it from the
   formatting list and the stack; otherwise, insert a clone of it as a child
   of the current *common ancestor*, remove the original from the stack, and
   append the clone to the stack. Continue until reaching *furthest block*.
8. Insert *furthest block* as the last child of *common ancestor*, then for
   each formatting element between *bookmark* and the end, create a clone,
   adopt the children of *furthest block*, append to *furthest block*, and
   push on the stack. Remove the original *formatting element* from the
   formatting list and the stack, and push the last clone.

This is the single most intricate part of the tree construction algorithm.
It is what makes `html5lib`'s `adoption01.dat`/`adoption02.dat` pass.

### 2.5 Foster parenting

"In table" insertion modes (`in table`, `in caption`, `in column group`,
`in table body`, `in row`, `in cell`) redirect certain tokens —
Character/Start_Tag/End_Tag that are not legal table content — to be inserted
**before the table** (specifically, before the `<table>` element on the
open-elements stack), then reprocessed in "in body". This is "foster
parenting". Example:

```html
<table><b>foo</b></table>
```

`<b>` is not legal in `in table`, so it is foster-parented: a `<b>` element
is inserted as the **previous sibling** of the `<table>`, and its content is
parsed in body mode. The current parser has no notion of this; it inserts
`<b>` as a child of the `<table>`.

The spec defines `foster_parent_position(node)` = insert as the last child of
the parent of the last `<table>` on the stack (or before the `<table>`
itself if it is at the root). Implementation requires node insertion at an
arbitrary sibling position, which the current `alloc_node` (which only
appends as `last_child`) does not support directly.

### 2.6 Template content

`<template>` has a **template contents** document fragment: its children are
*not* children of the `<template>` element in the DOM; they are children of a
special `DocumentFragment` owned by the element. The parser maintains a
**stack of template insertion modes** (one per open `<template>`); when a
`<template>` start tag is processed in "in body", the "in template" mode is
pushed and the template contents become the current insertion point. On
`</template>` the mode is popped.

The DOM representation (`Document`/`Node` in `parser/document.odin`) has no
`DocumentFragment` type and no per-element content slot. Modeling template
contents faithfully requires either a `template_contents` field on `Node` (an
index of a synthetic root) or a separate side table.


## 3. Gap analysis

The current parser passes **38.0%** of the runnable html5lib tree-construction
corpus (595/1565; 227 more cases are skipped for fragment/scripting). The
gaps map cleanly onto the spec features in §2:

### 3.1 Insertion modes (largest gap)

- **No "initial" / "before html" / "before head" / "after head"** — collapsed
  into `parse_preamble` + the `in_head` boolean. DOCTYPE-after-content,
  multiple `<html>`/`<head>`/`<body>` tags, and leading comments after the
  DOCTYPE are mishandled.
- **No "after body" / "after after body"** — `</body>` and `</html>` are
  silently ignored, so trailing comments/whitespace are mis-placed.
- **No table insertion modes** — `in table`, `in table text`, `in caption`,
  `in column group`, `in table body`, `in row`, `in cell` are all absent.
  The only table handling is the implied-`<tbody>` special case in
  `dispatch_token`. This alone accounts for a large share of failures in
  `tables01.dat`, `blocks.dat`, `tests20.dat`.
- **No `in select` / `in select in table`** — `<select>` is parsed as a
  generic element; `</select>` and option/optgroup handling are partial.
- **No `in template`** — see §3.4.
- **No `in head noscript`** — scripting is unsupported entirely.

### 3.2 Open-elements stack

- `open_names` stores **name ids**, not node references, and is shadowed by
  the `parse_children` call stack. This makes scope checks, arbitrary
  reordering (AAA), and foster parenting (insert-before) impossible without a
  structural change.
- No scope types, no `has_in_scope`, no `generate_implied_end_tags` with an
  exception list.
- `close_element` is a global linear scan, not scope-bounded.

### 3.3 Active formatting elements + AAA

- Entirely absent. No formatting-element list, no reconstruction, no Noah's
  Ark clause, no adoption agency. `adoption01.dat`/`adoption02.dat` are the
  canonical failure cases; many `tests1*.dat` formatting cases also fail.

### 3.4 Foster parenting

- Absent. `alloc_node` only appends as `last_child`; there is no
  insert-as-previous-sibling path. Mis-nested table content is inserted
  inside the table rather than before it.

### 3.5 Template content

- `<template>` is a generic element with normal children. No
  `DocumentFragment`/`template_contents` concept exists in
  `parser/document.odin`. `template.dat` cases fail.

### 3.6 Secondary gaps (prerequisite work, see §6)

- **Entity table** is incomplete (ROADMAP.md notes this) — affects
  `entities01.dat`/`entities02.dat` at the tokenizer layer, but tree
  construction correctness for `<title>`/`<textarea>` RCDATA also depends on
  it.
- **DOCTYPE handling** is minimal (first DOCTYPE wins; no quirks-mode flag;
  no public/system id capture). `doctype01.dat` partially passes.
- **Comment placement** (before/after `<html>`, inside `<html>` vs at
  document level) is only partially modeled.
- **`<p>` auto-close** is implemented but the "generate implied end tags
  except" list and the `<p>`-in-button-scope rule are not.
- **Scripting flag** — `#script-on`/`#script-off` cases are skipped; `<noscript>`
  behavior and `<script>` end-tag handling differ.

### 3.7 Baseline-by-feature rough breakdown

From the html5lib file names and the 38% pass rate, the failing cases cluster
in: tables, formatting (AAA), template, comments/doctype placement, and
`<p>`/`<li>`/`<dd>` auto-close edge cases. The cases that *do* pass are
overwhelmingly simple well-formed documents with no mis-nesting — exactly
what the recursive-descent + ad-hoc auto-close design handles well.


## 4. Proposed architecture

Three strategies, in increasing order of spec fidelity and effort. They are
not mutually exclusive — (c) is the natural on-ramp to (a).

### 4.1 Option A — Full rewrite: state machine replacing recursive descent

**What.** Replace `parse_children`/`dispatch_token` with a single
`tree_construction_loop` that reads tokens one at a time and dispatches on a
`mode: Insertion_Mode` enum. The `Builder` gains:

```odin
Insertion_Mode :: enum u8 {
    Initial, Before_Html, Before_Head, In_Head, In_Head_NoScript,
    After_Head, In_Body, In_Table, In_Table_Text, In_Caption,
    In_Column_Group, In_Table_Body, In_Row, In_Cell, In_Select,
    In_Select_In_Table, In_Template, After_Body, In_Frameset,
    After_Frameset, After_After_Body, After_After_Frameset,
}

open_elements:   [dynamic]Node_Ref,   // real stack, not shadowed by recursion
formatting_list: [dynamic]AFE_Entry,   // active formatting elements + markers
template_modes:  [dynamic]Insertion_Mode,
head_pointer:    Node_Ref,             // for "in body" → reprocess head elements
form_pointer:    Node_Ref,             // for <form> handling
frameset_ok:     bool,                // "frameset-ok" flag
scripting:       bool,                // scripting flag (config)
mode:            Insertion_Mode,
original_mode:   Insertion_Mode,       // for in_table_text / in_select_in_table
```

`AFE_Entry :: struct { node: Node_Ref, marker: bool }`. Markers are inserted
by scope-creating elements.

**`alloc_node` must grow an insert-before sibling** path for foster
parenting: `insert_node(b, n, parent, before_sibling)` that splices into the
sibling chain and bumps `child_count`.

**`generate_implied_end_tags(b, except: string = "")`** becomes a real
procedure that pops the open-elements stack while the top is in the implied
set, stopping at the exception. This replaces the current
`generate_implied_end_tags(b, token)` auto-close dispatcher, which is
repurposed/removed.

**`reconstruct_active_formatting_elements(b)`** runs before any Character
token in "in body" (and several other modes): it walks the formatting list
back to the last marker (or start), finds the last entry that is not open,
and clones formatting elements forward, pushing each onto the open-elements
stack and appending as a child of the current node.

**`adoption_agency(b, subject: string)`** implements the 8-step algorithm
verbatim against the open-elements stack and formatting list.

**`close_p_element_in_button_scope`**, `has_in_scope`, `in_table_scope`,
`in_list_item_scope`, `in_select_scope` — scope helpers over
`open_elements`.

**Template contents**: add `template_contents: Node_Ref` (index of a
synthetic `DocumentFragment`-style node, or a `template_contents` field on
`Node`) and a `template_modes` stack. `in_template` mode dispatches tokens
into the current template contents; "in template" → "in body" transitions on
non-template content.

**Pros.** Maximal correctness. Faithful to the spec; every html5lib case is
reachable. Eliminates the recursion/stack-shadowing coupling that blocks AAA
and foster parenting. The open-elements stack being a real data structure
unlocks scope checks, reordering, and insert-before for free.

**Cons.** Largest single chunk of work in the project. Touches the
performance-critical hot loop (`parse` is currently ~157 MB/s on the bench
corpus; a state machine with per-token mode dispatch and scope scans will be
slower without care). The `Builder` grows by ~6 fields and several hundred
lines of mode procedures. Risk of regressing the 38% baseline during the
transition if not done in one cut.

**Estimate.** ~2,000–2,800 lines of new/changed parser code; 6–10
implementation chunks (one per mode cluster: head modes, in body, table
modes, select, template, AAA, foster parenting, scope helpers, then
conformance tuning). See §5.

### 4.2 Option B — Hybrid: recursive descent + insertion-mode guards

**What.** Keep `parse_children`/`dispatch_token` as the driver, but add a
`mode: Insertion_Mode` field and a `mode_check` call at the top of
`dispatch_token` that can override the default behavior. The
`open_names` stack is upgraded to store `Node_Ref` (so scope checks and AAA
become possible), and a separate `formatting_list` is added. The mode is
pushed/popped around `parse_children` calls for the table/select/template
modes (which still use recursion but set the mode).

**Pros.** Smaller diff; preserves the current performance characteristics
for the happy path (the common `<div><p>…</p></div>` cases never touch the
new machinery). Incremental: each mode can be added behind the guard.

**Cons.** The recursion/mode coupling is fragile — the spec's mode
transitions are *not* strictly nested (e.g., "in body" can be entered from
"after head" without a new `parse_children` frame, and "in table" can be
re-entered after foster parenting pops back). Maintaining a parallel mode
stack alongside the call stack invites subtle desync. AAA and foster
parenting still need a real open-elements stack with reordering, which
partially defeats the "keep recursive descent" goal. Likely plateaus well
below 100% conformance.

**Estimate.** ~1,200–1,800 lines; 4–6 chunks. Realistic ceiling ~70–80%
conformance (table/select/AAA edge cases remain hard without full mode
transitions).

### 4.3 Option C — Incremental: add modes one at a time, starting with "in body"

**What.** A staged rollout of Option A, ordered by impact:

1. **Prerequisite stack refactor** (chunk 0): replace `open_names: [dynamic]u32`
   with `open_elements: [dynamic]Node_Ref`; add scope helpers; convert
   `close_element` to scope-bounded matching; keep recursive descent for now.
2. **`in body` mode** (chunk 1): the most common mode. Port the
   `generate_implied_end_tags` (with exception list), `<p>` closing,
   `<li>`/`<dd>`/`<dt>`/`<option>`/`<optgroup>` handling, heading closing,
   and the `is_closing_p_element` list into a single `in_body` procedure.
   Add `reconstruct_active_formatting_elements` (no AAA yet).
3. **Head modes** (chunk 2): `initial`, `before html`, `before head`,
   `in head`, `after head`, `after body`, `after after body`. Replaces
   `parse_preamble` and the `in_head` boolean with explicit modes.
4. **Active formatting list + AAA** (chunk 3): add `formatting_list`,
   Noah's Ark, reconstruction, and the 8-step adoption agency. This is the
   biggest single correctness jump.
5. **Table modes + foster parenting** (chunk 4): `in table`, `in table text`,
   `in caption`, `in column group`, `in table body`, `in row`, `in cell`,
   plus `insert_node` (insert-before) and foster-parent redirect.
6. **Select modes** (chunk 5): `in select`, `in select in table`.
7. **Template** (chunk 6): `in template`, template-contents fragment,
   `template_modes` stack, `DocumentFragment`-style storage.
8. **Frameset modes** (chunk 7): `in frameset`, `after frameset`,
   `after after frameset` (low priority; rarely seen).
9. **Conformance tuning** (chunk 8): run the full corpus, fix
   one-file-at-a-time regressions, raise `CONFORMANCE_RATCHET`.

**Pros.** Each chunk is independently shippable and testable; the 38%
baseline is protected at every step (the conformance harness is the guard).
The stack refactor (chunk 0) is a prerequisite that unblocks everything
else without changing observable behavior. Chunks 1–3 alone are estimated
to take conformance from ~38% to ~75–85%.

**Cons.** The stack refactor (chunk 0) is a non-trivial behavioral
preservation exercise — `open_names` is woven through `dispatch_token`,
`close_element`, `generate_implied_end_tags`, and the `unwind_to`/`reprocess`
mechanism. Getting it right without regressing the baseline is the crux.

**Estimate.** ~2,400–3,200 lines total across all chunks (comparable to
Option A, since C *is* A done incrementally); chunk sizes: 0 ≈ 300–400,
1 ≈ 400–600, 2 ≈ 300–400, 3 ≈ 500–700, 4 ≈ 500–700, 5 ≈ 200–300,
6 ≈ 300–400, 7 ≈ 100–200, 8 ≈ 100–300 (tuning).

### 4.4 Recommendation

**Option C.** It is Option A executed in a risk-managed order, with the
conformance harness as the gate. The stack refactor (chunk 0) is the single
hard prerequisite; everything else is additive. Option B is explicitly
*not* recommended — the recursion/mode coupling will fight the spec's
non-nested transitions and the partial open-elements stack will block AAA
and foster parenting anyway.


## 5. Effort estimate

Estimates are rough, in lines of new/changed `parser/*.odin` code and in
implementation "chunks" (a chunk being a single reviewable, landable unit
that keeps the build green and the conformance rate non-decreasing).

| Work item | LOC (Δ) | Chunks | Risk |
|---|---|---|---|
| **Prerequisites** (§6) | 400–700 | 2–3 | low–medium |
| Chunk 0: stack refactor (`open_elements: [dynamic]Node_Ref`, scopes) | 300–400 | 1 | medium — behavioral preservation |
| Chunk 1: `in body` mode + reconstruction (no AAA) | 400–600 | 1 | low |
| Chunk 2: head + after-body modes | 300–400 | 1 | low |
| Chunk 3: active formatting list + AAA | 500–700 | 1 | high — algorithm is intricate |
| Chunk 4: table modes + foster parenting | 500–700 | 1 | high — `insert_node` + mode matrix |
| Chunk 5: select modes | 200–300 | 1 | low |
| Chunk 6: template content + template-mode stack | 300–400 | 1 | medium — DOM model change |
| Chunk 7: frameset modes | 100–200 | 1 | low — rare input |
| Chunk 8: conformance tuning + ratchet raise | 100–300 | 1 | medium |
| **Total (Option C)** | **~2,800–4,000** | **9–10** | |

For comparison, Option A (single rewrite) is ~2,000–2,800 LOC in one large
chunk but with a much higher regression risk during the transition. Option B
(hybrid) is ~1,200–1,800 LOC / 4–6 chunks but caps out well below full
conformance.

**Performance note.** The current parser hits ~157 MB/s on the 105 MB bench
corpus. A state machine with per-token mode dispatch, scope scans (O(stack
depth) per end tag), and formatting-list reconstruction will be slower per
token. Mitigations: keep `dispatch_token`'s fast paths (Character, void
Start_Tag, Comment) branchless for `in body`; cache the top-of-stack node
ref in a register-like local; make scope scans early-out on the common case
(stack depth ≤ a few). Target: stay within 2× of the current throughput on
real-world input; AAA/foster-parenting paths are cold and need not be fast.

**Conformance target after each chunk** (illustrative, to be confirmed by
the harness):

| After chunk | Est. pass rate |
|---|---|
| baseline | 38.0% |
| 0 (stack refactor) | ~38–40% (no behavior change) |
| 1 (in body) | ~55–65% |
| 2 (head/after-body) | ~60–68% |
| 3 (AAA) | ~75–85% |
| 4 (tables/foster) | ~85–92% |
| 5–7 (select/template/frameset) | ~92–96% |
| 8 (tuning) | ~96–99% |

The remaining gap to 100% is entity handling (tokenizer-layer), scripting
flag, and fragment parsing (`#document-fragment`), which are out of scope
for this design.


## 6. Prerequisites

These must land *before* chunk 0 of §4.3. They are tracked separately
(some are the `parser-fixes` chunk and the entity table) and are listed
here only as gating dependencies.

### 6.1 Conformance test suite wired into the build

`parser/conformance_test.odin` exists and runs (38.0% baseline) but
`CONFORMANCE_RATCHET` is `0.0` — the suite never fails the build. Before any
insertion-mode work, the ratchet must be raised to the current measured
baseline (e.g., `0.38`) and wired into `build.sh`/CI so that *regressions*
are caught. Without this, chunk 0's behavioral-preservation goal cannot be
verified. The harness already skips `#document-fragment` and
`#script-on`/`#script-off` cases correctly; that skipping logic should be
audited once but is sound.

### 6.2 The `parser-fixes` chunk (DOCTYPE, `<p>` auto-close, comments)

A separate chunk (referenced in the roadmap as `parser-fixes`) is expected
to land first and address:

- **DOCTYPE quirks-mode flag** and public/system id capture (affects
  `doctype01.dat` and the `initial` insertion mode's quirks-vs-no-quirks
  decision). The current `Builder.has_doctype`/`doctype_name` is a stub; the
  real "initial" mode branches on quirks.
- **`<p>` auto-close completeness**: the current `is_closing_p_element`
  list is close but the spec also closes `<p>` on `<form>` start (with the
  button-scope rule) and on `</p>` when there is no `<p>` in button scope
  (which should generate an implied `<p>`). These interact with the
  `in body` mode design.
- **Comment placement**: comments before `<html>`, between `<head>` and
  `<body>`, and after `</html>` have specific insertion-mode rules
  (document-level vs `<html>`-child vs `<body>`-child) that the current
  `in_head` boolean cannot express. These are prerequisites for the head
  modes (chunk 2).

### 6.3 Entity table (tokenizer layer)

The tokenizer's named-entity reference table is incomplete (ROADMAP.md).
This is a tokenizer-layer concern, but tree-construction conformance for
RCDATA elements (`<title>`, `<textarea>`) and attribute values depends on
correct entity decoding. `entities01.dat`/`entities02.dat` failures are
tokenizer-side, but they depress the tree-construction pass rate and obscure
tree-builder regressions. Land the full entity table (or at least the
`html5lib-tests/entities.dat` subset) before raising the ratchet above ~90%.

### 6.4 `Node_Ref`/`Node` model audit for foster parenting and template

Two model-level changes are prerequisites for specific chunks (not for
chunk 0):

- **Insert-before sibling support** (chunk 4): `alloc_node` only appends as
  `last_child`. Foster parenting needs `insert_node(b, n, parent,
  before_sibling)` that splices the sibling chain and bumps `child_count`.
  This is a localized addition to `parser/parser.odin`, not a model change.
- **Template contents storage** (chunk 6): `parser/document.odin`'s `Node`
  has no `DocumentFragment`/`template_contents` concept. Either add a
  `template_contents: Node_Ref` field (defaulting to `-1`) to `Node`, or
  maintain a side table `map[Node_Ref]Node_Ref` on the `Builder` (frozen to
  a slice at parse end). The field approach is simpler and matches the DOM;
  the side-table approach avoids bloating every `Node`. Decide during chunk 6
  design; it is not a blocker for chunks 0–5.

### 6.5 Scripting flag (optional, later)

`#script-on`/`#script-off` cases are skipped today. Full `in head noscript`
and `<script>` end-tag handling require a `scripting: bool` config plumbed
from `parse` → `Builder`. This is a prerequisite for 100% conformance but
*not* for the insertion-mode work in chunks 0–7 (those modes can be
implemented with `scripting` hardcoded to `false`, matching the current
skip behavior). Land it after chunk 7 if scripting-fidelity cases matter.


## 7. Summary

The current parser is a recursive-descent tree builder with ad-hoc
auto-closing, passing **38.0%** of the html5lib tree-construction corpus.
The path to spec-faithful tree construction is the HTML5 insertion-mode
state machine, a real open-elements stack with scopes, an active
formatting element list, the adoption agency algorithm, foster parenting,
and template-content support.

**Recommended approach: Option C** — an incremental rollout of Option A
(the full state-machine rewrite), gated by the conformance harness, starting
with a stack refactor (chunk 0) that replaces the call-stack-shadowed
`open_names` with a real `open_elements: [dynamic]Node_Ref` and adds scope
helpers. Chunks 1–3 (`in body`, head modes, AAA) are expected to lift
conformance from ~38% to ~80%; chunks 4–7 (tables/foster, select, template,
frameset) reach ~96%; chunk 8 tunes to ~99%. The remaining gap is
tokenizer-side (entities) and out-of-scope features (scripting flag,
fragment parsing).

**Hard prerequisites**: raise `CONFORMANCE_RATCHET` to the measured
baseline; land the `parser-fixes` chunk (DOCTYPE quirks, `<p>` auto-close,
comment placement); land the entity table. **Soft prerequisites** (land
with their chunk): insert-before sibling support (chunk 4), template-contents
storage (chunk 6), scripting flag (post-chunk 7).
