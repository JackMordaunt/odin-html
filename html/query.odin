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
// when done. A selector that fails to parse matches nothing (nil), as does
// a selector with no matches.
query :: proc(
	doc: ^Document,
	selector: string,
	mode := Match_Mode.Exact,
	allocator := context.allocator,
) -> []Node_Ref {
	it, ok := query_iter(doc, selector, mode)
	if !ok {
		return nil
	}
	defer query_iter_delete(&it)

	out := make([dynamic]Node_Ref, 0, 16, allocator)
	for ref in query_iter_next(&it) {
		append(&out, ref)
	}

	if len(out) == 0 {
		delete(out)
		return nil
	}
	return out[:]
}

// first returns the first element matching the CSS selector in document
// order, or ok=false if nothing matches (or the selector fails to parse).
first :: proc(
	doc: ^Document,
	selector: string,
	mode := Match_Mode.Exact,
) -> (ref: Node_Ref, ok: bool) {
	it, it_ok := query_iter(doc, selector, mode)
	if !it_ok {
		return -1, false
	}
	defer query_iter_delete(&it)
	return query_iter_next(&it)
}

// Query_Iterator yields matching element refs lazily in document order.
// It owns a compiled selector: the allocation is released automatically
// when the iterator is exhausted; call query_iter_delete if you abandon
// iteration early (safe to call unconditionally — it is idempotent).
Query_Iterator :: struct {
	doc:      ^Document,
	sel:      Selector,
	mode:     Match_Mode,
	cursor:   Node_Ref, // next candidate to test
	fast_tag: bool, // selector is a single bare tag: scan name_id directly
	fast_id:  u32,
}

// query_iter compiles the CSS selector and returns a lazy iterator over
// matches. Step it with `next` (or query_iter_next). ok=false reports a
// selector that failed to parse; the iterator then yields nothing.
query_iter :: proc(
	doc: ^Document,
	selector: string,
	mode := Match_Mode.Exact,
) -> (it: Query_Iterator, ok: bool) {
	sel, sel_ok := selector_compile(selector)
	if !sel_ok {
		// Park the cursor at the end so iteration terminates immediately.
		return Query_Iterator{doc = doc, cursor = len(doc.nodes)}, false
	}
	resolve_ids(doc, &sel)

	it = Query_Iterator {
		doc  = doc,
		sel  = sel,
		mode = mode,
	}

	// Bare tag selectors ("li") reduce to an integer scan of the name_id
	// column — no per-candidate matcher dispatch.
	if mode == .Exact {
		if id, single := single_tag_selector(sel); single {
			if id == parser.NO_NAME_ID {
				// Tag absent from the document: nothing can match.
				it.cursor = len(doc.nodes)
			} else {
				it.fast_tag = true
				it.fast_id = id
			}
		}
	}
	return it, true
}

// single_tag_selector reports whether the selector is exactly one bare tag
// simple ("li" — no compound parts, combinators, or grouping) and returns
// its resolved id.
@(private = "file")
single_tag_selector :: proc(sel: Selector) -> (id: u32, ok: bool) {
	if len(sel.complexes) != 1 {
		return
	}
	cx := sel.complexes[0]
	if len(cx.compounds) != 1 || len(cx.compounds[0].simples) != 1 {
		return
	}
	s := cx.compounds[0].simples[0]
	if s.kind != .Tag {
		return
	}
	return s.id, true
}

// resolve_ids binds every Tag and Class simple to the document's interned
// id so exact matching is integer compares instead of string compares.
// A name absent from the document resolves to NO_NAME_ID, which no node
// carries — the simple then matches nothing.
@(private = "file")
resolve_ids :: proc(doc: ^Document, sel: ^Selector) {
	for &cx in sel.complexes {
		for &compound in cx.compounds {
			for &s in compound.simples {
				#partial switch s.kind {
				case .Tag:
					s.id, _ = parser.tag_id(doc, s.name)
				case .Class:
					s.id, _ = parser.class_id(doc, s.name)
				}
			}
		}
	}
}

// query_iter_next yields the next matching ref, or ok=false when exhausted.
// Exhaustion frees the iterator's compiled selector.
query_iter_next :: proc(it: ^Query_Iterator) -> (ref: Node_Ref, ok: bool) {
	n := len(it.doc.nodes)

	if it.fast_tag {
		// Tight integer scan; a name_id match implies Element (non-elements
		// carry NO_NAME_ID, which fast_id never is).
		name_ids := it.doc.nodes.name_id
		for it.cursor < n {
			candidate := it.cursor
			it.cursor += 1
			if name_ids[candidate] == it.fast_id {
				return candidate, true
			}
		}
		query_iter_delete(it)
		return -1, false
	}

	for it.cursor < n {
		candidate := it.cursor
		it.cursor += 1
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
