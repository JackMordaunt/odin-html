package html

/*
	This parsing logic DOES NOT attempt to validate the DOM object model;
	<head> and <body> tags are not generated, nor are tables validated. 

	Instead this logic gives a tree that literally describes the tags provided, 
	with the exception that the root tag is always <html>.

	The parsing algorithm is a simple recursive descent. 
*/

import "core:log"
import "core:strings"
import "core:testing"

parse :: proc(text: string) -> Document {
	l: Lexer
	l.source = text
	return _parse_document(&l)
}

@(private = "file")
_parse_document :: proc(l: ^Lexer) -> (doc: Document) {
	doc.preamble = _parse_preamble(l)
	doc.root.name = "html"
	doc.root.children = _parse_children(l)
	return
}

@(private = "file")
_parse_preamble :: proc(l: ^Lexer) -> (s: string) {
	for {
		t, ok := lexer_peek_token(l)
		if !ok {
			break
		}
		if token_kind(t) == .Tag_Start {
			break
		}
		s = l.source[0:t.end + 1]
		lexer_next(l)
	}
	return
}

@(private = "file")
_parse_attributes :: proc(l: ^Lexer, t: Token) -> (attrs: [dynamic]Attribute) {
	// iterate fields split on space, assign, and quotes
	// basically need to figure out what is an attribute name and what is an attribute value
	return
}

@(private = "file")
_parse_children :: proc(l: ^Lexer) -> (ch: [dynamic]Node) {
	for token in lexer_next(l) {
		#partial switch token.kind {
		case .Text:
			append(&ch, Node_Text{text = token_lookup(token, l.source)})
		case .Tag_Start:
			node: Node_Tag
			node.name = token_lookup(token, l.source)
			node.attributes = _parse_attributes(l, token)
			if node.name == "html" {
				continue
			}
			node.children = _parse_children(l)
			append(&ch, node)
		// case .Close_Tag_Start:
		// 	if _, ok := lexer_expect(l, .Tag_End); !ok {
		// 		log.errorf("expected tag end after tag identifier")
		// 		return
		// 	}
		// 	return
		case:
			log.errorf("unexpected token while parsing text and nodes: %v", token)
		}
	}
	return
}

@(test)
test_parse_doctype :: proc(t: ^testing.T) {
	text := "<!DOCTYPE html>"

	want := []Node{Node_Tag{name = "html"}}

	_test_parse(t, text, want)
}

@(test)
test_parse_doctype_2 :: proc(t: ^testing.T) {
	text := "<!DOCTYPE html><html><body><div>foo</div></body></html>"

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag{name = "body"},
		Node_Tag{name = "div"},
		Node_Text{text = "foo"},
	}

	_test_parse(t, text, want)
}

@(test)
test_parse_single_tag :: proc(t: ^testing.T) {
	text := "<button />"

	want := []Node{Node_Tag{name = "html"}, Node_Tag{name = "button"}}

	_test_parse(t, text, want)
}

@(test)
test_parse_single_tag_with_attribute :: proc(t: ^testing.T) {
	text := `<button class=".style"/>`

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag {
			name = "button",
			attributes = [dynamic]Attribute{{name = "class", value = ".style"}},
		},
	}

	_test_parse(t, text, want)
}

@(test)
test_parse_single_tag_with_attributes :: proc(t: ^testing.T) {
	text := `<button class=".style" attribute foo="bar" data-form/>`

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag {
			name = "button",
			attributes = [dynamic]Attribute {
				{name = "class", value = ".style"},
				{name = "attribute", value = ""},
				{name = "foo", value = "bar"},
				{name = "data-form", value = ""},
			},
		},
	}

	_test_parse(t, text, want)
}

@(test)
test_parse_nested_tags :: proc(t: ^testing.T) {
	text := "<ul><li>one</li><li>two</li><li>three</li></ul>"

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag{name = "ul"},
		Node_Tag{name = "li"},
		Node_Text{text = "one"},
		Node_Tag{name = "li"},
		Node_Text{text = "two"},
		Node_Tag{name = "li"},
		Node_Text{text = "three"},
	}

	_test_parse(t, text, want)
}

@(test)
test_parse_raw_text :: proc(t: ^testing.T) {
	text := "<ul><li> one < two < three </li></ul>"

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag{name = "ul"},
		Node_Tag{name = "li"},
		Node_Text{text = " one < two < three "},
	}

	_test_parse(t, text, want)
}

@(test)
test_parse_invalid_tag :: proc(t: ^testing.T) {
	text := "<ul><li> one <two three </li></ul>"

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag{name = "ul"},
		Node_Tag{name = "li"},
		Node_Text{text = " one "},
		Node_Tag{name = "two"},
		Node_Text{text = " three "},
	}

	_test_parse(t, text, want)
}

@(test)
test_parse_explicit_html_tag :: proc(t: ^testing.T) {
	text := "<html><ul><li>one</li><li>two</li><li>three</li></ul></html>"

	want := []Node {
		Node_Tag{name = "html"},
		Node_Tag{name = "ul"},
		Node_Tag{name = "li"},
		Node_Text{text = "one"},
		Node_Tag{name = "li"},
		Node_Text{text = "two"},
		Node_Tag{name = "li"},
		Node_Text{text = "three"},
	}

	_test_parse(t, text, want)
}

_test_parse :: proc(t: ^testing.T, text: string, want: []Node) {
	defer free_all()

	doc := parse(text)

	it := node_iterator_from_document(doc)

	ii: int
	for node in node_iterator_depth_first(&it) {
		defer ii += 1
		if ii >= len(want) {
			continue
		}
		want := want[ii]
		switch node in node {
		case Node_Tag:
			#partial switch want in want {
			case Node_Tag:
				testing.expect_value(t, node.name, want.name)
			case:
				log.errorf("got %q, want %q", node_to_string(node), node_to_string(want))
			}
		case Node_Text:
			#partial switch want in want {
			case Node_Text:
				testing.expect_value(t, node.text, want.text)
			case:
				log.errorf("got %q, want %q", node_to_string(node), node_to_string(want))
			}
		}
	}
}

