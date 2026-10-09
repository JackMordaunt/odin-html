package html

/*
	Query engine: matches a compiled Selector against the document.

	Candidates come from a linear scan of the node arena (document order ==
	arena order, since the parser appends in DFS pre-order). Each candidate
	is tested against the rightmost compound, then combinators are walked
	leftward through parent / sibling links.

	Results are node refs into the frozen arena — no node copying.
*/

import "../parser"
import "../tracer"
import "core:strings"

// Match_Mode controls how name-bearing simple selectors (tag, class, id,
// attribute name/value) compare against the document. Structural tests
// (combinators, grouping, pseudo-classes) are unaffected.
//
// .Exact is CSS semantics. .Prefix treats every typed name as a prefix —
// `.filter` matches class="filter-by-text" — so matches stay alive while
// a name is still being typed (htmlq's interactive mode uses this).
Match_Mode :: enum u8 {
	Exact,
	Prefix,
}

// query returns the refs of all element nodes matching the CSS selector,
// in document order. The result is allocated with `allocator`; delete it
// when done. A selector that fails to parse returns an error; a selector
// with no matches returns an empty (nil) slice and no error.
query :: proc(
	doc: ^Document,
	selector: string,
	mode := Match_Mode.Exact,
	allocator := context.allocator,
) -> (refs: []Node_Ref, err: Selector_Error) {
	ctx := tracer.zone_scoped("html.query")
	tracer.zone_text(ctx, selector)

	it, it_err := query_iter(doc, selector, mode)
	if it_err.message != "" {
		return nil, it_err
	}
	defer query_iter_delete(&it)

	out := make([dynamic]Node_Ref, 0, 16, allocator)
	for ref in query_iter_next(&it) {
		append(&out, ref)
	}
	tracer.zone_value(ctx, u64(len(out)))

	if len(out) == 0 {
		delete(out)
		return nil, {}
	}
	return out[:], {}
}

// first returns the first element matching the CSS selector in document
// order, or ok=false if nothing matches. A selector that fails to parse
// returns ok=false and an error; callers can inspect `err` to distinguish
// an invalid selector from a valid one with no matches.
first :: proc(
	doc: ^Document,
	selector: string,
	mode := Match_Mode.Exact,
) -> (ref: Node_Ref, ok: bool, err: Selector_Error) {
	ctx := tracer.zone_scoped("html.first")
	tracer.zone_text(ctx, selector)

	it, it_err := query_iter(doc, selector, mode)
	if it_err.message != "" {
		return -1, false, it_err
	}
	defer query_iter_delete(&it)

	ref, ok = query_iter_next(&it)
	tracer.zone_value(ctx, u64(1) if ok else u64(0))
	return
}

// Fast_Kind identifies which single-simple fast path the iterator
// uses, avoiding the general matcher dispatch (matches_selector →
// matches_complex → matches_compound → matches_simple) per candidate.
Fast_Kind :: enum u8 {
	None,  // general matcher, optionally seeded (see Query_Iterator.seeds)
	Tag,   // bare tag(s): integer scan of the name_id column
	Class, // bare .class: integer scan of class-id runs
	Id,    // bare #id: inline node_attr("id") scan
}

// MAX_SEEDS caps how many distinct rightmost tag names a selector can be
// prefiltered on. Selector groups are small in practice; a wider group just
// falls back to testing every element.
MAX_SEEDS :: 8

// Query_Iterator yields matching element refs lazily in document order.
// It owns a compiled selector: the allocation is released automatically
// when the iterator is exhausted; call query_iter_delete if you abandon
// iteration early (safe to call unconditionally — it is idempotent).
Query_Iterator :: struct {
	doc:       ^Document,
	sel:       Selector,
	mode:      Match_Mode,
	cursor:    Node_Ref, // next candidate to test
	fast_kind: Fast_Kind,
	fast_id:   u32,    // resolved interned id (Class, Id)
	// Candidate prefilter: a node whose name_id is not in seeds[:seed_count]
	// cannot match, so it is skipped without entering the matcher. Populated
	// from the tag in each complex's rightmost compound; seed_count == 0
	// means every element has to be tested.
	seeds:      [MAX_SEEDS]u32,
	seed_count: int,
}

