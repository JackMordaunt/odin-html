package parser

/*
	The parser builds an immutable, DOD-stored document tree from the token
	stream produced by the tokenizer, following the HTML tree construction
	algorithm (HTML §13.2.6): an insertion-mode state machine over a stack of
	open elements and a list of active formatting elements.

	This file holds the parser entry points, the Builder and its storage, and
	the node-level operations the algorithm is built from (§13.2.6.1 and
	§13.2.4). tree_builder.odin holds the insertion modes themselves.

	Nodes are appended to an AoS scratch array during the build and transposed
	into a #soa arena on return. Index 0 is always the Document node.
*/

import "../tokenizer"
import "../tracer"
import "base:runtime"
import "core:mem/virtual"
import "core:strings"

// Parse_Options selects the parser's configuration flags.
Parse_Options :: struct {
	// spec: 13.2.3.2 — out-of-band inputs to encoding sniffing, used by
	// parse_bytes only (parse takes a string, so its confidence is
	// irrelevant).
	sniff:              Sniff_Options,
	// spec: 13.2.2 — record parse errors in Document.errors. Off by default;
	// a parser is not required to report them, a conformance checker is.
	record_errors:      bool,
	// spec: 13.2.6 — the scripting flag. Off by default: without a script
	// engine <noscript> content is parsed as markup, as browsers with
	// scripting disabled do.
	scripting:          bool,
	// spec: 13.4 — when non-empty, parse an HTML fragment with a context
	// element of this name (and namespace) instead of a whole document. The
	// result's Document node holds the fragment's nodes as children.
	fragment_context:   string,
	fragment_namespace: Namespace,
}

// parse_bytes runs the encoding sniffing algorithm (spec 13.2.3.2) over
// `source`, decodes it to UTF-8 (Encoding Standard), and parses it. A
// <meta charset> met while parsing with a tentative encoding that names a
// different encoding restarts the parse with that encoding (spec 13.2.3.4
// "change the encoding"). The caller owns `source`; decode buffers are
// freed here. Document.encoding records the encoding finally used.
parse_bytes :: proc(source: []byte, allocator := context.allocator, options := Parse_Options{}) -> Document {
	enc, confidence := sniff_encoding(source, options.sniff)
	for {
		decoded, owned := decode(source, enc, allocator)
		doc := parse_decoded(string(decoded), enc, confidence, allocator, options)
		if owned {
			delete(decoded, allocator)
		}
		if restart, again := doc.restart_encoding.?; again {
			// spec: 13.2.3.4 step 6 — re-parse from memory with the new
			// encoding and confidence certain.
			document_delete(&doc)
			enc, confidence = restart, .Certain
			continue
		}
		return doc
	}
}

// parse_decoded is parse with the byte stream's encoding state attached,
// so the tree builder can act on a <meta charset> (spec 13.2.6.4.4).
@(private = "file")
parse_decoded :: proc(
	text: string,
	enc: Encoding,
	confidence: Confidence,
	allocator: runtime.Allocator,
	options: Parse_Options,
) -> Document {
	return parse_impl(text, allocator, options, enc, confidence)
}

// parse tokenizes and parses `text` into an immutable Document.
//
// Every allocation that outlives the call comes from an arena owned by the
// returned Document; `allocator` only provides the box holding that arena.
// document_delete releases the whole arena in one call.
parse :: proc(text: string, allocator := context.allocator, options := Parse_Options{}) -> Document {
	return parse_impl(text, allocator, options, .UTF_8, .Irrelevant)
}

@(private = "file")
parse_impl :: proc(
	text: string,
	allocator: runtime.Allocator,
	options: Parse_Options,
	enc: Encoding,
	confidence: Confidence,
) -> Document {
	ctx := tracer.zone_scoped("parser.parse")

	arena := new(virtual.Arena, allocator)
	_ = virtual.arena_init_growing(arena)
	arena_alloc := virtual.arena_allocator(arena)

	b: Builder
	b.allocator = arena_alloc
	b.scripting = options.scripting
	b.encoding = enc
	b.confidence = confidence
	b.record_errors = options.record_errors
	defer delete(b.errors)

	n := len(text)
	est_nodes := max(n / 30, 64)
	est_attrs := max(n / 35, 16)
	est_class_ids := max(n / 42, 32)
	// The AoS builder array is scratch: it is transposed into the arena at
	// freeze time and then dropped, so it must not come from the arena (an
	// arena never reclaims it, which would inflate the Document by ~50%).
	b.nodes = make([dynamic]Node, 0, est_nodes, context.allocator)
	b.attrs = make([dynamic]Attribute, 0, est_attrs, arena_alloc)
	b.names = make([dynamic]string, 0, len(Tag) + 32, arena_alloc)
	b.class_ids = make([dynamic]u32, 0, est_class_ids, arena_alloc)
	b.class_names = make([dynamic]string, 0, 32, arena_alloc)
	b.id_names = make([dynamic]string, 0, 32, arena_alloc)
	b.source = strings.clone(text, arena_alloc) or_else ""
	b.pending_node = -1
	b.head = -1
	b.form = -1
	b.context_element = -1
	b.doctype_idx = -1
	b.frameset_ok = true
	defer delete(b.tag_ids)
	defer delete(b.class_map)
	defer delete(b.id_map)
	defer delete(b.pending_text)
	defer delete(b.table_text)
	defer delete(b.scratch)
	defer delete(b.open)
	defer delete(b.afe)
	defer delete(b.template_modes)

	// Known tag names are interned first so that name_id == Tag ordinal.
	tag_names := TAG_NAMES
	for name in tag_names {
		intern_tag(&b, name)
	}

	t: tokenizer.Tokenizer
	t.source = b.source
	t.state = .Data
	t.tree_builder_sets_state = true
	t.record_errors = options.record_errors
	defer tokenizer.tokenizer_delete(&t)
	b.tok = &t

	b.document = new_node(&b, Node{kind = .Document})
	if options.fragment_context != "" {
		begin_fragment(&b, options.fragment_context, options.fragment_namespace)
	}
	run(&b)
	// spec: <selectedcontent> mirrors the selected <option>'s children
	// (option insertion steps, HTML §4.10.10). Done as a post-parse pass;
	// the in-select insertion mode (§13.2.6.4.12) parses <selectedcontent>
	// as an unknown element, so the mirror is not part of tree construction.
	mirror_selectedcontent(&b)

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
	doc.quirks_mode = b.quirks_mode
	doc.encoding = b.encoding
	doc.restart_encoding = b.restart_encoding
	if options.record_errors {
		doc.errors = collect_errors(&b, arena_alloc)
	}
	doc.doctype = b.doctype_idx
	doc.doctype_public = b.doctype_public
	doc.doctype_system = b.doctype_system
	tracer.zone_value(ctx, u64(len(doc.nodes)))
	return doc
}

