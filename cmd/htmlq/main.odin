package main

/*
	htmlq: parse HTML and print the document tree.

	Usage:
		htmlq [file]

	Reads from `file` if given, otherwise stdin. Selector support and
	output flags (--text, --attr, --count, -1) arrive with the query layer.
*/

import html "../../html"
import "core:fmt"
import "core:os"

main :: proc() {
	input, ok := read_input()
	if !ok {
		os.exit(1)
	}
	defer delete(input)

	doc := html.parse(string(input))
	defer html.document_delete(&doc)

	print_tree(&doc, 0, 0)
}

read_input :: proc() -> (data: []byte, ok: bool) {
	if len(os.args) > 1 {
		path := os.args[1]
		bytes, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil {
			fmt.eprintfln("htmlq: cannot read file %s: %v", path, err)
			return nil, false
		}
		return bytes, true
	}

	bytes, err := os.read_entire_file_from_file(os.stdin, context.allocator)
	if err != nil {
		fmt.eprintfln("htmlq: cannot read stdin: %v", err)
		return nil, false
	}
	return bytes, true
}

print_tree :: proc(doc: ^html.Document, ref: html.Node_Ref, depth: int) {
	for _ in 0 ..< depth {
		fmt.print("  ")
	}
	switch html.node_kind(doc, ref) {
	case .Element:
		fmt.printfln("<%s>", html.node_name(doc, ref))
	case .Text:
		fmt.printfln("text: %q", html.node_text(doc, ref))
	case .Comment:
		fmt.printfln("<!-- %q -->", html.node_text(doc, ref))
	case .Doctype:
		fmt.printfln("<!doctype %q>", html.node_text(doc, ref))
	}

	it := html.node_children(doc, ref)

	for child in html.next(&it) {
		print_tree(doc, child, depth + 1)
	}
}
