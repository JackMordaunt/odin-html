package html

import "core:testing"

// Expected describes a node in the tree for test assertions.
Expected :: struct {
	kind:  Node_Kind,
	name:  string, // for Element
	text:  string, // for Text/Comment/Doctype
	attrs: []Attr_Expect, // optional
}

Attr_Expect :: struct {
	name:  string,
	value: string,
}

// collect_dfs collects node indices in depth-first pre-order starting at `root`.
collect_dfs :: proc(doc: ^Document, root: Node_Ref) -> []Node_Ref {
	out: [dynamic]Node_Ref
	defer delete(out)
	visit_dfs(doc, root, &out)
	return out[:]
}

visit_dfs :: proc(doc: ^Document, i: Node_Ref, out: ^[dynamic]Node_Ref) {
	append(out, i)
	child := doc.nodes.first_child[i]
	for child != -1 {
		visit_dfs(doc, child, out)
		child = doc.nodes.next_sibling[child]
	}
}

// assert_dfs walks the document depth-first from root (index 0) and asserts
// each node matches the `want` slice in order.
assert_dfs :: proc(t: ^testing.T, doc: ^Document, want: []Expected) {
	order := collect_dfs(doc, 0)

	for i, node_idx in order {
		if i >= len(want) {
			testing.expectf(t, false, "got %d nodes, expected %d", len(order), len(want))
			return
		}
		w := want[i]
		k := doc.nodes.kind[node_idx]

		testing.expect_value(t, k, w.kind)
		if k == .Element {
			testing.expect_value(t, doc.nodes.name[node_idx], w.name)
		} else {
			testing.expect_value(t, doc.nodes.text[node_idx], w.text)
		}

		for attr in w.attrs {
			val, ok := node_attr(doc, node_idx, attr.name)
			testing.expect(t, ok)
			testing.expect_value(t, val, attr.value)
		}
	}

	if len(order) != len(want) {
		testing.expectf(t, false, "got %d nodes, expected %d", len(order), len(want))
	}
}

// Port of the original parser tests, adapted to the DOD arena model.
// Each test parses input and asserts the depth-first node order.

