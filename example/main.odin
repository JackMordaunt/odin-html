package main

import html "../"
import "core:fmt"

main :: proc() {
	doc := html.parse("<html><ul><li>one</li><li>two</li><li>three</li></ul></html>")
	defer html.document_delete(doc)

	iter := html.node_iterator_from_document(doc)

	for node in html.node_iterator_depth_first(&iter) {
		fmt.println(html.node_to_string(node))
	}
}

