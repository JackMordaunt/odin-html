package parser

import "../tokenizer"
import "base:runtime"
import "core:mem/virtual"

// Node_Ref is an index into Document.nodes.
// -1 means "none" (no parent, no child, no sibling).
Node_Ref :: int

// Attribute_Ref is an index into Document.attrs.
Attribute_Ref :: int

// NO_NAME_ID marks nodes without an interned tag name (non-elements).
NO_NAME_ID :: max(u32)

// Node_Kind classifies a node in the document tree.
Node_Kind :: enum u8 {
	Document, // the root; index 0 of every Document
	Element, // an HTML tag: <div>, <p>, ...
	Text, // raw text content
	Comment, // <!-- ... -->
	Doctype, // <!DOCTYPE ...>
	Processing_Instruction, // <?target data?>; node_name is the target, text the data
	Fragment, // a <template> element's template contents (spec 13.2.6.1)
}

// Namespace is the namespace of an Element node (spec 13.2.6.5: foreign
// content). Text, comments, and doctypes are always .HTML.
Namespace :: enum u8 {
	HTML,
	MathML,
	SVG,
}

// Attr_Namespace is the namespace of a foreign-content attribute after
// "adjust foreign attributes" (spec 13.2.6.1). Attribute.name holds the
// local name; the prefix is implied by the namespace.
Attr_Namespace :: enum u8 {
	None,
	XLink, // xlink:href etc.
	XML, // xml:lang, xml:space
	XMLNS, // xmlns, xmlns:xlink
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
	namespace:    Namespace, // element namespace; .HTML for every non-element
	parent:       Node_Ref, // index of parent node; -1 for root
	first_child:  Node_Ref, // index of first child; -1 if leaf
	last_child:   Node_Ref, // index of last child; -1 if leaf
	next_sibling: Node_Ref, // index of next sibling; -1 if last
	prev_sibling: Node_Ref, // index of prev sibling; -1 if first
	child_count:  u16,
	attrs_offset: Attribute_Ref, // index into Document.attrs; -1 if none
	attrs_count:  u16,
	name_id:      u32, // interned name for Element (tag) and Processing_Instruction (target); NO_NAME_ID otherwise
	class_offset: int, // index into Document.class_ids; -1 if no classes
	class_count:  u16,
	id_name_id:   u32, // interned id-attribute value; NO_NAME_ID when absent
	text:         string, // text/comment body for Text/Comment (slices source); DOCTYPE name for Doctype
}

// Attribute is a single name="value" pair on an Element node.
// Stored in a flat []Attribute on the Document; a node references a
// contiguous run [attrs_offset, attrs_offset+attrs_count).
Attribute :: struct {
	name:      string, // slices source; the local name for namespaced attributes
	value:     string, // slices source; "" for boolean attributes
	namespace: Attr_Namespace,
}

// attr_prefix returns the serialization prefix for a namespaced attribute
// ("xlink", "xml", "xmlns"), or "" for an ordinary one.
attr_prefix :: proc(ns: Attr_Namespace) -> string {
	switch ns {
	case .None:
		return ""
	case .XLink:
		return "xlink"
	case .XML:
		return "xml"
	case .XMLNS:
		return "xmlns"
	}
	return ""
}

// Document is the immutable, fully-parsed HTML document.
//
// All strings on nodes and attributes are slices into `source`, which the
// Document owns. Delete with document_delete when done.
Document :: struct {
	source:      string, // owned copy of the input
	nodes:       #soa[]Node, // frozen arena; index 0 is the Document node
	attrs:       []Attribute,
	names:       []string, // interned tag names, owned; name_id indexes this
	class_ids:   []u32, // flat runs of interned class ids; nodes reference [class_offset, +class_count)
	class_names: []string, // interned class names, case-sensitive; entries slice source (not owned)
	id_names:    []string, // interned id-attribute values; node_id_name_id indexes this
	quirks_mode:     Quirks_Mode, // document mode determined from the DOCTYPE (spec 13.2.6.4.1)
	encoding:        Encoding, // the encoding the input was decoded with (spec 13.2.3); UTF_8 for parse
	// restart_encoding is set when a <meta charset> contradicted a tentative
	// encoding (spec 13.2.3.4); parse_bytes re-parses and never returns it set.
	restart_encoding: Maybe(Encoding),
	// errors holds the parse errors (spec 13.2.2) in position order when
	// Parse_Options.record_errors was set; nil otherwise.
	errors:          []tokenizer.Parse_Error,
	doctype:         Node_Ref, // DOCTYPE node index, -1 if none (a child of the Document node)
	doctype_public:  string, // DOCTYPE public identifier (slices source); valid when doctype >= 0
	doctype_system:  string, // DOCTYPE system identifier (slices source); valid when doctype >= 0
	// Backing store for everything above. document_delete destroys it.
	arena:           ^virtual.Arena,
	arena_allocator: runtime.Allocator, // allocated the arena box itself
}

