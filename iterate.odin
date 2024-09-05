package html

Node_Iterator :: struct {
	stack: [dynamic]Node,
}

node_iterator_delete :: proc(it: Node_Iterator) {
	delete(it.stack)
}

node_iterator_from_document :: proc(doc: Document) -> (it: Node_Iterator) {
	append(&it.stack, doc.root)
	return
}

node_iterator_depth_first :: proc(it: ^Node_Iterator) -> (n: Node, ok: bool) {
	entry := pop_safe(&it.stack) or_return

	switch node in entry {
	case Node_Text:
		return entry, true
	case Node_Tag:
		#reverse for child in node.children {
			append(&it.stack, child)
		}
		return entry, true
	}

	return
}

node_iterator_breadth_first :: proc(it: ^Node_Iterator) -> (n: Node, ok: bool) {
	entry := pop_front_safe(&it.stack) or_return

	switch node in entry {
	case Node_Text:
		return entry, true
	case Node_Tag:
		for child in node.children {
			append(&it.stack, child)
		}
		return entry, true
	}

	return
}

