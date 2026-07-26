package parser

/*
	The parser builds an immutable, DOD-stored document tree from a token
	stream produced by the lexer.

	Nodes are appended to a #soa[dynamic]Node arena and attributes to a flat
	[dynamic]Attribute array. On return the arenas are frozen to slices.

	The algorithm is recursive descent. It is forgiving: malformed input
	produces a best-effort tree rather than an error.

	Spec-awareness is limited to what improves real-world results:
	  - void elements (br, img, ...) are treated as self-closing
	  - raw-text elements (script, style, textarea, title) scan to their
	    matching close tag without tokenizing the body
	  - comments become Comment nodes
*/

import "../lexer"
import "../tracer"
import "base:runtime"
import "core:log"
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

	l: lexer.Lexer
	l.source = b.source

	parse_document(&b, &l)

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

// Raw-text elements: their content is scanned verbatim to the matching
// close tag, not tokenized as HTML.
@(private = "file")
is_raw_text_element :: proc(name: string) -> bool {
	switch name {
	case "script", "style", "textarea", "title":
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
	attrs_ns:    i64, // parse_attributes: attribute scan + class interning
	raw_text_ns: i64, // parse_raw_text_child: script/style/textarea/title body scan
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
	} else {
		node.name_id = NO_NAME_ID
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
@(private = "file")
parse_document :: proc(b: ^Builder, l: ^lexer.Lexer) {
	b.preamble = parse_preamble(l)

	// Root is always <html>.
	root_idx := alloc_node(b, Node{kind = .Element, name = "html"}, -1)

	// If the first token is an explicit <html>, consume its open tag so we
	// don't nest it under the synthetic root.
	if t, ok := lexer.peek_token(l); ok && lexer.token_kind(t) == .Open_Tag_Start {
		if lexer.token_lookup(t, l.source) == "html" {
			lexer.next(l) // consume Open_Tag_Start
			parse_attributes(b, l, root_idx)
		}
	}

	parse_children(b, l, root_idx)
}

// parse_preamble consumes any leading text/doctype before the first tag.
@(private = "file")
parse_preamble :: proc(l: ^lexer.Lexer) -> (s: string) {
	for {
		t, ok := lexer.peek_token(l)
		if !ok {
			break
		}
		if lexer.token_kind(t) == .Open_Tag_Start {
			break
		}
		s = l.source[0:t.end + 1]
		lexer.next(l)
	}
	return
}

// parse_attributes parses attributes into the node at `parent_idx` until Tag_End
// or Self_Closing_Tag_End. Returns true if the tag was self-closing.
@(private = "file")
parse_attributes :: proc(
	b: ^Builder,
	l: ^lexer.Lexer,
	parent_idx: Node_Ref,
) -> (
	self_closing: bool,
) {
	attrs_start_time := timer_start()
	defer timer_add(&b.attrs_ns, attrs_start_time)

	attrs_start := len(b.attrs)

	for token in lexer.next(l) {
		#partial switch lexer.token_kind(token) {
		case .Tag_End:
			set_attrs(b, parent_idx, attrs_start)
			return false
		case .Self_Closing_Tag_End:
			set_attrs(b, parent_idx, attrs_start)
			return true
		case .Raw_Text:
			source := lexer.token_lookup(token, l.source)
			for field in strings.fields_iterator(&source) {
				append(&b.attrs, Attribute{name = field})
			}
		case .Assign:
			t, ok := lexer.next(l)
			if !ok {
				set_attrs(b, parent_idx, attrs_start)
				return false
			}
			#partial switch lexer.token_kind(t) {
			case .Double_Quote_String_Literal, .Single_Quote_String_Literal:
				if len(b.attrs) == 0 || len(b.attrs) <= attrs_start {
					log.errorf(
						"skipping unexpected string literal (missing applicable attribute): %q",
						lexer.token_lookup(t, l.source),
					)
					continue
				}
				// Strip the surrounding quotes.
				val := lexer.token_lookup(t, l.source)
				if len(val) >= 2 {
					val = val[1:len(val) - 1]
				}
				b.attrs[len(b.attrs) - 1].value = val
			case:
				log.errorf("expecting string literal after assign")
				continue
			}
		}
	}

	// EOF inside a tag: finalize what was collected.
	set_attrs(b, parent_idx, attrs_start)
	return false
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
// stored as slices of the document source — no copies.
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

// parse_children parses nodes into `parent_idx` until EOF or Close_Tag_Start.
@(private = "file")
parse_children :: proc(b: ^Builder, l: ^lexer.Lexer, parent_idx: Node_Ref) {
	for token in lexer.next(l) {
		#partial switch lexer.token_kind(token) {
		case .Raw_Text:
			text := lexer.token_lookup(token, l.source)
			alloc_node(b, Node{kind = .Text, text = text}, parent_idx)

		case .Comment_Start:
			// Consume comment body until Comment_End.
			body := parse_comment_body(b, l)
			alloc_node(b, Node{kind = .Comment, text = body}, parent_idx)

		case .Doctype:
			// Doctype is recorded as a child node.
			alloc_node(
				b,
				Node{kind = .Doctype, text = lexer.token_lookup(token, l.source)},
				parent_idx,
			)

		case .Open_Tag_Start:
			name := lexer.token_lookup(token, l.source)

			// Explicit </html> or close of parent: the close tag will be handled below.
			// Create the element node.
			elem_idx := alloc_node(b, Node{kind = .Element, name = name}, parent_idx)

			// Parse attributes (consumes through Tag_End or Self_Closing_Tag_End).
			self_closing := parse_attributes(b, l, elem_idx)

			// Void elements and self-closing tags have no children.
			if is_void_element(name) || self_closing {
				continue
			}

			// Raw-text elements: scan verbatim to matching close tag.
			if is_raw_text_element(name) {
				parse_raw_text_child(b, l, elem_idx, name)
				continue
			}

			// Recurse into children.
			parse_children(b, l, elem_idx)

		case .Close_Tag_Start:
			if _, ok := lexer.expect(l, .Tag_End); !ok {
				log.errorf("expected tag end after close tag identifier")
			}
			return

		case .Tag_End, .Self_Closing_Tag_End:
		// Stray tag-end tokens outside attributes; ignore.
		case:
			log.errorf("unexpected token while parsing children: %v", token)
		}
	}
}

