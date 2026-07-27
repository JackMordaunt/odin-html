package parser

/*
	The parser builds an immutable, DOD-stored document tree from a token
	stream produced by the tokenizer.

	Nodes are appended to a #soa[dynamic]Node arena and attributes to a flat
	[dynamic]Attribute array. On return the arenas are frozen to slices.

	The algorithm is recursive descent. It is forgiving: malformed input
	produces a best-effort tree rather than an error.

	Spec-awareness is limited to what improves real-world results:
	  - void elements (br, img, ...) are treated as self-closing
	  - comments become Comment nodes
	  - raw-text content-model switching (script, style, textarea, title)
	    is handled by the tokenizer, which emits Character tokens for the
	    raw body; the parser treats them like any other text
*/

import "../tokenizer"
import "../tracer"
import "base:runtime"
import "core:mem/virtual"
import "core:strings"
import "core:time"

@(private = "file")
timer_start :: #force_inline proc() -> (t: time.Tick) {
	when tracer.TRACY_ENABLE {
		t = time.tick_now()
	}
	return
}

@(private = "file")
timer_add :: #force_inline proc(acc: ^i64, start: time.Tick) {
	when tracer.TRACY_ENABLE {
		acc^ += i64(time.tick_since(start))
	}
}

@(private = "file")
timer_elapsed :: #force_inline proc(start: time.Tick) -> (ns: i64) {
	when tracer.TRACY_ENABLE {
		ns = i64(time.tick_since(start))
	}
	return
}