// class_id returns the interned id for a class name (case-sensitive, as
// CSS classes are). ok=false when no element carries that class.
class_id :: proc(doc: ^Document, name: string) -> (id: u32, ok: bool) {
	for candidate, i in doc.class_names {
		if candidate == name {
			return u32(i), true
		}
	}
	return NO_NAME_ID, false
}

// id_name_id returns the interned id for an id-attribute value
// (case-sensitive, as ids are). ok=false when no element carries that id.
id_name_id :: proc(doc: ^Document, name: string) -> (id: u32, ok: bool) {
	for candidate, i in doc.id_names {
		if candidate == name {
			return u32(i), true
		}
	}
	return NO_NAME_ID, false
}

// node_class_ids returns the node's interned class ids as a slice into
// Document.class_ids; nil if the node has no classes.
node_class_ids :: proc(doc: ^Document, ref: Node_Ref) -> []u32 {
	offset := doc.nodes[ref].class_offset
	if offset < 0 {
		return nil
	}
	return doc.class_ids[offset:offset + int(doc.nodes[ref].class_count)]
}

// tag_id returns the interned id for a tag name, compared
// case-insensitively against the canonical (lowercase) name table.
// ok=false when no element with that name exists in the document.
tag_id :: proc(doc: ^Document, name: string) -> (id: u32, ok: bool) {
	for candidate, i in doc.names {
		if equal_fold_ascii(candidate, name) {
			return u32(i), true
		}
	}
	return NO_NAME_ID, false
}

@(private)
equal_fold_ascii :: proc(a: string, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		ca, cb := a[i], b[i]
		if 'A' <= ca && ca <= 'Z' {
			ca += 32
		}
		if 'A' <= cb && cb <= 'Z' {
			cb += 32
		}
		if ca != cb {
			return false
		}
	}
	return true
}

// node_name returns the tag name of an Element or the target of a
// Processing_Instruction, or "" for other kinds.
// The name lives in the interned table; nodes only carry its id.
node_name :: proc(doc: ^Document, ref: Node_Ref) -> string {
	id := doc.nodes[ref].name_id
	if id == NO_NAME_ID {
		return ""
	}
	return doc.names[id]
}

// node_kind returns the Node_Kind of the node at ref.
node_kind :: proc(doc: ^Document, ref: Node_Ref) -> Node_Kind {
	return doc.nodes[ref].kind
}

// node_namespace returns the namespace of an Element (.HTML for other kinds).
node_namespace :: proc(doc: ^Document, ref: Node_Ref) -> Namespace {
	return doc.nodes[ref].namespace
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

// document_delete releases the Document's arena, which backs the node
// arena, attributes, name tables, source copy, and every string reachable
// from them. Nothing is freed individually.
document_delete :: proc(doc: ^Document) {
	if doc.arena != nil {
		virtual.arena_destroy(doc.arena)
		free(doc.arena, doc.arena_allocator)
		doc.arena = nil
	}
	doc.nodes = nil
	doc.attrs = nil
	doc.names = nil
	doc.class_names = nil
	doc.id_names = nil
	doc.class_ids = nil
	doc.source = ""
	doc.quirks_mode = .No_Quirks
	doc.doctype = -1
	doc.doctype_public = ""
	doc.doctype_system = ""
}

