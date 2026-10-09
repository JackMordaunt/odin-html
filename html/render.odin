package html

/*
	Serialization: turn nodes back into text.

	Output is re-serialized from the tree, not sliced from the source, so
	formatting is normalized: attributes are double-quoted, boolean
	attributes render bare, void elements get no close tag.
*/

import "../parser"
import "core:strings"

// render_html writes the outer HTML of the node (the node and everything
// under it) to the builder.
render_html :: proc(doc: ^Document, ref: Node_Ref, sb: ^strings.Builder) {
	switch node_kind(doc, ref) {
	case .Document, .Fragment:
		it := node_children(doc, ref)
		for child in next(&it) {
			render_html(doc, child, sb)
		}

	case .Text:
		strings.write_string(sb, node_text(doc, ref))

	case .Comment:
		strings.write_string(sb, "<!--")
		strings.write_string(sb, node_text(doc, ref))
		strings.write_string(sb, "-->")

	case .Doctype:
		strings.write_string(sb, node_text(doc, ref))

	case .Processing_Instruction:
		strings.write_string(sb, "<?")
		strings.write_string(sb, node_name(doc, ref))
		strings.write_byte(sb, ' ')
		strings.write_string(sb, node_text(doc, ref))
		strings.write_string(sb, "?>")

	case .Element:
		name := node_name(doc, ref)
		strings.write_byte(sb, '<')
		strings.write_string(sb, name)
		for attr in node_attrs(doc, ref) {
			strings.write_byte(sb, ' ')
			strings.write_string(sb, attr.name)
			if attr.value != "" {
				strings.write_string(sb, `="`)
				strings.write_string(sb, attr.value)
				strings.write_byte(sb, '"')
			}
		}
		strings.write_byte(sb, '>')

		if parser.is_void_element(name) {
			return
		}

		it := node_children(doc, ref)
		for child in next(&it) {
			render_html(doc, child, sb)
		}

		strings.write_string(sb, "</")
		strings.write_string(sb, name)
		strings.write_byte(sb, '>')
	}
}

// text_content writes the concatenation of all descendant Text nodes to the
// builder, in document order. Comments are excluded.
text_content :: proc(doc: ^Document, ref: Node_Ref, sb: ^strings.Builder) {
	if node_kind(doc, ref) == .Text {
		strings.write_string(sb, node_text(doc, ref))
		return
	}
	it := node_children(doc, ref)
	for child in next(&it) {
		text_content(doc, child, sb)
	}
}