// parse tokenizes and parses `text` into an immutable Document.
//
// Every allocation that outlives the call comes from an arena owned by the
// returned Document; `allocator` only provides the box holding that arena.
// document_delete releases the whole arena in one call, so nothing the
// Document points at is individually freed (or individually tracked).
parse :: proc(text: string, allocator := context.allocator) -> Document {
	ctx := tracer.zone_scoped("parser.parse")
	parse_start := timer_start()

	arena := new(virtual.Arena, allocator)
	_ = virtual.arena_init_growing(arena)
	arena_alloc := virtual.arena_allocator(arena)

	b: Builder
	b.allocator = arena_alloc

	n := len(text)
	est_nodes := max(n / 30, 64)
	est_attrs := max(n / 35, 16)
	est_class_ids := max(n / 42, 32)
	// The AoS builder array is scratch: it is transposed into the arena at
	// freeze time and then dropped, so it must not come from the arena (an
	// arena never reclaims it, which would inflate the Document by ~50%).
	b.nodes = make([dynamic]Node, 0, est_nodes, context.allocator)
	b.attrs = make([dynamic]Attribute, 0, est_attrs, arena_alloc)
	b.names = make([dynamic]string, 0, 32, arena_alloc)
	b.class_ids = make([dynamic]u32, 0, est_class_ids, arena_alloc)
	b.class_names = make([dynamic]string, 0, 32, arena_alloc)
	b.id_names = make([dynamic]string, 0, 32, arena_alloc)
	b.source = strings.clone(text, arena_alloc) or_else ""
	b.pending_node = -1
	b.unwind_to = -1
	defer delete(b.tag_ids)
	defer delete(b.class_map)
	defer delete(b.id_map)
	defer delete(b.pending_text)
	defer delete(b.name_void)
	defer delete(b.open_names)

	l: tokenizer.Tokenizer
	l.source = b.source
	l.state = .Data

	parse_document(&b, &l)
	flush_pending_text(&b)
	defer tokenizer.tokenizer_delete(&l)

	soa_nodes := make(#soa[dynamic]Node, len(b.nodes), arena_alloc)
	for i in 0 ..< len(b.nodes) {
		soa_nodes[i] = b.nodes[i]
	}
	delete(b.nodes)

	doc: Document
	doc.arena = arena
	doc.arena_allocator = allocator
	doc.source = b.source
	doc.nodes = soa_nodes[:]
	doc.attrs = b.attrs[:]
	doc.names = b.names[:]
	doc.class_ids = b.class_ids[:]
	doc.class_names = b.class_names[:]
	doc.id_names = b.id_names[:]
	doc.preamble = b.preamble
	tracer.zone_value(ctx, u64(len(doc.nodes)))

	total_ns := timer_elapsed(parse_start)
	other_ns := total_ns - b.alloc_ns - b.attrs_ns - b.raw_text_ns
	tracer.plot_int("parse.alloc_ns", b.alloc_ns)
	tracer.plot_int("parse.attrs_ns", b.attrs_ns)
	tracer.plot_int("parse.raw_text_ns", b.raw_text_ns)
	tracer.plot_int("parse.other_ns (lexing + recursion)", other_ns)

	return doc
}

// is_void_element reports whether `name` is an HTML void element:
// never has children or a close tag, even without a trailing slash.
is_void_element :: proc(name: string) -> bool {
	switch name {
	case "area",
	     "base",
	     "br",
	     "col",
	     "embed",
	     "hr",
	     "img",
	     "input",
	     "link",
	     "meta",
	     "param",
	     "source",
	     "track",
	     "wbr":
		return true
	}
	return false
}


@(private = "file")
Builder :: struct {
	nodes:       [dynamic]Node, // AoS during build; transposed to #soa[] at freeze
	attrs:       [dynamic]Attribute,
	names:       [dynamic]string, // interned lowercase tag names; becomes Document.names
	name_void:   [dynamic]bool, // parallel to names: is this tag a void element?
	tag_ids:     map[string]u32, // canonical name -> id; parse-time only
	class_ids:   [dynamic]u32, // flat runs of class ids; becomes Document.class_ids
	class_names: [dynamic]string, // interned class names (slices source); becomes Document.class_names
	class_map:   map[string]u32, // class name -> id; parse-time only
	// Open elements, innermost last, as interned tag ids. An end tag closes
	// through to the nearest matching entry; one that matches nothing open is
	// ignored. The synthetic root is deliberately absent, so a stray (or
	// second) </html> cannot close it and drop the rest of the input.
	open_names:  [dynamic]u32,
	// Index in open_names of the element an end tag is closing, while the
	// recursion unwinds to it; -1 when not unwinding.
	unwind_to:   int,
	id_names:    [dynamic]string, // interned id-attribute values; becomes Document.id_names
	id_map:      map[string]u32, // id value -> id; parse-time only
	source:      string,
	preamble:    string,
	allocator:   runtime.Allocator,
	// Adjacent-text accumulation: consecutive Character tokens coalesce into
	// one Text node. The first run is stored directly on the node; a second
	// run promotes the text into `pending_text`, which grows amortized and is
	// materialized back onto the node by flush_pending_text. Concatenating
	// per run would be O(n^2) on inputs full of stray '<' bytes.
	pending_text: [dynamic]byte,
	pending_node: Node_Ref, // node whose text lives in pending_text; -1 = none
	alloc_ns:    i64, // alloc_node: node append + sibling/parent wiring + tag interning
	attrs_ns:    i64, // set_attrs_from_token: attribute copy + class interning
	raw_text_ns: i64, // (unused; raw-text scanning now lives in the tokenizer)
}

// intern_tag returns the id for a tag name, case-normalized to lowercase.
// <DIV> and <div> intern to the same id.
@(private = "file")
intern_tag :: proc(b: ^Builder, name: string) -> u32 {
	// Lowercase into a stack buffer for the lookup key. Tag names longer
	// than the buffer (absurd) skip normalization.
	buf: [64]byte
	key := name
	if len(name) <= len(buf) {
		changed := false
		for i in 0 ..< len(name) {
			c := name[i]
			if 'A' <= c && c <= 'Z' {
				c += 32
				changed = true
			}
			buf[i] = c
		}
		if changed {
			key = string(buf[:len(name)])
		}
	}

	if id, ok := b.tag_ids[key]; ok {
		return id
	}

	owned := strings.clone(key, b.allocator) or_else ""
	id := u32(len(b.names))
	append(&b.names, owned)
	// Void-ness is a property of the name, so the string switch runs once
	// per distinct tag instead of once per element.
	append(&b.name_void, is_void_element(owned))
	b.tag_ids[owned] = id
	return id
}

// alloc_node appends a node and returns its index, then wires parent links.
// `name` is the raw tag name for Element nodes; it is interned and only its
// id is stored (node_name resolves it back through Document.names).
@(private = "file")
alloc_node :: proc(b: ^Builder, n: Node, parent: Node_Ref, name := "") -> Node_Ref {
	alloc_start := timer_start()
	defer timer_add(&b.alloc_ns, alloc_start)

	node := n
	node.name_id = NO_NAME_ID
	if node.kind == .Element {
		node.name_id = intern_tag(b, name)
	}
	node.parent = parent
	node.first_child = -1
	node.last_child = -1
	node.next_sibling = -1
	node.prev_sibling = -1
	node.attrs_offset = -1
	node.class_offset = -1
	node.id_name_id = NO_NAME_ID
	append(&b.nodes, node)
	idx := len(b.nodes) - 1

	// Wire sibling / child links on the parent.
	if parent >= 0 {
		if b.nodes[parent].first_child == -1 {
			b.nodes[parent].first_child = idx
		} else {
			prev := b.nodes[parent].last_child
			b.nodes[prev].next_sibling = idx
			b.nodes[idx].prev_sibling = prev
		}
		b.nodes[parent].last_child = idx
		b.nodes[parent].child_count += 1
	}
	return idx
}

// parse_document creates the root html node and parses its children.
// Leading Doctype and Character tokens (whitespace/text before the first
// tag) are consumed as the document preamble.
@(private = "file")
parse_document :: proc(b: ^Builder, l: ^tokenizer.Tokenizer) {
	first, has_first := parse_preamble(b, l)

	// Root is always <html>.
	root_idx := alloc_node(b, Node{kind = .Element}, -1, "html")

	if !has_first {
		return
	}

	// If the first structural token is an explicit <html>, consume it as
	// the root so we don't nest it under the synthetic root.
	if first.kind == .Start_Tag && first.name == "html" {
		if len(first.attrs) > 0 {
			set_attrs_from_token(b, root_idx, first.attrs)
		}
		if first.self_closing {
			return
		}
		parse_children(b, l, root_idx)
		return
	}

	// Otherwise, treat the first token as the first child of the synthetic
	// root and continue parsing siblings.
	if dispatch_token(b, l, root_idx, &first) {
		return
	}
	parse_children(b, l, root_idx)
}

// parse_preamble consumes any leading Doctype and Character tokens before
// the first structural token (Start_Tag, End_Tag, or Comment). It records
// the last such token's text/name as the document preamble and returns the
// first structural token (or ok=false at EOF).
@(private = "file")
parse_preamble :: proc(b: ^Builder, l: ^tokenizer.Tokenizer) -> (tok: tokenizer.Token, ok: bool) {
	for {
		token, got := tokenizer.next(l)
		if !got {
			return {}, false
		}
		switch token.kind {
		case .Character:
			b.preamble = keep(b, token.text, token.text_is_source)
			continue
		case .Doctype:
			b.preamble = strings.clone(token.name, b.allocator) or_else ""
			continue
		case .Start_Tag, .End_Tag, .Comment, .EOF:
			return token, true
		}
	}
}

// set_attrs_from_token copies the attributes carried by a Start_Tag token
// into the builder's attribute arena and wires them onto the node. The
// tokenizer already deduplicates attributes (first occurrence wins), so no
// duplicate check is needed here.
@(private = "file")
set_attrs_from_token :: proc(b: ^Builder, node_idx: Node_Ref, attrs: []tokenizer.Attribute) {
	attrs_start_time := timer_start()
	defer timer_add(&b.attrs_ns, attrs_start_time)

	attrs_start := Attribute_Ref(len(b.attrs))
	for i in 0 ..< len(attrs) {
		append(
			&b.attrs,
			Attribute {
				name = keep(b, attrs[i].name, attrs[i].name_is_source),
				value = keep(b, attrs[i].value, attrs[i].value_is_source),
			},
		)
	}
	set_attrs(b, node_idx, attrs_start)
}

// set_attrs records the attribute offset/count on the node and interns the
// node's class list.
@(private = "file")
set_attrs :: proc(b: ^Builder, parent_idx: Node_Ref, attrs_start: Attribute_Ref) {
	count := len(b.attrs) - attrs_start
	if count > 0 {
		b.nodes[parent_idx].attrs_offset = attrs_start
		b.nodes[parent_idx].attrs_count = u16(count)
	}
	for k in attrs_start ..< len(b.attrs) {
		switch b.attrs[k].name {
		case "class":
			intern_classes(b, parent_idx, b.attrs[k].value)
		case "id":
			// Interned like classes, so `#foo` is an integer column scan
			// instead of a string compare against every element's attributes.
			b.nodes[parent_idx].id_name_id = intern_id(b, b.attrs[k].value)
		}
	}
}

// next_class_field yields the next whitespace-delimited field of `rest`,
// advancing it. Splits on the ASCII whitespace the HTML spec uses; unlike
// strings.fields_iterator it does not UTF-8 decode, which showed up as
// ~3.5% of parse time in the profile.
@(private = "file")
next_class_field :: proc(rest: ^string) -> (field: string, ok: bool) {
	s := rest^
	i := 0
	for i < len(s) && is_class_space(s[i]) {
		i += 1
	}
	start := i
	for i < len(s) && !is_class_space(s[i]) {
		i += 1
	}
	if i == start {
		rest^ = ""
		return "", false
	}
	rest^ = s[i:]
	return s[start:i], true
}

@(private = "file")
is_class_space :: #force_inline proc(c: byte) -> bool {
	switch c {
	case ' ', '\t', '\n', '\f', '\r':
		return true
	}
	return false
}

