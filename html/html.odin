package html

/*
	Porcelain package: the ergonomic front door to the library.

	Everything here is an alias into the lower layers. Import this package
	for normal usage; import ../tokenizer or ../parser directly for low-level
	control over tokenization or document construction.
*/

import "../parser"

// Document model.
Document      :: parser.Document
Node          :: parser.Node
Node_Ref      :: parser.Node_Ref
Node_Kind     :: parser.Node_Kind
Attribute     :: parser.Attribute
Attribute_Ref :: parser.Attribute_Ref
Node_Children :: parser.Node_Children

// Parsing and lifetime.
parse           :: parser.parse
parse_bytes     :: parser.parse_bytes
Parse_Options   :: parser.Parse_Options
Sniff_Options   :: parser.Sniff_Options
Encoding        :: parser.Encoding
parse_fragment  :: parser.parse_fragment
document_delete :: parser.document_delete

// Node accessors.
node_name         :: parser.node_name
node_kind         :: parser.node_kind
node_text         :: parser.node_text
node_parent       :: parser.node_parent
node_first_child  :: parser.node_first_child
node_last_child   :: parser.node_last_child
node_next_sibling :: parser.node_next_sibling
node_prev_sibling :: parser.node_prev_sibling
node_child_count  :: parser.node_child_count
node_children     :: parser.node_children
next              :: proc {
	parser.next,
	query_iter_next,
}
node_attr         :: parser.node_attr
node_attrs        :: parser.node_attrs
node_has_attr     :: parser.node_has_attr