// query_iter compiles the CSS selector and returns a lazy iterator over
// matches. Step it with `next` (or query_iter_next). A non-empty
// Selector_Error means the selector failed to parse; the iterator then
// yields nothing.
query_iter :: proc(
	doc: ^Document,
	selector: string,
	mode := Match_Mode.Exact,
) -> (it: Query_Iterator, err: Selector_Error) {
	ctx := tracer.zone_scoped("html.query_iter")
	tracer.zone_text(ctx, selector)

	sel, sel_err := selector_compile(selector)
	if sel_err.message != "" {
		// Park the cursor at the end so iteration terminates immediately.
		return Query_Iterator{doc = doc, cursor = len(doc.nodes)}, sel_err
	}
	resolve_ids(doc, &sel)

	it = Query_Iterator {
		doc  = doc,
		sel  = sel,
		mode = mode,
	}

	// Single-simple selectors (bare tag, .class, #id) reduce to a direct
	// scan of a single SOA column — no per-candidate matcher dispatch.
	// Only Exact mode qualifies; Prefix mode needs string comparisons.
	if mode == .Exact {
		if s, single := single_simple(sel); single {
			#partial switch s.kind {
			case .Class:
				if s.id == parser.NO_NAME_ID {
					it.cursor = len(doc.nodes)
				} else {
					it.fast_kind = .Class
					it.fast_id = s.id
				}
			case .Id:
				if s.id == parser.NO_NAME_ID {
					it.cursor = len(doc.nodes)
				} else {
					it.fast_kind = .Id
					it.fast_id = s.id
				}
			}
		}
		collect_seeds(&it, sel)
		if it.fast_kind == .None && it.seed_count > 0 && all_bare_tags(sel) {
			// `a`, or a group like `h1, h2, h3`: the seed set alone decides.
			it.fast_kind = .Tag
		}
		if it.seed_count < 0 {
			// Every branch names a tag the document does not contain.
			it.cursor = len(doc.nodes)
		}
	}
	// Marks whether this query hit a fast path (1) or the general matcher (0).
	tracer.zone_value(ctx, u64(1) if it.fast_kind != .None else u64(0))
	return it, {}
}

// collect_seeds fills the iterator's candidate prefilter with the tag ids of
// every complex's rightmost compound. A complex whose rightmost compound has
// no tag makes prefiltering impossible (seed_count = 0); a complex naming an
// absent tag can never match and is simply left out. seed_count = -1 reports
// that every complex named an absent tag.
@(private = "file")
collect_seeds :: proc(it: ^Query_Iterator, sel: Selector) {
	dropped := 0
	for cx in sel.complexes {
		compound := cx.compounds[len(cx.compounds) - 1]
		id, has := compound_tag_id(compound)
		if !has {
			it.seed_count = 0
			return
		}
		if id == parser.NO_NAME_ID {
			dropped += 1
			continue
		}
		if !seed_add(it, id) {
			it.seed_count = 0
			return
		}
	}
	if it.seed_count == 0 && dropped > 0 {
		it.seed_count = -1
	}
}

// compound_tag_id returns the resolved tag id of a compound's tag simple.
@(private = "file")
compound_tag_id :: proc(c: Compound) -> (id: u32, ok: bool) {
	for s in c.simples {
		if s.kind == .Tag {
			return s.id, true
		}
	}
	return parser.NO_NAME_ID, false
}

// seed_add records a tag id, ignoring duplicates. Returns false when the
// prefilter is full.
@(private = "file")
seed_add :: proc(it: ^Query_Iterator, id: u32) -> bool {
	for i in 0 ..< it.seed_count {
		if it.seeds[i] == id {
			return true
		}
	}
	if it.seed_count == MAX_SEEDS {
		return false
	}
	it.seeds[it.seed_count] = id
	it.seed_count += 1
	return true
}

// seed_hit reports whether a name_id is in the prefilter.
@(private = "file")
seed_hit :: #force_inline proc(it: ^Query_Iterator, name_id: u32) -> bool {
	for i in 0 ..< it.seed_count {
		if it.seeds[i] == name_id {
			return true
		}
	}
	return false
}

// all_bare_tags reports whether every branch of the selector is a single
// bare tag, so matching reduces to the seed set (no matcher needed).
@(private = "file")
all_bare_tags :: proc(sel: Selector) -> bool {
	for cx in sel.complexes {
		if len(cx.compounds) != 1 || len(cx.compounds[0].simples) != 1 {
			return false
		}
		if cx.compounds[0].simples[0].kind != .Tag {
			return false
		}
	}
	return true
}

// single_simple reports whether the selector is exactly one bare simple
// (a single tag, class, or id — no compound parts, combinators, or
// grouping) and returns that simple.
@(private = "file")
single_simple :: proc(sel: Selector) -> (s: Simple, ok: bool) {
	if len(sel.complexes) != 1 {
		return
	}
	cx := sel.complexes[0]
	if len(cx.compounds) != 1 || len(cx.compounds[0].simples) != 1 {
		return
	}
	s = cx.compounds[0].simples[0]
	#partial switch s.kind {
	case .Tag, .Class, .Id:
		return s, true
	}
	return
}