// intern_id returns the interned id for an id-attribute value.
@(private = "file")
intern_id :: proc(b: ^Builder, value: string) -> u32 {
	if id, ok := b.id_map[value]; ok {
		return id
	}
	id := u32(len(b.id_names))
	append(&b.id_names, value)
	b.id_map[value] = id
	return id
}

// intern_classes splits a class attribute value on whitespace and records
// the run of interned ids on the node. Class names are case-sensitive and
// stored as slices of the attribute value string — no copies.
@(private = "file")
intern_classes :: proc(b: ^Builder, node_idx: Node_Ref, value: string) {
	start := len(b.class_ids)
	rest := value
	for field in next_class_field(&rest) {
		id, ok := b.class_map[field]
		if !ok {
			id = u32(len(b.class_names))
			append(&b.class_names, field)
			b.class_map[field] = id
		}
		append(&b.class_ids, id)
	}
	count := len(b.class_ids) - start
	if count > 0 {
		b.nodes[node_idx].class_offset = start
		b.nodes[node_idx].class_count = u16(count)
	}
}

// dispatch_token processes a single token as a child of `parent_idx`.
// Returns true if the token closes the current scope (an End_Tag), which
// signals parse_children to return.
//
// Tokens own nothing and their buffers are reused by the following token,
// so every string kept here is either a slice of the Document's own source
// copy (zero copy) or a clone into the arena — see `keep`.
@(private = "file")
dispatch_token :: proc(
	b: ^Builder,
	l: ^tokenizer.Tokenizer,
	parent_idx: Node_Ref,
	token: ^tokenizer.Token,
) -> (stop: bool) {
	switch token.kind {
	case .Character:
		if len(token.text) == 0 {
			return false
		}
		append_text(b, parent_idx, token.text, token.text_is_source)
	case .Start_Tag:
		elem_idx := alloc_node(b, Node{kind = .Element}, parent_idx, token.name)
		if len(token.attrs) > 0 {
			set_attrs_from_token(b, elem_idx, token.attrs)
		}
		// Void elements and self-closing tags have no children.
		if b.name_void[b.nodes[elem_idx].name_id] || token.self_closing {
			return false
		}
		// Content-model switching (RCDATA/RAWTEXT/Script_Data) is handled
		// by the tokenizer; the parser just continues parsing children.
		depth := len(b.open_names)
		append(&b.open_names, b.nodes[elem_idx].name_id)
		parse_children(b, l, elem_idx)
		pop(&b.open_names)
		if b.unwind_to >= 0 {
			if b.unwind_to < depth {
				// An ancestor is being closed: keep unwinding.
				return true
			}
			// This element was the one being closed.
			b.unwind_to = -1
		}
	case .End_Tag:
		return close_element(b, token.name)
	case .Comment:
		alloc_node(
			b,
			Node{kind = .Comment, text = keep(b, token.text, token.text_is_source)},
			parent_idx,
		)
	case .Doctype:
		text := strings.clone(token.name, b.allocator) or_else ""
		alloc_node(b, Node{kind = .Doctype, text = text}, parent_idx)
	case .EOF:
		return true
	}
	return false
}