// parse_fragment parses `text` as an HTML fragment in the context of an
// element named `context` (spec 13.4), e.g. "td" or "svg". The returned
// Document's root node holds the fragment's top-level nodes as children.
parse_fragment :: proc(
	text: string,
	context_name: string,
	context_namespace := Namespace.HTML,
	allocator := context.allocator,
	scripting := false,
) -> Document {
	return parse(
		text,
		allocator,
		Parse_Options {
			scripting = scripting,
			fragment_context = context_name,
			fragment_namespace = context_namespace,
		},
	)
}

// Insertion_Mode is the tree construction state (spec 13.2.4.1).
Insertion_Mode :: enum u8 {
	Initial,
	Before_HTML,
	Before_Head,
	In_Head,
	In_Head_Noscript,
	After_Head,
	In_Body,
	Text,
	In_Table,
	In_Table_Text,
	In_Caption,
	In_Column_Group,
	In_Table_Body,
	In_Row,
	In_Cell,
	In_Template,
	After_Body,
	In_Frameset,
	After_Frameset,
	After_After_Body,
	After_After_Frameset,
}

// AFE_MARKER is a marker entry in the list of active formatting elements
// (spec 13.2.4.3).
AFE_MARKER :: Node_Ref(-1)

// Location is an insertion location: inside `parent`, immediately before
// `before`, or after the last child when `before` is -1 (spec 13.2.6.1).
Location :: struct {
	parent: Node_Ref,
	before: Node_Ref,
}

Builder :: struct {
	nodes:          [dynamic]Node, // AoS during build; transposed to #soa[] at freeze
	attrs:          [dynamic]Attribute,
	names:          [dynamic]string, // interned tag names; becomes Document.names
	tag_ids:        map[string]u32, // name -> id; parse-time only
	class_ids:      [dynamic]u32,
	class_names:    [dynamic]string,
	class_map:      map[string]u32,
	id_names:       [dynamic]string,
	id_map:         map[string]u32,
	source:         string,
	allocator:      runtime.Allocator,
	tok:            ^tokenizer.Tokenizer,
	// Adjacent-text accumulation: the first run of a Text node is stored
	// directly on the node (a source slice when possible); a second run
	// promotes the text into `pending_text`, which grows amortized and is
	// materialized back onto the node by flush_pending_text. Concatenating
	// per run would be O(n^2) on inputs full of stray '<' bytes.
	pending_text:   [dynamic]byte,
	pending_node:   Node_Ref, // node whose text lives in pending_text; -1 = none
	// spec: 13.2.4.1 — insertion modes.
	mode:           Insertion_Mode,
	original_mode:  Insertion_Mode,
	template_modes: [dynamic]Insertion_Mode,
	// spec: 13.2.4.2 — the stack of open elements, bottommost (current) last.
	open:           [dynamic]Node_Ref,
	// spec: 13.2.4.3 — the list of active formatting elements; AFE_MARKER
	// entries are markers.
	afe:            [dynamic]Node_Ref,
	// spec: 13.2.4.4 — the element pointers (-1 = null).
	head:           Node_Ref,
	form:           Node_Ref,
	document:       Node_Ref,
	// spec: 13.4 — fragment case: the context element, or -1.
	context_element: Node_Ref,
	fragment:       bool,
	scripting:      bool,
	// spec: 13.2.4.5 — the frameset-ok flag.
	frameset_ok:    bool,
	// spec: 13.2.6.1 — foster parenting, enabled around "in table"'s
	// anything-else path.
	foster_parenting: bool,
	// spec: 13.2.6.4.7 — "if the next token is a LF character token, ignore
	// it" after <pre>, <listing>, and <textarea>.
	skip_next_lf:   bool,
	// spec: 13.2.6.4.10 — the pending table character tokens.
	table_text:     [dynamic]byte,
	table_text_nonws: bool,
	// Scratch for character runs rewritten in place (NUL removal/replacement).
	scratch:        [dynamic]byte,
	stopped:        bool,
	// spec: 13.2.2 — error recording (Parse_Options.record_errors). The
	// tokenizer keeps its own list; the tree builder adds the one error
	// only it can see (an unacknowledged self-closing flag).
	record_errors:    bool,
	errors:           [dynamic]tokenizer.Parse_Error,
	self_closing_acknowledged: bool,
	// spec: 13.2.3 — the encoding the byte stream was decoded with and the
	// confidence in it; a tentative encoding contradicted by <meta charset>
	// sets restart_encoding (13.2.3.4) and stops the parse.
	encoding:         Encoding,
	confidence:       Confidence,
	restart_encoding: Maybe(Encoding),
	quirks_mode:    Quirks_Mode,
	doctype_idx:    Node_Ref,
	doctype_public: string,
	doctype_system: string,
}

// ---------------------------------------------------------------------------
// Interning
// ---------------------------------------------------------------------------

// intern_tag returns the id for a tag name, adding it to the table if new.
// Tag names arrive lowercased from the tokenizer; SVG names adjusted by the
// tree builder keep their case.
@(private = "file")
intern_tag :: proc(b: ^Builder, name: string) -> u32 {
	if id, ok := b.tag_ids[name]; ok {
		return id
	}
	owned := strings.clone(name, b.allocator) or_else ""
	id := u32(len(b.names))
	append(&b.names, owned)
	b.tag_ids[owned] = id
	return id
}