// resolve_ids binds every Tag and Class simple to the document's interned
// id so exact matching is integer compares instead of string compares.
// A name absent from the document resolves to NO_NAME_ID, which no node
// carries — the simple then matches nothing.
@(private = "file")
resolve_ids :: proc(doc: ^Document, sel: ^Selector) {
	tracer.zone_scoped("html.resolve_ids")

	for &cx in sel.complexes {
		for &compound in cx.compounds {
			for &s in compound.simples {
				#partial switch s.kind {
				case .Tag:
					s.id, _ = parser.tag_id(doc, s.name)
				case .Class:
					s.id, _ = parser.class_id(doc, s.name)
				case .Id:
					s.id, _ = parser.id_name_id(doc, s.name)
				}
			}
		}
	}
}

// query_iter_next yields the next matching ref, or ok=false when exhausted.
// Exhaustion frees the iterator's compiled selector.
query_iter_next :: proc(it: ^Query_Iterator) -> (ref: Node_Ref, ok: bool) {
	n := len(it.doc.nodes)

	switch it.fast_kind {
	case .Tag:
		// Tight integer scan; a name_id match implies Element (non-elements
		// carry NO_NAME_ID, which is never a seed).
		name_ids := it.doc.nodes.name_id
		if it.seed_count == 1 {
			want := it.seeds[0]
			for it.cursor < n {
				candidate := it.cursor
				it.cursor += 1
				if name_ids[candidate] == want {
					return candidate, true
				}
			}
			query_iter_delete(it)
			return -1, false
		}
		for it.cursor < n {
			candidate := it.cursor
			it.cursor += 1
			if seed_hit(it, name_ids[candidate]) {
				return candidate, true
			}
		}
		query_iter_delete(it)
		return -1, false

	case .Class:
		// Direct scan of the class-id runs in the SOA columns. Avoids the
		// 4-level matcher dispatch (matches_selector → matches_complex →
		// matches_compound → matches_simple) per candidate.
		kinds := it.doc.nodes.kind
		class_offsets := it.doc.nodes.class_offset
		class_counts := it.doc.nodes.class_count
		class_ids := it.doc.class_ids
		for it.cursor < n {
			candidate := it.cursor
			it.cursor += 1
			if kinds[candidate] != .Element {
				continue
			}
			offset := class_offsets[candidate]
			if offset < 0 {
				continue
			}
			count := int(class_counts[candidate])
			for k in 0 ..< count {
				if class_ids[offset + k] == it.fast_id {
					return candidate, true
				}
			}
		}
		query_iter_delete(it)
		return -1, false

	case .Id:
		// Integer scan of the interned id column; NO_NAME_ID (no id
		// attribute) is never fast_id.
		id_name_ids := it.doc.nodes.id_name_id
		for it.cursor < n {
			candidate := it.cursor
			it.cursor += 1
			if id_name_ids[candidate] == it.fast_id {
				return candidate, true
			}
		}
		query_iter_delete(it)
		return -1, false

	case .None:
	}

	// General matcher, skipping candidates the prefilter rules out.
	name_ids := it.doc.nodes.name_id
	for it.cursor < n {
		candidate := it.cursor
		it.cursor += 1
		if it.seed_count > 0 && !seed_hit(it, name_ids[candidate]) {
			continue
		}
		if matches_selector(it.doc, candidate, it.sel, it.mode) {
			return candidate, true
		}
	}
	query_iter_delete(it)
	return -1, false
}

// query_iter_delete frees the iterator's compiled selector. Only needed
// when abandoning iteration before exhaustion; idempotent.
query_iter_delete :: proc(it: ^Query_Iterator) {
	selector_delete(&it.sel)
}

@(private = "file")
matches_selector :: proc(doc: ^Document, ref: Node_Ref, sel: Selector, mode: Match_Mode) -> bool {
	if node_kind(doc, ref) != .Element {
		return false
	}
	for cx in sel.complexes {
		if matches_complex(doc, ref, cx, len(cx.compounds) - 1, mode) {
			return true
		}
	}
	return false
}

// matches_complex tests `ref` against compounds[idx], then recurses leftward
// through the combinator chain.
@(private = "file")
matches_complex :: proc(
	doc: ^Document,
	ref: Node_Ref,
	cx: Complex,
	idx: int,
	mode: Match_Mode,
) -> bool {
	if !matches_compound(doc, ref, cx.compounds[idx], mode) {
		return false
	}
	if idx == 0 {
		return true
	}

	switch cx.combinators[idx - 1] {
	case .Child:
		parent := node_parent(doc, ref)
		return parent >= 0 && matches_complex(doc, parent, cx, idx - 1, mode)
	case .Descendant:
		for parent := node_parent(doc, ref); parent >= 0; parent = node_parent(doc, parent) {
			if matches_complex(doc, parent, cx, idx - 1, mode) {
				return true
			}
		}
		return false
	case .Adjacent:
		sibling := prev_element_sibling(doc, ref)
		return sibling >= 0 && matches_complex(doc, sibling, cx, idx - 1, mode)
	case .Sibling:
		for sibling := prev_element_sibling(doc, ref);
		    sibling >= 0;
		    sibling = prev_element_sibling(doc, sibling) {
			if matches_complex(doc, sibling, cx, idx - 1, mode) {
				return true
			}
		}
		return false
	}
	return false
}

