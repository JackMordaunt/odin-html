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
parse :: proc(text: string, allocator := context.allocator) -> Document {
	ctx := tracer.zone_scoped("parser.parse")
	parse_start := timer_start()

	b: Builder
	b.allocator = allocator

	n := len(text)
	est_nodes := max(n / 30, 64)
	est_attrs := max(n / 35, 16)
	est_class_ids := max(n / 42, 32)
	b.nodes = make([dynamic]Node, 0, est_nodes, allocator)
	b.attrs = make([dynamic]Attribute, 0, est_attrs, allocator)
	b.names = make([dynamic]string, 0, 32, allocator)
	b.class_ids = make([dynamic]u32, 0, est_class_ids, allocator)
	b.class_names = make([dynamic]string, 0, 32, allocator)
	b.source = strings.clone(text, allocator) or_else ""
	defer delete(b.tag_ids)
	defer delete(b.class_map)

	l: tokenizer.Tokenizer
	l.source = b.source
	l.state = .Data

	parse_document(&b, &l)
	defer tokenizer.tokenizer_delete(&l)

	freeze_start := timer_start()
	soa_nodes := make(#soa[dynamic]Node, len(b.nodes), allocator)
	for i in 0 ..< len(b.nodes) {
		soa_nodes[i] = b.nodes[i]
	}
	delete(b.nodes)
	timer_add(&b.freeze_ns, freeze_start)

	doc: Document
	doc.source = b.source
	doc.nodes = soa_nodes[:]
	doc.attrs = b.attrs[:]
	doc.names = b.names[:]
	doc.class_ids = b.class_ids[:]
	doc.class_names = b.class_names[:]
	doc.preamble = b.preamble
	tracer.zone_value(ctx, u64(len(doc.nodes)))

	total_ns := timer_elapsed(parse_start)
	other_ns := total_ns - b.alloc_ns - b.attrs_ns - b.raw_text_ns - b.freeze_ns
	tracer.plot_int("parse.alloc_ns", b.alloc_ns)
	tracer.plot_int("parse.attrs_ns", b.attrs_ns)
	tracer.plot_int("parse.raw_text_ns", b.raw_text_ns)
	tracer.plot_int("parse.freeze_ns", b.freeze_ns)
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
	tag_ids:     map[string]u32, // canonical name -> id; parse-time only
	class_ids:   [dynamic]u32, // flat runs of class ids; becomes Document.class_ids
	class_names: [dynamic]string, // interned class names (slices source); becomes Document.class_names
	class_map:   map[string]u32, // class name -> id; parse-time only
	source:      string,
	preamble:    string,
	allocator:   runtime.Allocator,
	alloc_ns:    i64, // alloc_node: node append + sibling/parent wiring + tag interning
	attrs_ns:    i64, // set_attrs_from_token: attribute copy + class interning
	raw_text_ns: i64, // (unused; raw-text scanning now lives in the tokenizer)
	freeze_ns:   i64, // transpose AoS builder -> #soa[] for the final Document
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
	b.tag_ids[owned] = id
	return id
}

// alloc_node appends a node and returns its index, then wires parent links.
@(private = "file")
alloc_node :: proc(b: ^Builder, n: Node, parent: Node_Ref) -> Node_Ref {
	alloc_start := timer_start()
	defer timer_add(&b.alloc_ns, alloc_start)

	node := n
	if node.kind == .Element {
		node.name_id = intern_tag(b, node.name)
		// Share the interned name (owned by doc.names) instead of the
		// token's clone; document_delete frees doc.names entries.
		node.name = b.names[node.name_id]
	} else {
		node.name_id = NO_NAME_ID
		node.name = ""
	}
	node.parent = parent
	node.first_child = -1
	node.last_child = -1
	node.next_sibling = -1
	node.prev_sibling = -1
	node.attrs_offset = -1
	node.class_offset = -1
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
	root_idx := alloc_node(b, Node{kind = .Element, name = "html"}, -1)

	if !has_first {
		return
	}
	defer tokenizer.token_delete(&first)

	// If the first structural token is an explicit <html>, consume it as
	// the root so we don't nest it under the synthetic root.
	if first.kind == .Start_Tag && first.name == "html" {
		if len(first.attrs) > 0 {
			set_attrs_from_token(b, root_idx, first.attrs)
		}
		if is_void_element("html") || first.self_closing {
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
			b.preamble = strings.clone(token.text, b.allocator) or_else ""
			tokenizer.token_delete(&token)
			continue
		case .Doctype:
			b.preamble = strings.clone(token.name, b.allocator) or_else ""
			tokenizer.token_delete(&token)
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
		name := strings.clone(attrs[i].name, b.allocator) or_else ""
		value := strings.clone(attrs[i].value, b.allocator) or_else ""
		append(&b.attrs, Attribute{name = name, value = value})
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
		if b.attrs[k].name == "class" {
			intern_classes(b, parent_idx, b.attrs[k].value)
			break
		}
	}
}

// intern_classes splits a class attribute value on whitespace and records
// the run of interned ids on the node. Class names are case-sensitive and
// stored as slices of the attribute value string — no copies.
@(private = "file")
intern_classes :: proc(b: ^Builder, node_idx: Node_Ref, value: string) {
	start := len(b.class_ids)
	rest := value
	for field in strings.fields_iterator(&rest) {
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
// Takes a pointer so it can nullify fields whose ownership transfers to
// the Document (Start_Tag name/attrs), preventing token_delete from
// double-freeing them. Character/Comment/Doctype text is always cloned
// into the builder's allocator so token_delete can unconditionally free
// the token's copy.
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
		// Clone the text: it may be a source slice (zero-copy, freed by
		// document_delete via doc.source) or an owned clone (freed by
		// token_delete). Either way, the Document needs its own copy so
		// that document_delete can unconditionally free Node.text.
		text := strings.clone(token.text, b.allocator) or_else ""
		// Merge consecutive Character tokens into the last text node so
		// that adjacent text runs (e.g. "a" + "<" + "b") coalesce into a
		// single Text node.
		last := b.nodes[parent_idx].last_child
		if last >= 0 && b.nodes[last].kind == .Text {
			b.nodes[last].text = concat_text(b, b.nodes[last].text, text)
		} else {
			alloc_node(b, Node{kind = .Text, text = text}, parent_idx)
		}
	case .Start_Tag:
		name := token.name
		token.name = "" // ownership stays with the token; alloc_node uses interned name
		elem_idx := alloc_node(b, Node{kind = .Element, name = name}, parent_idx)
		if len(token.attrs) > 0 {
			set_attrs_from_token(b, elem_idx, token.attrs)
		}
		// Void elements and self-closing tags have no children.
		if is_void_element(name) || token.self_closing {
			return false
		}
		// Content-model switching (RCDATA/RAWTEXT/Script_Data) is handled
		// by the tokenizer; the parser just continues parsing children.
		parse_children(b, l, elem_idx)
	case .End_Tag:
		// Close tag — close the current scope.
		return true
	case .Comment:
		text := strings.clone(token.text, b.allocator) or_else ""
		alloc_node(b, Node{kind = .Comment, text = text}, parent_idx)
	case .Doctype:
		text := strings.clone(token.name, b.allocator) or_else ""
		alloc_node(b, Node{kind = .Doctype, text = text}, parent_idx)
	case .EOF:
		return true
	}
	return false
}

// parse_children parses nodes into `parent_idx` until EOF or an End_Tag.
// The End_Tag closes this scope (dispatch_token returns true); the tag
// name is not matched against the opener — the tokenizer's content-model
// switching ensures raw-text end tags are emitted at the right time, and
// for normal elements any close tag simply pops one level.
@(private = "file")
parse_children :: proc(b: ^Builder, l: ^tokenizer.Tokenizer, parent_idx: Node_Ref) {
	for {
		token, ok := tokenizer.next(l)
		if !ok {
			break
		}
		stop := dispatch_token(b, l, parent_idx, &token)
		tokenizer.token_delete(&token)
		if stop {
			return
		}
	}
}

// concat_text allocates a new string holding the concatenation of `a` and
// `c`, then frees both inputs (they are owned clones allocated by
// b.allocator). Used to merge adjacent Character tokens into a single Text
// node; the result is owned by the builder's allocator.
@(private = "file")
concat_text :: proc(b: ^Builder, a: string, c: string) -> string {
	parts := [2]string{a, c}
	result := strings.concatenate(parts[:], b.allocator) or_else ""
	delete(a)
	delete(c)
	return result
}