// lookup_tag returns the id of an already-interned name, or NO_NAME_ID.
// Used for end tags, which never create elements: an unknown name cannot
// match anything on the stack.
lookup_tag :: proc(b: ^Builder, name: string) -> u32 {
	if id, ok := b.tag_ids[name]; ok {
		return id
	}
	return NO_NAME_ID
}

// tag_for_token returns the interned id of a start tag's name.
tag_for_token :: proc(b: ^Builder, name: string) -> u32 {
	return intern_tag(b, name)
}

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

// intern_classes splits a class attribute value on ASCII whitespace and
// records the run of interned ids on the node. Class names are
// case-sensitive and stored as slices of the attribute value.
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

// next_class_field yields the next whitespace-delimited field of `rest`,
// advancing it. Splits on the ASCII whitespace the HTML spec uses; unlike
// strings.fields_iterator it does not UTF-8 decode.
@(private = "file")
next_class_field :: proc(rest: ^string) -> (field: string, ok: bool) {
	s := rest^
	i := 0
	for i < len(s) && is_space(s[i]) {
		i += 1
	}
	start := i
	for i < len(s) && !is_space(s[i]) {
		i += 1
	}
	if i == start {
		rest^ = ""
		return "", false
	}
	rest^ = s[i:]
	return s[start:i], true
}

// is_space reports whether c is ASCII whitespace as the tree construction
// rules define it (spec 13.2.6: TAB, LF, FF, CR, SPACE).
is_space :: #force_inline proc(c: byte) -> bool {
	switch c {
	case ' ', '\t', '\n', '\f', '\r':
		return true
	}
	return false
}

// is_all_space reports whether `s` consists only of ASCII whitespace.
is_all_space :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if !is_space(s[i]) {
			return false
		}
	}
	return true
}

// keep returns a string the Document can hold onto: token text that slices
// the source needs no copy (the Document owns that source); anything else
// is cloned into the arena.
keep :: proc(b: ^Builder, text: string, is_source: bool) -> string {
	if is_source {
		return text
	}
	return strings.clone(text, b.allocator) or_else ""
}

// ---------------------------------------------------------------------------
// Node storage and tree links
// ---------------------------------------------------------------------------

// new_node appends a detached node and returns its index.
new_node :: proc(b: ^Builder, n: Node) -> Node_Ref {
	node := n
	node.parent = -1
	node.first_child = -1
	node.last_child = -1
	node.next_sibling = -1
	node.prev_sibling = -1
	node.attrs_offset = -1
	node.class_offset = -1
	node.id_name_id = NO_NAME_ID
	if node.kind != .Element && node.kind != .Processing_Instruction {
		node.name_id = NO_NAME_ID
	}
	append(&b.nodes, node)
	return len(b.nodes) - 1
}

// append_child links `child` as the last child of `parent`.
append_child :: proc(b: ^Builder, parent: Node_Ref, child: Node_Ref) {
	insert_before(b, parent, child, -1)
}

// insert_before links `child` into `parent` immediately before `before`,
// or as the last child when `before` is -1.
insert_before :: proc(b: ^Builder, parent: Node_Ref, child: Node_Ref, before: Node_Ref) {
	b.nodes[child].parent = parent
	if before < 0 {
		prev := b.nodes[parent].last_child
		b.nodes[child].prev_sibling = prev
		b.nodes[child].next_sibling = -1
		if prev >= 0 {
			b.nodes[prev].next_sibling = child
		} else {
			b.nodes[parent].first_child = child
		}
		b.nodes[parent].last_child = child
	} else {
		prev := b.nodes[before].prev_sibling
		b.nodes[child].prev_sibling = prev
		b.nodes[child].next_sibling = before
		b.nodes[before].prev_sibling = child
		if prev >= 0 {
			b.nodes[prev].next_sibling = child
		} else {
			b.nodes[parent].first_child = child
		}
	}
	b.nodes[parent].child_count += 1
}

// remove_from_parent detaches `child` from its parent, if it has one.
remove_from_parent :: proc(b: ^Builder, child: Node_Ref) {
	parent := b.nodes[child].parent
	if parent < 0 {
		return
	}
	prev := b.nodes[child].prev_sibling
	next := b.nodes[child].next_sibling
	if prev >= 0 {
		b.nodes[prev].next_sibling = next
	} else {
		b.nodes[parent].first_child = next
	}
	if next >= 0 {
		b.nodes[next].prev_sibling = prev
	} else {
		b.nodes[parent].last_child = prev
	}
	b.nodes[parent].child_count -= 1
	b.nodes[child].parent = -1
	b.nodes[child].prev_sibling = -1
	b.nodes[child].next_sibling = -1
}

// insert_at links `node` at the insertion location.
insert_at :: proc(b: ^Builder, loc: Location, node: Node_Ref) {
	insert_before(b, loc.parent, node, loc.before)
}

// move_children re-parents every child of `from` to the end of `to`.
move_children :: proc(b: ^Builder, from: Node_Ref, to: Node_Ref) {
	for {
		child := b.nodes[from].first_child
		if child < 0 {
			return
		}
		flush_pending_text_for(b, child)
		remove_from_parent(b, child)
		append_child(b, to, child)
	}
}

// ---------------------------------------------------------------------------
// Element creation
// ---------------------------------------------------------------------------

// Attr_Adjust selects which attribute adjustments (spec 13.2.6.1) to apply
// when creating an element for a token.
Attr_Adjust :: enum u8 {
	None,
	MathML, // adjust MathML attributes + adjust foreign attributes
	SVG, // adjust SVG attributes + adjust foreign attributes
}