@(private = "file")
matches_compound :: proc(doc: ^Document, ref: Node_Ref, c: Compound, mode: Match_Mode) -> bool {
	if node_kind(doc, ref) != .Element {
		return false
	}
	for s in c.simples {
		if !matches_simple(doc, ref, s, mode) {
			return false
		}
	}
	return true
}

@(private = "file")
matches_simple :: proc(doc: ^Document, ref: Node_Ref, s: Simple, mode: Match_Mode) -> bool {
	switch s.kind {
	case .Universal:
		// Element-ness is already checked in matches_compound.
		return true
	case .Tag:
		// Tag names compare case-insensitively (forgiving real-world HTML).
		switch mode {
		case .Exact:
			// Interned: one integer compare. NO_NAME_ID (unresolved / absent
			// tag) never equals an element's id.
			return doc.nodes.name_id[ref] == s.id
		case .Prefix:
			name := node_name(doc, ref)
			return len(name) >= len(s.name) && strings.equal_fold(name[:len(s.name)], s.name)
		}
		return false
	case .Class:
		if mode == .Exact {
			// Interned: scan the node's class-id run. NO_NAME_ID (absent
			// class) never appears in a run.
			for id in parser.node_class_ids(doc, ref) {
				if id == s.id {
					return true
				}
			}
			return false
		}
		class, has := node_attr(doc, ref, "class")
		if !has {
			return false
		}
		for field in strings.fields_iterator(&class) {
			if strings.has_prefix(field, s.name) {
				return true
			}
		}
		return false
	case .Id:
		if mode == .Exact {
			// Interned: one integer compare.
			return doc.nodes.id_name_id[ref] == s.id
		}
		id, has := node_attr(doc, ref, "id")
		return has && name_matches(id, s.name, mode)
	case .Attr_Exists:
		if mode == .Exact {
			return node_has_attr(doc, ref, s.name)
		}
		for attr in node_attrs(doc, ref) {
			if strings.has_prefix(attr.name, s.name) {
				return true
			}
		}
		return false
	case .Attr_Equals:
		if mode == .Exact {
			val, has := node_attr(doc, ref, s.name)
			return has && val == s.value
		}
		for attr in node_attrs(doc, ref) {
			if strings.has_prefix(attr.name, s.name) && strings.has_prefix(attr.value, s.value) {
				return true
			}
		}
		return false
	case .Nth_Child:
		return element_position(doc, ref) == s.nth
	case .First_Child:
		return prev_element_sibling(doc, ref) < 0
	case .Last_Child:
		return next_element_sibling(doc, ref) < 0
	}
	return false
}

// name_matches compares a document name against a selector name
// (case-sensitive, as CSS classes and ids are).
@(private = "file")
name_matches :: proc(have: string, want: string, mode: Match_Mode) -> bool {
	switch mode {
	case .Exact:
		return have == want
	case .Prefix:
		return strings.has_prefix(have, want)
	}
	return false
}

// prev_element_sibling returns the nearest preceding Element sibling,
// skipping text/comment nodes; -1 if none.
@(private = "file")
prev_element_sibling :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	sibling := node_prev_sibling(doc, ref)
	for sibling >= 0 && node_kind(doc, sibling) != .Element {
		sibling = node_prev_sibling(doc, sibling)
	}
	return sibling
}

// next_element_sibling returns the nearest following Element sibling,
// skipping text/comment nodes; -1 if none.
@(private = "file")
next_element_sibling :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	sibling := node_next_sibling(doc, ref)
	for sibling >= 0 && node_kind(doc, sibling) != .Element {
		sibling = node_next_sibling(doc, sibling)
	}
	return sibling
}

// element_position returns the 1-based position of `ref` among its Element
// siblings (CSS :nth-child counts elements only).
@(private = "file")
element_position :: proc(doc: ^Document, ref: Node_Ref) -> int {
	pos := 1
	for sibling := prev_element_sibling(doc, ref);
	    sibling >= 0;
	    sibling = prev_element_sibling(doc, sibling) {
		pos += 1
	}
	return pos
}
