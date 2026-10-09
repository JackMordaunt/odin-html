package parser

/*
	html5lib `| `-prefixed tree serialization.

	Used by three consumers, which is why it lives in the library rather than
	in a test file:
	  - parser/conformance_test.odin, to diff against the corpus #document
	  - parser/tree_test.odin, for hand-written baseline trees
	  - cmd/treedump, so scripts/difftest.py can diff whole trees against
	    another implementation (see scripts/oracle/)

	Format (html5lib-tests tree-construction README): every line starts with
	"| " followed by two spaces per depth. Elements print as <name>, foreign
	elements as <svg name> / <math name>; each attribute follows on its own
	line one level deeper as name="value", sorted by name, with namespaced
	attributes printed as "prefix local". Text prints raw inside double
	quotes, comments as <!-- data -->, doctypes as <!DOCTYPE name> or
	<!DOCTYPE name "public" "system">. A template's contents print as a
	"content" pseudo-node, and a processing instruction as <?target data?>.
*/

import "core:sort"
import "core:strings"

// serialize_tree emits the html5lib serialization of the subtree at `root`.
// A Document or Fragment root prints only its children, at depth 0. The
// returned string ends with a newline.
serialize_tree :: proc(doc: ^Document, root: Node_Ref) -> string {
	b: strings.Builder
	defer strings.builder_destroy(&b)
	kind := node_kind(doc, root)
	if kind == .Document || kind == .Fragment {
		it := node_children(doc, root)
		for child in next(&it) {
			serialize_node(&b, doc, child, 0)
		}
	} else {
		serialize_node(&b, doc, root, 0)
	}
	return strings.clone(strings.to_string(b)) or_else ""
}

@(private = "file")
write_indent :: proc(b: ^strings.Builder, depth: int) {
	strings.write_string(b, "| ")
	for _ in 0 ..< depth {
		strings.write_string(b, "  ")
	}
}

@(private = "file")
Sorted_Attr :: struct {
	printed: string, // "name" or "prefix local", the sort key
	value:   string,
	owned:   bool, // printed was concatenated here and must be freed
}

serialize_node :: proc(b: ^strings.Builder, doc: ^Document, ref: Node_Ref, depth: int) {
	write_indent(b, depth)
	switch node_kind(doc, ref) {
	case .Document:
		// Only reachable for a nested Document, which the parser never makes.
		strings.write_string(b, "#document\n")
	case .Fragment:
		strings.write_string(b, "content\n")
	case .Element:
		strings.write_byte(b, '<')
		switch node_namespace(doc, ref) {
		case .HTML:
		case .SVG:
			strings.write_string(b, "svg ")
		case .MathML:
			strings.write_string(b, "math ")
		}
		strings.write_string(b, node_name(doc, ref))
		strings.write_string(b, ">\n")
		attrs := node_attrs(doc, ref)
		if len(attrs) > 0 {
			sorted := make([]Sorted_Attr, len(attrs))
			defer delete(sorted)
			for attr, i in attrs {
				printed := attr.name
				owned := false
				if attr.namespace != .None {
					printed = strings.concatenate({attr_prefix(attr.namespace), " ", attr.name})
					owned = true
				}
				sorted[i] = Sorted_Attr{printed = printed, value = attr.value, owned = owned}
			}
			// Ownership travels with the entry: after sorting, index i no
			// longer corresponds to attrs[i].
			defer for entry in sorted {
				if entry.owned {
					delete(entry.printed)
				}
			}
			sort.quick_sort_proc(sorted, proc(x, y: Sorted_Attr) -> int {
				return strings.compare(x.printed, y.printed)
			})
			for attr in sorted {
				write_indent(b, depth + 1)
				strings.write_string(b, attr.printed)
				strings.write_string(b, `="`)
				strings.write_string(b, attr.value)
				strings.write_string(b, "\"\n")
			}
		}
	case .Text:
		strings.write_byte(b, '"')
		strings.write_string(b, node_text(doc, ref))
		strings.write_string(b, "\"\n")
	case .Comment:
		strings.write_string(b, "<!-- ")
		strings.write_string(b, node_text(doc, ref))
		strings.write_string(b, " -->\n")
	case .Processing_Instruction:
		strings.write_string(b, "<?")
		strings.write_string(b, node_name(doc, ref))
		strings.write_byte(b, ' ')
		strings.write_string(b, node_text(doc, ref))
		strings.write_string(b, "?>\n")
	case .Doctype:
		strings.write_string(b, "<!DOCTYPE ")
		strings.write_string(b, node_text(doc, ref))
		pub, sys := "", ""
		if ref == doc.doctype {
			pub = doc.doctype_public
			sys = doc.doctype_system
		}
		if pub != "" || sys != "" {
			strings.write_string(b, ` "`)
			strings.write_string(b, pub)
			strings.write_string(b, `" "`)
			strings.write_string(b, sys)
			strings.write_byte(b, '"')
		}
		strings.write_string(b, ">\n")
	}
	it := node_children(doc, ref)
	for child in next(&it) {
		serialize_node(b, doc, child, depth + 1)
	}
}
