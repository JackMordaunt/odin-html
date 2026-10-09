package html

import "core:strings"
import "core:testing"

@(private = "file")
render_first :: proc(doc: ^Document, selector: string, sb: ^strings.Builder) -> bool {
	ref, ok, _ := first(doc, selector)
	if !ok {
		return false
	}
	render_html(doc, ref, sb)
	return true
}

@(test)
test_render_element :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div id="a"><p>hi</p><!--c--></div>`)
	defer document_delete(&doc)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	testing.expect(t, render_first(&doc, "div", &sb))
	testing.expect_value(t, strings.to_string(sb), `<div id="a"><p>hi</p><!--c--></div>`)
}

@(test)
test_render_void_element :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><br><img src="x.png"/></div>`)
	defer document_delete(&doc)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	testing.expect(t, render_first(&doc, "div", &sb))
	testing.expect_value(t, strings.to_string(sb), `<div><br><img src="x.png"></div>`)
}

@(test)
test_render_boolean_attribute :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<input type="checkbox" checked>`)
	defer document_delete(&doc)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	testing.expect(t, render_first(&doc, "input", &sb))
	testing.expect_value(t, strings.to_string(sb), `<input type="checkbox" checked>`)
}

@(test)
test_render_single_quoted_attr_normalized :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<a href='/x'>y</a>`)
	defer document_delete(&doc)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	testing.expect(t, render_first(&doc, "a", &sb))
	testing.expect_value(t, strings.to_string(sb), `<a href="/x">y</a>`)
}

@(test)
test_render_nested_match :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li>one</li><li>two</li></ul>`)
	defer document_delete(&doc)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	testing.expect(t, render_first(&doc, "li", &sb))
	testing.expect_value(t, strings.to_string(sb), `<li>one</li>`)
}

@(test)
test_text_content :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div>a<p>b<span>c</span></p><!--skip-->d</div>`)
	defer document_delete(&doc)

	ref, ok, _ := first(&doc, "div")
	testing.expect(t, ok)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	text_content(&doc, ref, &sb)
	testing.expect_value(t, strings.to_string(sb), "abcd")
}

@(test)
test_text_content_empty :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><br></div>`)
	defer document_delete(&doc)

	ref, ok, _ := first(&doc, "div")
	testing.expect(t, ok)

	sb: strings.Builder
	defer strings.builder_destroy(&sb)

	text_content(&doc, ref, &sb)
	testing.expect_value(t, strings.to_string(sb), "")
}