// create_element creates a detached element for a start tag token
// (spec 13.2.6.1 "create an element for a token").
create_element :: proc(
	b: ^Builder,
	tag: u32,
	ns: Namespace,
	attrs: []tokenizer.Attribute,
	adjust: Attr_Adjust,
) -> Node_Ref {
	ref := new_node(b, Node{kind = .Element, namespace = ns, name_id = tag})
	if len(attrs) > 0 {
		start := Attribute_Ref(len(b.attrs))
		for i in 0 ..< len(attrs) {
			name := attrs[i].name
			name_is_source := attrs[i].name_is_source
			attr_ns := Attr_Namespace.None
			switch adjust {
			case .None:
			case .MathML:
				// spec: 13.2.6.1 "adjust MathML attributes"
				if name == "definitionurl" {
					name = "definitionURL"
					name_is_source = true
				}
				name, attr_ns = adjust_foreign_attr(name)
			case .SVG:
				// spec: 13.2.6.1 "adjust SVG attributes"
				adjusted := adjust_svg_attr_name(name)
				if len(adjusted) > 0 && adjusted != name {
					name = adjusted
					name_is_source = true
				}
				name, attr_ns = adjust_foreign_attr(name)
			}
			append(
				&b.attrs,
				Attribute {
					name = keep(b, name, name_is_source),
					value = keep(b, attrs[i].value, attrs[i].value_is_source),
					namespace = attr_ns,
				},
			)
		}
		set_attr_range(b, ref, start, len(b.attrs))
	}
	if ns == .HTML && tag == u32(Tag.template) {
		// spec: 13.2.6.1 — a template element's contents live in a separate
		// DocumentFragment; it is modelled as the element's single child.
		append_child(b, ref, new_node(b, Node{kind = .Fragment}))
	}
	return ref
}

// set_attr_range records the attribute run on the node and interns its
// class list and id.
@(private = "file")
set_attr_range :: proc(b: ^Builder, ref: Node_Ref, start: Attribute_Ref, end: int) {
	count := end - start
	if count <= 0 {
		return
	}
	b.nodes[ref].attrs_offset = start
	b.nodes[ref].attrs_count = u16(count)
	for k in start ..< end {
		if b.attrs[k].namespace != .None {
			continue
		}
		switch b.attrs[k].name {
		case "class":
			intern_classes(b, ref, b.attrs[k].value)
		case "id":
			b.nodes[ref].id_name_id = intern_id(b, b.attrs[k].value)
		}
	}
}

// clone_element creates a detached element with the same name, namespace,
// and attributes as `ref`. The spec re-creates elements "for the token for
// which the element was created" (reconstruction, adoption agency); the
// original's attributes are that token's attributes verbatim.
clone_element :: proc(b: ^Builder, ref: Node_Ref) -> Node_Ref {
	src := b.nodes[ref]
	dst := new_node(b, Node{kind = .Element, namespace = src.namespace, name_id = src.name_id})
	if src.attrs_count > 0 {
		start := Attribute_Ref(len(b.attrs))
		for k in 0 ..< int(src.attrs_count) {
			append(&b.attrs, b.attrs[src.attrs_offset + k])
		}
		set_attr_range(b, dst, start, len(b.attrs))
	}
	return dst
}

// clone_subtree deep-clones the subtree rooted at `ref`, returning a
// detached clone whose children are recursively cloned. Used to mirror an
// option's content into <selectedcontent>.
clone_subtree :: proc(b: ^Builder, ref: Node_Ref) -> Node_Ref {
	src := b.nodes[ref]
	clone: Node_Ref
	if src.kind == .Element {
		clone = clone_element(b, ref)
	} else if src.kind == .Text || src.kind == .Comment {
		clone = new_node(b, Node{kind = src.kind, text = src.text})
	} else {
		clone = new_node(b, src)
	}
	child := src.first_child
	for child >= 0 {
		append_child(b, clone, clone_subtree(b, child))
		child = b.nodes[child].next_sibling
	}
	return clone
}

// find_selectedcontent_desc returns the index of the first <selectedcontent>
// descendant of `root` (an unknown element; spec 13.2.6.4.12 "in select"
// parses it as any-other start tag), or -1 when none exists.
find_selectedcontent_desc :: proc(b: ^Builder, root: Node_Ref) -> Node_Ref {
	child := b.nodes[root].first_child
	for child >= 0 {
		if b.nodes[child].kind == .Element &&
		   b.names[b.nodes[child].name_id] == "selectedcontent" {
			return child
		}
		found := find_selectedcontent_desc(b, child)
		if found >= 0 {
			return found
		}
		child = b.nodes[child].next_sibling
	}
	return -1
}

// selected_option_child returns the selected <option> among the direct
// children of `select`: the last option carrying a `selected` attribute, or
// the first option when none is explicitly selected (HTML §4.10.10).
selected_option_child :: proc(b: ^Builder, select: Node_Ref) -> Node_Ref {
	first: Node_Ref = -1
	last_selected: Node_Ref = -1
	child := b.nodes[select].first_child
	for child >= 0 {
		if is_html_tag(b, child, .option) {
			if first < 0 {
				first = child
			}
			if has_attr(b, child, "selected") {
				last_selected = child
			}
		}
		child = b.nodes[child].next_sibling
	}
	if last_selected >= 0 {
		return last_selected
	}
	return first
}

// mirror_selectedcontent clones the selected <option>'s children into each
// <select>'s <selectedcontent> descendant. This is the <option> element's
// DOM insertion-steps behavior (HTML §4.10.10), not tree construction: the
// "in select" insertion mode (spec 13.2.6.4.12) parses <selectedcontent> as
// an unknown element and does not close it for the <option> token. The
// conformance corpus's final tree includes the mirror, so it is emulated as
// a post-parse pass over the built node array.
mirror_selectedcontent :: proc(b: ^Builder) {
	n_orig := len(b.nodes)
	for i in 0 ..< n_orig {
		if !is_html_tag(b, i, .select) {
			continue
		}
		sc := find_selectedcontent_desc(b, i)
		if sc < 0 {
			continue
		}
		opt := selected_option_child(b, i)
		if opt < 0 {
			continue
		}
		child := b.nodes[opt].first_child
		for child >= 0 {
			append_child(b, sc, clone_subtree(b, child))
			child = b.nodes[child].next_sibling
		}
	}
}

