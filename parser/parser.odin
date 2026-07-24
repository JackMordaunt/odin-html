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
import "core:log"
import "core:strings"

// parse tokenizes and parses `text` into an immutable Document.
parse :: proc(text: string, allocator := context.allocator) -> Document {
	b: Builder
	b.nodes = make(#soa[dynamic]Node, 0, 64, allocator)
	b.attrs = make([dynamic]Attribute, 0, 16, allocator)
	b.source = strings.clone(text, allocator) or_else ""

	l: lexer.Lexer
	l.source = b.source

	parse_document(&b, &l)

	doc: Document
	doc.source = b.source
	doc.nodes = b.nodes[:]
	doc.attrs = b.attrs[:]
	doc.preamble = b.preamble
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
	nodes:    #soa[dynamic]Node,
	attrs:    [dynamic]Attribute,
	source:   string,
	preamble: string,
}

// alloc_node appends a node and returns its index, then wires parent links.
@(private = "file")
alloc_node :: proc(b: ^Builder, n: Node, parent: Node_Ref) -> Node_Ref {
	node := n
	node.parent = parent
	node.first_child = -1
	node.last_child = -1
	node.next_sibling = -1
	node.prev_sibling = -1
	node.attrs_offset = -1
	append(&b.nodes, node)
	idx := len(b.nodes) - 1

	// Wire sibling / child links on the parent.
	if parent >= 0 {
		if b.nodes.first_child[parent] == -1 {
			b.nodes.first_child[parent] = idx
		} else {
			prev := b.nodes.last_child[parent]
			b.nodes.next_sibling[prev] = idx
			b.nodes.prev_sibling[idx] = prev
		}
		b.nodes.last_child[parent] = idx
		b.nodes.child_count[parent] += 1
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
parse_attributes :: proc(b: ^Builder, l: ^lexer.Lexer, parent_idx: Node_Ref) -> (self_closing: bool) {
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

	count := len(b.attrs) - attrs_start
	if count > 0 {
		b.nodes.attrs_offset[parent_idx] = attrs_start
		b.nodes.attrs_count[parent_idx] = u16(count)
	}
	return false
}

// set_attrs records the attribute offset/count on the node.
@(private = "file")
set_attrs :: proc(b: ^Builder, parent_idx: Node_Ref, attrs_start: Attribute_Ref) {
	count := len(b.attrs) - attrs_start
	if count > 0 {
		b.nodes.attrs_offset[parent_idx] = attrs_start
		b.nodes.attrs_count[parent_idx] = u16(count)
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
			alloc_node(b, Node{kind = .Doctype, text = lexer.token_lookup(token, l.source)}, parent_idx)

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
