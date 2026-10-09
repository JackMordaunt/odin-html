package main

import html "../html"
import "core:fmt"

main :: proc() {
	doc := html.parse("<html><ul><li>one</li><li>two</li><li>three</li></ul></html>")
	defer html.document_delete(&doc)

	walk(&doc, 0, 0)
}

walk :: proc(doc: ^html.Document, ref: html.Node_Ref, depth: int) {
	for _ in 0 ..< depth {
		fmt.print("  ")
	}
	switch html.node_kind(doc, ref) {
	case .Document:
		fmt.println("#document")
	case .Fragment:
		fmt.println("#fragment")
	case .Element:
		fmt.printfln("<%s>", html.node_name(doc, ref))
	case .Text:
		fmt.printfln("text: %q", html.node_text(doc, ref))
	case .Comment:
		fmt.printfln("<!-- %q -->", html.node_text(doc, ref))
	case .Doctype:
		fmt.printfln("<!doctype %q>", html.node_text(doc, ref))
	case .Processing_Instruction:
		fmt.printfln("<?%s %q?>", html.node_name(doc, ref), html.node_text(doc, ref))
	}

	it := html.node_children(doc, ref)

	for child in html.next(&it) {
		walk(doc, child, depth + 1)
	}
}