// merge_attrs adds every token attribute not already present on `ref`
// (spec 13.2.6.4.7, <html> and <body> start tags in body). The node's run
// must stay contiguous, so a changed run is rewritten at the end of attrs.
merge_attrs :: proc(b: ^Builder, ref: Node_Ref, attrs: []tokenizer.Attribute) {
	missing := 0
	for i in 0 ..< len(attrs) {
		if !has_attr(b, ref, attrs[i].name) {
			missing += 1
		}
	}
	if missing == 0 {
		return
	}
	start := Attribute_Ref(len(b.attrs))
	old_offset := b.nodes[ref].attrs_offset
	old_count := int(b.nodes[ref].attrs_count)
	for k in 0 ..< old_count {
		append(&b.attrs, b.attrs[old_offset + k])
	}
	for i in 0 ..< len(attrs) {
		if has_attr(b, ref, attrs[i].name) {
			continue
		}
		append(
			&b.attrs,
			Attribute {
				name = keep(b, attrs[i].name, attrs[i].name_is_source),
				value = keep(b, attrs[i].value, attrs[i].value_is_source),
			},
		)
	}
	b.nodes[ref].attrs_offset = start
	b.nodes[ref].attrs_count = u16(len(b.attrs) - start)
	for k in start + old_count ..< len(b.attrs) {
		switch b.attrs[k].name {
		case "class":
			if b.nodes[ref].class_offset < 0 {
				intern_classes(b, ref, b.attrs[k].value)
			}
		case "id":
			if b.nodes[ref].id_name_id == NO_NAME_ID {
				b.nodes[ref].id_name_id = intern_id(b, b.attrs[k].value)
			}
		}
	}
}

// has_attr reports whether the element has an attribute named `name`.
has_attr :: proc(b: ^Builder, ref: Node_Ref, name: string) -> bool {
	_, ok := attr_value(b, ref, name)
	return ok
}

// attr_value returns the value of the element's attribute named `name`.
attr_value :: proc(b: ^Builder, ref: Node_Ref, name: string) -> (value: string, ok: bool) {
	offset := b.nodes[ref].attrs_offset
	for k in 0 ..< int(b.nodes[ref].attrs_count) {
		if b.attrs[offset + k].name == name {
			return b.attrs[offset + k].value, true
		}
	}
	return "", false
}

// token_attr_value returns the value of a start tag token's attribute.
token_attr_value :: proc(attrs: []tokenizer.Attribute, name: string) -> (value: string, ok: bool) {
	for i in 0 ..< len(attrs) {
		if attrs[i].name == name {
			return attrs[i].value, true
		}
	}
	return "", false
}

// same_element reports whether two elements have the same tag name,
// namespace, and attributes (spec 13.2.4.3, the Noah's Ark clause).
same_element :: proc(b: ^Builder, x: Node_Ref, y: Node_Ref) -> bool {
	nx, ny := b.nodes[x], b.nodes[y]
	if nx.name_id != ny.name_id || nx.namespace != ny.namespace || nx.attrs_count != ny.attrs_count {
		return false
	}
	for k in 0 ..< int(nx.attrs_count) {
		ax := b.attrs[nx.attrs_offset + k]
		found := false
		for j in 0 ..< int(ny.attrs_count) {
			ay := b.attrs[ny.attrs_offset + j]
			if ax.name == ay.name && ax.namespace == ay.namespace && ax.value == ay.value {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Node predicates
// ---------------------------------------------------------------------------

// is_html_tag reports whether `ref` is an HTML element named `tag`.
is_html_tag :: #force_inline proc(b: ^Builder, ref: Node_Ref, tag: Tag) -> bool {
	n := &b.nodes[ref]
	return n.namespace == .HTML && n.name_id == u32(tag)
}

// is_html_in reports whether `ref` is an HTML element in the set.
is_html_in :: #force_inline proc(b: ^Builder, ref: Node_Ref, set: Tag_Set) -> bool {
	n := &b.nodes[ref]
	return n.namespace == .HTML && n.name_id < u32(len(Tag)) && Tag(n.name_id) in set
}

// is_ns_in reports whether `ref` is an element of namespace `ns` in the set.
is_ns_in :: #force_inline proc(b: ^Builder, ref: Node_Ref, ns: Namespace, set: Tag_Set) -> bool {
	n := &b.nodes[ref]
	return n.namespace == ns && n.name_id < u32(len(Tag)) && Tag(n.name_id) in set
}

// tag_in reports whether an interned id names a member of the set.
tag_in :: #force_inline proc(tag: u32, set: Tag_Set) -> bool {
	return tag < u32(len(Tag)) && Tag(tag) in set
}

// is_special reports whether `ref` is in the special category (spec 13.2.4.2).
is_special :: proc(b: ^Builder, ref: Node_Ref) -> bool {
	return(
		is_html_in(b, ref, SPECIAL_HTML) ||
		is_ns_in(b, ref, .MathML, SCOPE_MATHML) ||
		is_ns_in(b, ref, .SVG, SCOPE_SVG) \
	)
}

// is_mathml_text_integration_point: spec 13.2.6 dispatcher.
is_mathml_text_integration_point :: proc(b: ^Builder, ref: Node_Ref) -> bool {
	return is_ns_in(b, ref, .MathML, Tag_Set{.mi, .mo, .mn, .ms, .mtext})
}

// is_html_integration_point: spec 13.2.6 dispatcher.
is_html_integration_point :: proc(b: ^Builder, ref: Node_Ref) -> bool {
	if is_ns_in(b, ref, .SVG, SCOPE_SVG) {
		return true
	}
	if is_ns_in(b, ref, .MathML, Tag_Set{.annotation_xml}) {
		encoding, ok := attr_value(b, ref, "encoding")
		if !ok {
			return false
		}
		return equal_fold_ascii(encoding, "text/html") || equal_fold_ascii(encoding, "application/xhtml+xml")
	}
	return false
}

// ---------------------------------------------------------------------------
// The stack of open elements (spec 13.2.4.2)
// ---------------------------------------------------------------------------

current_node :: #force_inline proc(b: ^Builder) -> Node_Ref {
	return b.open[len(b.open) - 1]
}

// adjusted_current_node is the context element in the fragment case when
// only the root is open; otherwise the current node.
adjusted_current_node :: proc(b: ^Builder) -> Node_Ref {
	if b.fragment && len(b.open) == 1 {
		return b.context_element
	}
	return current_node(b)
}