@(test)
test_parse_doctype :: proc(t: ^testing.T) {
	text := "<!DOCTYPE html>"
	want := []Expected{
		{kind = .Element, name = "html"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_doctype_2 :: proc(t: ^testing.T) {
	text := "<!DOCTYPE html><html><body><div>foo</div></body></html>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "body"},
		{kind = .Element, name = "div"},
		{kind = .Text, text = "foo"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_single_tag :: proc(t: ^testing.T) {
	text := "<button />"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "button"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_single_tag_with_attribute :: proc(t: ^testing.T) {
	text := `<button class=".style"/>`
	want := []Expected{
		{kind = .Element, name = "html"},
		{
			kind = .Element, name = "button",
			attrs = {
				{name = "class", value = ".style"},
			},
		},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_single_tag_with_attributes :: proc(t: ^testing.T) {
	text := `<button class=".style" attribute foo="bar" data-form/>`
	want := []Expected{
		{kind = .Element, name = "html"},
		{
			kind = .Element, name = "button",
			attrs = {
				{name = "class", value = ".style"},
				{name = "attribute", value = ""},
				{name = "foo", value = "bar"},
				{name = "data-form", value = ""},
			},
		},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_nested_tags :: proc(t: ^testing.T) {
	text := "<ul><li>one</li><li>two</li><li>three</li></ul>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "ul"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = "one"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = "two"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = "three"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_raw_text :: proc(t: ^testing.T) {
	text := "<ul><li> one < two < three </li></ul>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "ul"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = " one < two < three "},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_invalid_tag :: proc(t: ^testing.T) {
	text := "<ul><li> one <two three </li></ul>"
	// <two three> is malformed: "three" becomes a boolean attribute on <two>.
	// </li> is consumed by the attributes loop (best-effort recovery).
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "ul"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = " one "},
		{kind = .Element, name = "two"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_explicit_html_tag :: proc(t: ^testing.T) {
	text := "<html><ul><li>one</li><li>two</li><li>three</li></ul></html>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "ul"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = "one"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = "two"},
		{kind = .Element, name = "li"},
		{kind = .Text, text = "three"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

// --- new tests for DOD features ----------------------------------------

@(test)
test_parse_void_element :: proc(t: ^testing.T) {
	text := "<div><br><p>hi</p></div>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "div"},
		{kind = .Element, name = "br"},
		{kind = .Element, name = "p"},
		{kind = .Text, text = "hi"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)

	// br should have no children.
	br_idx := doc.nodes.first_child[doc.nodes.first_child[0]]
	testing.expect_value(t, doc.nodes.child_count[br_idx], 0)
	testing.expect_value(t, doc.nodes.first_child[br_idx], -1)
}

@(test)
test_parse_self_closing :: proc(t: ^testing.T) {
	text := "<div><img src=\"x.png\"/></div>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "div"},
		{kind = .Element, name = "img"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)

	// img should have no children and the src attribute.
	div_idx := doc.nodes.first_child[0]
	img_idx := doc.nodes.first_child[div_idx]
	testing.expect_value(t, doc.nodes.child_count[img_idx], 0)

	val, ok := node_attr(&doc, img_idx, "src")
	testing.expect(t, ok)
	testing.expect_value(t, val, "x.png")
}

@(test)
test_parse_raw_text_element :: proc(t: ^testing.T) {
	text := "<script>if (a < b) { c = \"<div>\"; }</script>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "script"},
		{kind = .Text, text = "if (a < b) { c = \"<div>\"; }"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_comment :: proc(t: ^testing.T) {
	text := "<div><!-- hello --></div>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "div"},
		{kind = .Comment, text = " hello "},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

@(test)
test_parse_sibling_links :: proc(t: ^testing.T) {
	text := "<ul><li>a</li><li>b</li><li>c</li></ul>"
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)

	// root (0) -> ul (1) -> li(2), li(4), li(6)
	ul_idx := doc.nodes.first_child[0]

	first := doc.nodes.first_child[ul_idx]
	testing.expect_value(t, doc.nodes.name[first], "li")

	second := doc.nodes.next_sibling[first]
	testing.expect_value(t, doc.nodes.name[second], "li")
	testing.expect_value(t, doc.nodes.prev_sibling[second], first)

	third := doc.nodes.next_sibling[second]
	testing.expect_value(t, doc.nodes.name[third], "li")
	testing.expect_value(t, doc.nodes.prev_sibling[third], second)
	testing.expect_value(t, doc.nodes.next_sibling[third], -1)
	testing.expect_value(t, doc.nodes.last_child[ul_idx], third)
	testing.expect_value(t, doc.nodes.child_count[ul_idx], 3)
}

@(test)
test_parse_parent_links :: proc(t: ^testing.T) {
	text := "<div><p>hi</p></div>"
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)

	// root(0) -> div(1) -> p(2) -> text(3)
	div_idx := doc.nodes.first_child[0]
	testing.expect_value(t, doc.nodes.parent[div_idx], 0)

	p_idx := doc.nodes.first_child[div_idx]
	testing.expect_value(t, doc.nodes.parent[p_idx], div_idx)

	text_idx := doc.nodes.first_child[p_idx]
	testing.expect_value(t, doc.nodes.parent[text_idx], p_idx)
	testing.expect_value(t, doc.nodes.kind[text_idx], Node_Kind.Text)
}

@(test)
test_parse_node_children :: proc(t: ^testing.T) {
	text := "<ul><li>a</li><li>b</li></ul>"
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)

	ul_ref := doc.nodes.first_child[0]

	it := node_children(&doc, ul_ref)
	count := 0
	for child in next(&it) {
		count += 1
		testing.expect_value(t, doc.nodes.name[child], "li")
	}
	testing.expect_value(t, count, 2)
}

@(test)
test_parse_header :: proc(t: ^testing.T) {
	text := "<h1>My header</h1>"
	want := []Expected{
		{kind = .Element, name = "html"},
		{kind = .Element, name = "h1"},
		{kind = .Text, text = "My header"},
	}
	defer free_all()

	doc := parse(text)
	defer document_delete(&doc)
	assert_dfs(t, &doc, want)
}

