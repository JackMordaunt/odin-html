package parser

// Node_Ref is an index into Document.nodes.
// -1 means "none" (no parent, no child, no sibling).
Node_Ref :: int

// Attribute_Ref is an index into Document.attrs.
Attribute_Ref :: int

// Node_Kind classifies a node in the document tree.
Node_Kind :: enum u8 {
	Element, // an HTML tag: <div>, <p>, ...
	Text, // raw text content
	Comment, // <!-- ... -->
	Doctype, // <!DOCTYPE ...>
}

// Node is a single node in the document tree.
//
// Nodes are stored in a #soa[] slice on the Document (see Document.nodes).
// All cross-references use integer indices, never pointers, so the arena
// can be frozen (immutable) after parse and traversed cache-efficiently.
//
// Index conventions: -1 means "none".
Node :: struct {
	kind:         Node_Kind,
	parent:       Node_Ref, // index of parent node; -1 for root
	first_child:  Node_Ref, // index of first child; -1 if leaf
	last_child:   Node_Ref, // index of last child; -1 if leaf
	next_sibling: Node_Ref, // index of next sibling; -1 if last
	prev_sibling: Node_Ref, // index of prev sibling; -1 if first
	child_count:  u16,
	attrs_offset: Attribute_Ref, // index into Document.attrs; -1 if none
	attrs_count:  u16,
	name:         string, // tag name for Element; "" otherwise (slices source)
	text:         string, // text/comment body for Text/Comment (slices source)
}

// Attribute is a single name="value" pair on an Element node.
// Stored in a flat []Attribute on the Document; a node references a
// contiguous run [attrs_offset, attrs_offset+attrs_count).
Attribute :: struct {
	name:  string, // slices source
	value: string, // slices source; "" for boolean attributes
}

// Document is the immutable, fully-parsed HTML document.
//
// All strings on nodes and attributes are slices into `source`, which the
// Document owns. Delete with document_delete when done.
Document :: struct {
	source:   string, // owned copy of the input
	nodes:    #soa[]Node, // frozen arena; index 0 is the root
	attrs:    []Attribute,
	preamble: string, // anything before the first tag (e.g. doctype), slices source
}

// node_name returns the tag name of an Element, or "" for other kinds.
node_name :: proc(doc: ^Document, ref: Node_Ref) -> string {
	return doc.nodes[ref].name
}

// node_kind returns the Node_Kind of the node at ref.
node_kind :: proc(doc: ^Document, ref: Node_Ref) -> Node_Kind {
	return doc.nodes[ref].kind
}

// node_text returns the text/comment body for Text and Comment nodes.
node_text :: proc(doc: ^Document, ref: Node_Ref) -> string {
	return doc.nodes[ref].text
}

// node_parent returns the parent node ref, or -1 for the root.
node_parent :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	return doc.nodes[ref].parent
}

// node_first_child returns the first child ref, or -1 if leaf.
node_first_child :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	return doc.nodes[ref].first_child
}

// node_last_child returns the last child ref, or -1 if leaf.
node_last_child :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	return doc.nodes[ref].last_child
}

// node_next_sibling returns the next sibling ref, or -1 if last.
node_next_sibling :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	return doc.nodes[ref].next_sibling
}

// node_prev_sibling returns the previous sibling ref, or -1 if first.
node_prev_sibling :: proc(doc: ^Document, ref: Node_Ref) -> Node_Ref {
	return doc.nodes[ref].prev_sibling
}

// node_child_count returns the number of children.
node_child_count :: proc(doc: ^Document, ref: Node_Ref) -> int {
	return int(doc.nodes[ref].child_count)
}

// Node_Children is a zero-allocation iterator over a node's children.
// It lives on the caller's stack and walks the sibling chain.
Node_Children :: struct {
	doc:     ^Document,
	current: Node_Ref,
}

// node_children returns an iterator over the children of a node.
// The iterator walks the sibling chain starting from first_child.
node_children :: proc(doc: ^Document, ref: Node_Ref) -> Node_Children {
	return {doc = doc, current = doc.nodes[ref].first_child}
}

// next yields the next child ref, or false when exhausted.
next :: proc(it: ^Node_Children) -> (ref: Node_Ref, ok: bool) {
	if it.current < 0 {
		return
	}
	ref = it.current
	it.current = it.doc.nodes[ref].next_sibling
	return ref, true
}

// node_attrs returns the node's attributes as a slice into Document.attrs;
// nil if the node has none.
node_attrs :: proc(doc: ^Document, ref: Node_Ref) -> []Attribute {
	offset := doc.nodes[ref].attrs_offset
	if offset < 0 {
		return nil
	}
	count := int(doc.nodes[ref].attrs_count)
	return doc.attrs[offset:offset + count]
}

// node_attr returns the value of the named attribute and whether it exists.
node_attr :: proc(doc: ^Document, ref: Node_Ref, name: string) -> (string, bool) {
	offset := doc.nodes[ref].attrs_offset
	count := int(doc.nodes[ref].attrs_count)
	for k in 0 ..< count {
		attr := &doc.attrs[offset + k]
		if attr.name == name {
			return attr.value, true
		}
	}
	return "", false
}

// node_has_attr reports whether the node has the named attribute.
node_has_attr :: proc(doc: ^Document, ref: Node_Ref, name: string) -> bool {
	_, ok := node_attr(doc, ref, name)
	return ok
}

// document_delete frees the arena, attribute array, and owned source.
document_delete :: proc(doc: ^Document) {
	delete(doc.nodes)
	delete(doc.attrs)
	delete(doc.source)
	doc.nodes = nil
	doc.attrs = nil
	doc.source = ""
	doc.preamble = ""
}