push_open :: #force_inline proc(b: ^Builder, ref: Node_Ref) {
	append(&b.open, ref)
}

pop_open :: #force_inline proc(b: ^Builder) -> Node_Ref {
	return pop(&b.open)
}

// pop_until_tag pops elements until an HTML element named `tag` has been
// popped.
pop_until_tag :: proc(b: ^Builder, tag: Tag) {
	for len(b.open) > 0 {
		ref := pop_open(b)
		if is_html_tag(b, ref, tag) {
			return
		}
	}
}

// pop_until_in pops elements until an HTML element in the set has been
// popped.
pop_until_in :: proc(b: ^Builder, set: Tag_Set) {
	for len(b.open) > 0 {
		ref := pop_open(b)
		if is_html_in(b, ref, set) {
			return
		}
	}
}

// pop_until_ref pops elements until `ref` has been popped.
pop_until_ref :: proc(b: ^Builder, ref: Node_Ref) {
	for len(b.open) > 0 {
		if pop_open(b) == ref {
			return
		}
	}
}

// index_in_open returns the stack index of `ref`, or -1.
index_in_open :: proc(b: ^Builder, ref: Node_Ref) -> int {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		if b.open[i] == ref {
			return i
		}
	}
	return -1
}

// remove_from_open removes `ref` from the stack wherever it is.
remove_from_open :: proc(b: ^Builder, ref: Node_Ref) {
	i := index_in_open(b, ref)
	if i >= 0 {
		ordered_remove(&b.open, i)
	}
}

// has_open_tag reports whether an HTML element named `tag` is on the stack.
has_open_tag :: proc(b: ^Builder, tag: Tag) -> bool {
	for ref in b.open {
		if is_html_tag(b, ref, tag) {
			return true
		}
	}
	return false
}

// last_open_tag returns the stack index of the last HTML element named
// `tag`, or -1.
last_open_tag :: proc(b: ^Builder, tag: Tag) -> int {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		if is_html_tag(b, b.open[i], tag) {
			return i
		}
	}
	return -1
}

// Scope selects one of the "has an element in ... scope" variants
// (spec 13.2.4.2).
Scope :: enum u8 {
	Default,
	List_Item,
	Button,
	Table,
}

// is_scope_boundary reports whether `ref` terminates a scope search.
@(private = "file")
is_scope_boundary :: proc(b: ^Builder, ref: Node_Ref, scope: Scope) -> bool {
	switch scope {
	case .Table:
		return is_html_in(b, ref, Tag_Set{.html, .table, .template})
	case .Default, .List_Item, .Button:
		if is_html_in(b, ref, SCOPE_HTML) ||
		   is_ns_in(b, ref, .MathML, SCOPE_MATHML) ||
		   is_ns_in(b, ref, .SVG, SCOPE_SVG) {
			return true
		}
		if scope == .List_Item {
			return is_html_in(b, ref, Tag_Set{.ol, .ul})
		}
		if scope == .Button {
			return is_html_tag(b, ref, .button)
		}
	}
	return false
}

// in_scope reports whether the stack has an HTML element named `tag` in
// the given scope.
in_scope :: proc(b: ^Builder, tag: Tag, scope := Scope.Default) -> bool {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		ref := b.open[i]
		if is_html_tag(b, ref, tag) {
			return true
		}
		if is_scope_boundary(b, ref, scope) {
			return false
		}
	}
	return false
}

// in_scope_any reports whether the stack has an HTML element in `set` in
// the given scope.
in_scope_any :: proc(b: ^Builder, set: Tag_Set, scope := Scope.Default) -> bool {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		ref := b.open[i]
		if is_html_in(b, ref, set) {
			return true
		}
		if is_scope_boundary(b, ref, scope) {
			return false
		}
	}
	return false
}

// in_scope_id reports whether the stack has an HTML element with interned
// name `tag` (which may be outside Tag) in the given scope.
in_scope_id :: proc(b: ^Builder, tag: u32, scope := Scope.Default) -> bool {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		ref := b.open[i]
		n := &b.nodes[ref]
		if n.namespace == .HTML && n.name_id == tag {
			return true
		}
		if is_scope_boundary(b, ref, scope) {
			return false
		}
	}
	return false
}

// node_in_scope reports whether the specific node `target` is in scope.
node_in_scope :: proc(b: ^Builder, target: Node_Ref, scope := Scope.Default) -> bool {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		ref := b.open[i]
		if ref == target {
			return true
		}
		if is_scope_boundary(b, ref, scope) {
			return false
		}
	}
	return false
}

// generate_implied_end_tags: spec 13.2.6.3, with an optional excluded tag.
generate_implied_end_tags :: proc(b: ^Builder, except: u32 = NO_NAME_ID) {
	for len(b.open) > 0 {
		ref := current_node(b)
		if !is_html_in(b, ref, IMPLIED_END) || b.nodes[ref].name_id == except {
			return
		}
		pop_open(b)
	}
}

// generate_implied_end_tags_thoroughly: spec 13.2.6.3.
generate_implied_end_tags_thoroughly :: proc(b: ^Builder) {
	for len(b.open) > 0 && is_html_in(b, current_node(b), IMPLIED_END_THOROUGH) {
		pop_open(b)
	}
}

// ---------------------------------------------------------------------------
// The list of active formatting elements (spec 13.2.4.3)
// ---------------------------------------------------------------------------

// push_afe adds an element to the list, applying the Noah's Ark clause.
push_afe :: proc(b: ^Builder, ref: Node_Ref) {
	// spec: 13.2.4.3 step 1 — at most three matching elements after the
	// last marker; remove the earliest when a fourth arrives.
	count := 0
	earliest := -1
	for i := len(b.afe) - 1; i >= 0; i -= 1 {
		entry := b.afe[i]
		if entry == AFE_MARKER {
			break
		}
		if same_element(b, entry, ref) {
			count += 1
			earliest = i
		}
	}
	if count >= 3 {
		ordered_remove(&b.afe, earliest)
	}
	// spec: step 2
	append(&b.afe, ref)
}

