package html

// Document is the root level data structure containing the entire document.
Document :: struct {
	preamble: string,
	root:     Node_Tag,
}

// Node_Tag is a tag element that might contain other tags.
Node_Tag :: struct {
	name:       string,
	attributes: [dynamic]Attribute,
	children:   [dynamic]Node,
}

// Node_Text is a raw text element. 
Node_Text :: struct {
	text: string,
}

// Node represents datum within an HTML document. 
Node :: union {
	Node_Tag,
	Node_Text,
}

Attribute :: struct {
	name:  string,
	value: string,
}

node_to_string :: proc(n: Node) -> string {
	switch v in n {
	case Node_Text:
		return v.text
	case Node_Tag:
		return v.name
	}
	return "<unknown>"
}

document_delete :: proc(doc: Document) {
	iter := node_iterator_from_document(doc)
	defer node_iterator_delete(iter)

	for node in node_iterator_depth_first(&iter) {
		node_delete(node)
	}
}

node_delete :: proc(n: Node) {
	switch n in n {
	case Node_Text:
		return
	case Node_Tag:
		delete(n.attributes)
		delete(n.children)
	}
}