// parse_comment_body consumes tokens until Comment_End, returning the body text.
@(private = "file")
parse_comment_body :: proc(b: ^Builder, l: ^lexer.Lexer) -> string {
	parts: [dynamic]string
	defer delete(parts)

	for token in lexer.next(l) {
		#partial switch lexer.token_kind(token) {
		case .Comment_End:
			if len(parts) == 0 {
				return ""
			}
			if len(parts) == 1 {
				return parts[0]
			}
			return strings.join(parts[:], "")
		case .Raw_Text:
			append(&parts, lexer.token_lookup(token, l.source))
		}
	}

	// EOF without Comment_End; return whatever we collected.
	if len(parts) == 0 {
		return ""
	}
	if len(parts) == 1 {
		return parts[0]
	}
	return strings.join(parts[:], "")
}

// parse_raw_text_child scans the source from the current cursor for the
// matching close tag </name>, creating a single Text child.
@(private = "file")
parse_raw_text_child :: proc(b: ^Builder, l: ^lexer.Lexer, parent_idx: Node_Ref, name: string) {
	raw_text_start := timer_start()
	defer timer_add(&b.raw_text_ns, raw_text_start)

	// The lexer cursor is positioned right after the open tag's Tag_End.
	// We scan the raw source for </name>.
	src := l.source
	start := l.cursor

	// Search case-insensitively for </name.
	idx := find_close_tag(src, int(start), name)
	if idx < 0 {
		// No close tag found; consume rest as text.
		text := src[start:]
		if len(text) > 0 {
			alloc_node(b, Node{kind = .Text, text = text}, parent_idx)
		}
		// Advance lexer to EOF.
		l.cursor = u32(len(src))
		return
	}

	text := src[start:idx]
	if len(text) > 0 {
		alloc_node(b, Node{kind = .Text, text = text}, parent_idx)
	}

	// Advance the lexer cursor past </name> and the closing >.
	// idx points at '<' of </name>.
	close_end := idx + 2 + len(name)
	// Skip optional whitespace.
	for close_end < len(src) &&
	    (src[close_end] == ' ' ||
			    src[close_end] == '\t' ||
			    src[close_end] == '\n' ||
			    src[close_end] == '\r') {
		close_end += 1
	}
	if close_end < len(src) && src[close_end] == '>' {
		close_end += 1
	}
	l.cursor = u32(close_end)
}

// find_close_tag searches src from `from` for a case-insensitive </name>
// followed by optional whitespace and '>'. Returns the index of '<' or -1.
@(private = "file")
find_close_tag :: proc(src: string, from: int, name: string) -> int {
	n := len(src)
	name_len := len(name)
	i := from
	for i + 2 + name_len <= n {
		// Hop straight to the next '<' (index_byte is SIMD in core).
		rel := strings.index_byte(src[i:], '<')
		if rel < 0 {
			return -1
		}
		i += rel
		if i + 2 + name_len > n {
			return -1
		}
		if src[i + 1] == '/' {
			// Check name (case-insensitive).
			match := true
			for k in 0 ..< name_len {
				if to_lower(src[i + 2 + k]) != to_lower(name[k]) {
					match = false
					break
				}
			}
			if match {
				// Must be followed by whitespace or '>'.
				after := i + 2 + name_len
				if after < n &&
				   (src[after] == '>' ||
						   src[after] == ' ' ||
						   src[after] == '\t' ||
						   src[after] == '\n' ||
						   src[after] == '\r') {
					return i
				}
			}
		}
		i += 1
	}
	return -1
}

@(private = "file")
to_lower :: proc(b: byte) -> byte {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}
	return b
}