// afe_index returns the list index of `ref`, or -1.
afe_index :: proc(b: ^Builder, ref: Node_Ref) -> int {
	for i := len(b.afe) - 1; i >= 0; i -= 1 {
		if b.afe[i] == ref {
			return i
		}
	}
	return -1
}

// remove_from_afe removes `ref` from the list if present.
remove_from_afe :: proc(b: ^Builder, ref: Node_Ref) {
	i := afe_index(b, ref)
	if i >= 0 {
		ordered_remove(&b.afe, i)
	}
}

// clear_afe_to_marker: spec 13.2.4.3 "clear the list of active formatting
// elements up to the last marker".
clear_afe_to_marker :: proc(b: ^Builder) {
	for len(b.afe) > 0 {
		if pop(&b.afe) == AFE_MARKER {
			return
		}
	}
}

// afe_find_after_marker returns the list index of the last element named
// `tag` between the end of the list and the last marker, or -1.
afe_find_after_marker :: proc(b: ^Builder, tag: u32) -> int {
	for i := len(b.afe) - 1; i >= 0; i -= 1 {
		entry := b.afe[i]
		if entry == AFE_MARKER {
			return -1
		}
		if b.nodes[entry].namespace == .HTML && b.nodes[entry].name_id == tag {
			return i
		}
	}
	return -1
}

// reconstruct_afe: spec 13.2.4.3 "reconstruct the active formatting elements".
reconstruct_afe :: proc(b: ^Builder) {
	// step 1
	if len(b.afe) == 0 {
		return
	}
	// step 2
	last := b.afe[len(b.afe) - 1]
	if last == AFE_MARKER || index_in_open(b, last) >= 0 {
		return
	}
	// steps 3–6: rewind to the entry after the last marker / open element.
	i := len(b.afe) - 1
	for i > 0 {
		i -= 1
		entry := b.afe[i]
		if entry == AFE_MARKER || index_in_open(b, entry) >= 0 {
			i += 1
			break
		}
	}
	// steps 7–10: recreate every entry from i onwards.
	for ; i < len(b.afe); i += 1 {
		clone := clone_element(b, b.afe[i])
		insert_at(b, appropriate_place(b), clone)
		push_open(b, clone)
		b.afe[i] = clone
	}
}

// ---------------------------------------------------------------------------
// Inserting nodes (spec 13.2.6.1)
// ---------------------------------------------------------------------------

// template_contents returns the Fragment child of a template element.
template_contents :: proc(b: ^Builder, template: Node_Ref) -> Node_Ref {
	return b.nodes[template].first_child
}

// appropriate_place: spec 13.2.6.1 "appropriate place for inserting a node".
appropriate_place :: proc(b: ^Builder, override: Node_Ref = -1) -> Location {
	// step 1
	target := override
	if target < 0 {
		target = current_node(b)
	}
	loc := Location{parent = target, before = -1}
	// step 2
	if b.foster_parenting && is_html_in(b, target, Tag_Set{.table, .tbody, .tfoot, .thead, .tr}) {
		last_template := last_open_tag(b, .template)
		last_table := last_open_tag(b, .table)
		switch {
		case last_template >= 0 && (last_table < 0 || last_template > last_table):
			// step 2.3
			loc = Location{parent = template_contents(b, b.open[last_template]), before = -1}
		case last_table < 0:
			// step 2.4 (fragment case)
			loc = Location{parent = b.open[0], before = -1}
		case b.nodes[b.open[last_table]].parent >= 0:
			// step 2.5
			table := b.open[last_table]
			loc = Location{parent = b.nodes[table].parent, before = table}
		case:
			// steps 2.6–2.7
			loc = Location{parent = b.open[last_table - 1], before = -1}
		}
	}
	// step 3: inside a template element means inside its contents.
	if is_html_tag(b, loc.parent, .template) {
		loc = Location{parent = template_contents(b, loc.parent), before = -1}
	}
	return loc
}

// insert_element creates an element for the token and inserts it at the
// appropriate place, pushing it onto the stack (spec 13.2.6.1 "insert a
// foreign element" with onlyAddToElementStack false).
insert_element :: proc(
	b: ^Builder,
	tag: u32,
	ns: Namespace,
	attrs: []tokenizer.Attribute,
	adjust := Attr_Adjust.None,
) -> Node_Ref {
	loc := appropriate_place(b)
	ref := create_element(b, tag, ns, attrs, adjust)
	// spec: "insert an element at the adjusted insertion location" step 2 —
	// a Document with an element child accepts no second one.
	if !(b.nodes[loc.parent].kind == .Document && document_has_element_child(b, loc.parent)) {
		insert_at(b, loc, ref)
	}
	push_open(b, ref)
	return ref
}

// insert_html_element: spec 13.2.6.1 "insert an HTML element".
insert_html_element :: proc(b: ^Builder, tag: u32, attrs: []tokenizer.Attribute = nil) -> Node_Ref {
	return insert_element(b, tag, .HTML, attrs, .None)
}

@(private = "file")
document_has_element_child :: proc(b: ^Builder, doc: Node_Ref) -> bool {
	child := b.nodes[doc].first_child
	for child >= 0 {
		if b.nodes[child].kind == .Element {
			return true
		}
		child = b.nodes[child].next_sibling
	}
	return false
}

// insert_text: spec 13.2.6.1 "insert a character", for a run of characters.
insert_text :: proc(b: ^Builder, text: string, is_source: bool) {
	if len(text) == 0 {
		return
	}
	loc := appropriate_place(b)
	insert_text_at(b, loc, text, is_source)
}