// close_element handles an end tag. If `name` names an open element, the
// nearest one is selected and the recursion unwinds to it, closing every
// element inside it on the way (`<b><i>x</b>` closes both). If nothing open
// matches, the tag is a parse error and is ignored — popping a level anyway
// would eventually pop the root and silently discard the rest of the
// document.
@(private = "file")
close_element :: proc(b: ^Builder, name: string) -> (stop: bool) {
	id, known := b.tag_ids[name]
	if !known {
		return false
	}
	for i := len(b.open_names) - 1; i >= 0; i -= 1 {
		if b.open_names[i] == id {
			b.unwind_to = i
			return true
		}
	}
	return false
}

// parse_children parses nodes into `parent_idx` until EOF or an end tag that
// closes this scope (see close_element). Raw-text end tags need no special
// handling here: the tokenizer's content-model switching only emits them for
// the element that opened the raw-text mode.
@(private = "file")
parse_children :: proc(b: ^Builder, l: ^tokenizer.Tokenizer, parent_idx: Node_Ref) {
	for {
		token, ok := tokenizer.next(l)
		if !ok {
			break
		}
		stop := dispatch_token(b, l, parent_idx, &token)
		if stop {
			return
		}
	}
}

// keep returns a string the Document can hold onto: token text that slices
// the source needs no copy (the Document owns that source), anything else is
// cloned into the arena.
@(private = "file")
keep :: proc(b: ^Builder, text: string, is_source: bool) -> string {
	if is_source {
		return text
	}
	return strings.clone(text, b.allocator) or_else ""
}

// append_text adds a Character run to `parent_idx`, coalescing with the
// preceding Text node when there is one.
//
// The first run of a node is stored directly on the node (one clone, the
// common case). A second run promotes the node's text into `pending_text`
// and appends there; further runs are plain appends. flush_pending_text
// materializes the buffer back onto the node.
@(private = "file")
append_text :: proc(b: ^Builder, parent_idx: Node_Ref, text: string, is_source: bool) {
	last := b.nodes[parent_idx].last_child
	if last >= 0 && b.nodes[last].kind == .Text {
		if b.pending_node != last {
			// Second run for this node: promote the first run into the buffer.
			flush_pending_text(b)
			clear(&b.pending_text)
			append(&b.pending_text, b.nodes[last].text)
			b.nodes[last].text = ""
			b.pending_node = last
		}
		append(&b.pending_text, text)
		return
	}
	flush_pending_text(b)
	alloc_node(b, Node{kind = .Text, text = keep(b, text, is_source)}, parent_idx)
}

// flush_pending_text materializes the accumulated multi-run text back onto
// its node as a single owned string. Idempotent.
@(private = "file")
flush_pending_text :: proc(b: ^Builder) {
	if b.pending_node < 0 {
		return
	}
	b.nodes[b.pending_node].text =
		strings.clone(string(b.pending_text[:]), b.allocator) or_else ""
	b.pending_node = -1
	clear(&b.pending_text)
}