// insert_text_at appends `text` to the Text node immediately before the
// location, or creates one there.
insert_text_at :: proc(b: ^Builder, loc: Location, text: string, is_source: bool) {
	// spec: step 2 — Document nodes take no Text children.
	if b.nodes[loc.parent].kind == .Document {
		return
	}
	prev: Node_Ref
	if loc.before < 0 {
		prev = b.nodes[loc.parent].last_child
	} else {
		prev = b.nodes[loc.before].prev_sibling
	}
	// spec: step 3 — append to the preceding Text node.
	if prev >= 0 && b.nodes[prev].kind == .Text {
		if b.pending_node != prev {
			flush_pending_text(b)
			clear(&b.pending_text)
			append(&b.pending_text, b.nodes[prev].text)
			b.nodes[prev].text = ""
			b.pending_node = prev
		}
		append(&b.pending_text, text)
		return
	}
	// spec: step 4
	insert_at(b, loc, new_node(b, Node{kind = .Text, text = keep(b, text, is_source)}))
}

// insert_comment: spec 13.2.6.1 "insert a comment", at the appropriate
// place or at an explicit location.
insert_comment :: proc(b: ^Builder, text: string, is_source: bool, override_parent: Node_Ref = -1) {
	loc: Location
	if override_parent >= 0 {
		loc = Location{parent = override_parent, before = -1}
	} else {
		loc = appropriate_place(b)
	}
	insert_at(b, loc, new_node(b, Node{kind = .Comment, text = keep(b, text, is_source)}))
}

// acknowledge_self_closing: spec 13.2.5 "acknowledge the token's
// self-closing flag"; a start tag whose flag goes unacknowledged is a
// non-void-html-element-start-tag-with-trailing-solidus parse error.
acknowledge_self_closing :: #force_inline proc(b: ^Builder) {
	b.self_closing_acknowledged = true
}

// collect_errors merges the tokenizer's errors (state and input-stream) with
// the tree builder's, ordered by position, into the Document's arena.
collect_errors :: proc(b: ^Builder, allocator: runtime.Allocator) -> []tokenizer.Parse_Error {
	tok_errors := tokenizer.all_errors(b.tok)
	defer delete(tok_errors)
	merged := make([dynamic]tokenizer.Parse_Error, 0, len(tok_errors) + len(b.errors), allocator)
	i, j := 0, 0
	for i < len(tok_errors) || j < len(b.errors) {
		if j >= len(b.errors) || (i < len(tok_errors) && tok_errors[i].offset <= b.errors[j].offset) {
			append(&merged, tok_errors[i])
			i += 1
		} else {
			append(&merged, b.errors[j])
			j += 1
		}
	}
	return merged[:]
}

// insert_comment_or_pi inserts a comment or processing instruction token
// (spec 13.2.6.1 "insert a comment" / "insert a processing instruction");
// every insertion mode treats the two alike.
insert_comment_or_pi :: proc(b: ^Builder, tok: ^tokenizer.Token, override_parent: Node_Ref = -1) {
	if tok.kind == .Processing_Instruction {
		insert_pi(b, tok.name, tok.text, override_parent)
	} else {
		insert_comment(b, tok.text, tok.text_is_source, override_parent)
	}
}

// insert_pi: spec 13.2.6.1 "insert a processing instruction".
insert_pi :: proc(b: ^Builder, target: string, data: string, override_parent: Node_Ref = -1) {
	loc: Location
	if override_parent >= 0 {
		loc = Location{parent = override_parent, before = -1}
	} else {
		loc = appropriate_place(b)
	}
	node := Node {
		kind    = .Processing_Instruction,
		name_id = intern_tag(b, target),
		text    = strings.clone(data, b.allocator) or_else "",
	}
	insert_at(b, loc, new_node(b, node))
}

// flush_pending_text materializes the accumulated multi-run text back onto
// its node as a single owned string. Idempotent.
flush_pending_text :: proc(b: ^Builder) {
	if b.pending_node < 0 {
		return
	}
	b.nodes[b.pending_node].text = strings.clone(string(b.pending_text[:]), b.allocator) or_else ""
	b.pending_node = -1
	clear(&b.pending_text)
}

// flush_pending_text_for flushes if `ref` is the node being accumulated,
// so a node about to move carries its full text with it.
flush_pending_text_for :: proc(b: ^Builder, ref: Node_Ref) {
	if b.pending_node == ref {
		flush_pending_text(b)
	}
}

// ---------------------------------------------------------------------------
// Fragment setup (spec 13.4)
// ---------------------------------------------------------------------------

// begin_fragment performs the fragment-specific setup steps of the HTML
// fragment parsing algorithm (spec 13.4 steps 2–11) before tokenizing.
@(private = "file")
begin_fragment :: proc(b: ^Builder, context_name: string, ns: Namespace) {
	b.fragment = true
	// spec: 13.4 step 4 — the context element (created detached; it stands
	// in for a node in another document).
	name := context_name
	if ns == .SVG {
		name = adjust_svg_tag_name(name)
	}
	b.context_element = create_element(b, intern_tag(b, name), ns, nil, .None)
	// spec: 13.4 step 5 — set the tokenizer state from the context element.
	if ns == .HTML {
		switch context_name {
		case "title", "textarea":
			b.tok.state = .RCDATA
		case "style", "xmp", "iframe", "noembed", "noframes":
			b.tok.state = .Raw_Text
		case "script":
			b.tok.state = .Script_Data
		case "noscript":
			if b.scripting {
				b.tok.state = .Raw_Text
			}
		case "plaintext":
			b.tok.state = .PLAINTEXT
		}
	}
	// spec: 13.4 steps 6–7 — the root html element.
	root := create_element(b, u32(Tag.html), .HTML, nil, .None)
	append_child(b, b.document, root)
	push_open(b, root)
	// spec: 13.4 step 8
	if ns == .HTML && context_name == "template" {
		append(&b.template_modes, Insertion_Mode.In_Template)
	}
	// spec: 13.4 step 10
	reset_insertion_mode(b)
	// spec: 13.4 step 11 — the form element pointer: the context element
	// has no ancestors here, so only a form context itself qualifies.
	if ns == .HTML && context_name == "form" {
		b.form = b.context_element
	}
}

// finish_fragment moves the root's children up to the Document node so the
// result is the fragment's node list (spec 13.4 step 14).
finish_fragment :: proc(b: ^Builder) {
	root := b.nodes[b.document].first_child
	if root < 0 {
		return
	}
	move_children(b, root, b.document)
	remove_from_parent(b, root)
}
