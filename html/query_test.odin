package html

import "core:testing"

// expect_ids asserts the refs resolve to elements whose id attribute matches
// `want`, in order.
@(private = "file")
expect_ids :: proc(t: ^testing.T, doc: ^Document, refs: []Node_Ref, want: []string, loc := #caller_location) {
	testing.expect_value(t, len(refs), len(want), loc = loc)
	if len(refs) != len(want) {
		return
	}
	for ref, i in refs {
		id, _ := node_attr(doc, ref, "id")
		testing.expect_value(t, id, want[i], loc = loc)
	}
}

@(test)
test_query_universal :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><p>x</p><br></div>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "*")
	defer delete(refs)

	// Every element, including the synthetic html/head/body; never text nodes.
	testing.expect_value(t, len(refs), 6)
	for ref in refs {
		testing.expect_value(t, node_kind(&doc, ref), Node_Kind.Element)
	}
}

@(test)
test_query_universal_child :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li></ul><p><b id="deep">x</b></p>`)
	defer document_delete(&doc)

	// Any element that is a child of ul.
	refs, _ := query(&doc, "ul > *")
	defer delete(refs)
	expect_ids(t, &doc, refs, {"a"})

	// Grandchildren of the root via universal middle hop.
	deep, _ := query(&doc, "p *")
	defer delete(deep)
	expect_ids(t, &doc, deep, {"deep"})
}

@(test)
test_query_tag :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li>one</li><li>two</li><li>three</li></ul>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "li")
	defer delete(refs)

	testing.expect_value(t, len(refs), 3)
	for ref in refs {
		testing.expect_value(t, node_name(&doc, ref), "li")
	}
}

@(test)
test_query_tag_case_insensitive :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<DIV></DIV>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "div")
	defer delete(refs)

	testing.expect_value(t, len(refs), 1)
}

@(test)
test_query_class :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a" class="item hot">x</li><li id="b" class="item">y</li></ul>`)
	defer document_delete(&doc)

	items, _ := query(&doc, ".item")
	defer delete(items)
	expect_ids(t, &doc, items, {"a", "b"})

	hot, _ := query(&doc, ".hot")
	defer delete(hot)
	expect_ids(t, &doc, hot, {"a"})

	both, _ := query(&doc, ".item.hot")
	defer delete(both)
	expect_ids(t, &doc, both, {"a"})
}

@(test)
test_query_id :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div id="main"><p id="intro">hi</p></div>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "#intro")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"intro"})
	testing.expect_value(t, node_name(&doc, refs[0]), "p")
}

@(test)
test_query_attr_exists :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<p><a id="a" href="/x">x</a><a id="b">y</a></p>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "[href]")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"a"})
}

@(test)
test_query_attr_equals :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<form><input id="a" type="text"><input id="b" type="submit"></form>`)
	defer document_delete(&doc)

	bare, _ := query(&doc, "[type=text]")
	defer delete(bare)
	expect_ids(t, &doc, bare, {"a"})

	quoted, _ := query(&doc, `input[type="submit"]`)
	defer delete(quoted)
	expect_ids(t, &doc, quoted, {"b"})
}

@(test)
test_query_attr_equals_quoted_value :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<p><a id="a" href="/x/y">x</a></p>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, `a[href="/x/y"]`)
	defer delete(refs)

	expect_ids(t, &doc, refs, {"a"})
}

@(test)
test_query_descendant :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><p><span id="deep">x</span></p></div><span id="outside">y</span>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "div span")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"deep"})
}

@(test)
test_query_child :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><span id="direct">x</span><p><span id="deep">y</span></p></div>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "div > span")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"direct"})
}

@(test)
test_query_adjacent_sibling :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li><li id="b">2</li><li id="c">3</li></ul>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "li + li")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"b", "c"})
}

@(test)
test_query_general_sibling :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><h1 id="h">t</h1><p id="a">1</p><span>s</span><p id="b">2</p></div>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "h1 ~ p")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"a", "b"})
}

@(test)
test_query_group :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><h1 id="h">t</h1><p id="p">1</p><span id="s">2</span></div>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "h1, span")
	defer delete(refs)

	// Document order, not group order.
	expect_ids(t, &doc, refs, {"h", "s"})
}

@(test)
test_query_nth_child :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li><li id="b">2</li><li id="c">3</li></ul>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "li:nth-child(2)")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"b"})
}

@(test)
test_query_nth_child_skips_text_nodes :: proc(t: ^testing.T) {
	defer free_all()
	// Text between elements must not shift element positions.
	doc := parse(`<ul> <li id="a">1</li> <li id="b">2</li> </ul>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "li:nth-child(2)")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"b"})
}

@(test)
test_query_first_and_last_child :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li><li id="b">2</li><li id="c">3</li></ul>`)
	defer document_delete(&doc)

	head, _ := query(&doc, "li:first-child")
	defer delete(head)
	expect_ids(t, &doc, head, {"a"})

	tail, _ := query(&doc, "li:last-child")
	defer delete(tail)
	expect_ids(t, &doc, tail, {"c"})
}

@(test)
test_query_compound_with_combinator :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(
		`<ul class="menu"><li class="item" id="a">1</li></ul>` +
		`<ul><li class="item" id="b">2</li></ul>`,
	)
	defer document_delete(&doc)

	refs, _ := query(&doc, "ul.menu > li.item")
	defer delete(refs)

	expect_ids(t, &doc, refs, {"a"})
}

@(test)
test_query_no_match :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><p>hi</p></div>`)
	defer document_delete(&doc)

	refs, _ := query(&doc, "table")
	defer delete(refs)

	testing.expect_value(t, len(refs), 0)
}

@(test)
test_query_invalid_selector :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><p>hi</p></div>`)
	defer document_delete(&doc)

	invalid := []string{"", "div >", "[=x]", ":nth-child(x)", "..a", "div,,p", ":hover"}
	for sel in invalid {
		refs, qerr := query(&doc, sel)
		testing.expectf(t, qerr.message != "", "selector %q should not parse", sel)
		testing.expectf(t, refs == nil, "selector %q should return no refs on parse failure", sel)
	}
}

@(test)
test_query_first :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li><li id="b">2</li></ul>`)
	defer document_delete(&doc)

	ref, ok, _ := first(&doc, "li")
	testing.expect(t, ok)
	id, _ := node_attr(&doc, ref, "id")
	testing.expect_value(t, id, "a")

	_, missing_ok, _ := first(&doc, "table")
	testing.expect(t, !missing_ok)
}

@(test)
test_query_prefix_class :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div id="a" class="filter-by-text">x</div><div id="b" class="filter">y</div>`)
	defer document_delete(&doc)

	// Every keystroke of ".filter-by-text" keeps matching along the way.
	partials := []string{".f", ".filter", ".filter-", ".filter-by-te", ".filter-by-text"}
	for partial, i in partials {
		refs, _ := query(&doc, partial, .Prefix)
		defer delete(refs)
		want := []string{"a", "b"} if i < 2 else []string{"a"}
		expect_ids(t, &doc, refs, want)
	}

	// Exact mode is unchanged: the partial matches nothing.
	strict, _ := query(&doc, ".filter-by", .Exact)
	defer delete(strict)
	testing.expect_value(t, len(strict), 0)
}

@(test)
test_query_prefix_tag_id_attr :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<section id="main-panel"><span data-role="button-primary">x</span></section>`)
	defer document_delete(&doc)

	tag, _ := query(&doc, "sec", .Prefix)
	defer delete(tag)
	expect_ids(t, &doc, tag, {"main-panel"})

	// Tag prefix stays case-insensitive.
	tag_fold, _ := query(&doc, "SEC", .Prefix)
	defer delete(tag_fold)
	testing.expect_value(t, len(tag_fold), 1)

	id, _ := query(&doc, "#main", .Prefix)
	defer delete(id)
	expect_ids(t, &doc, id, {"main-panel"})

	attr, _ := query(&doc, "[data-]", .Prefix)
	defer delete(attr)
	testing.expect_value(t, len(attr), 1)
	testing.expect_value(t, node_name(&doc, attr[0]), "span")

	attr_val, _ := query(&doc, "[data-role=button]", .Prefix)
	defer delete(attr_val)
	testing.expect_value(t, len(attr_val), 1)
}

@(test)
test_query_prefix_structure_stays_exact :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a" class="item">1</li><li id="b" class="item">2</li></ul>`)
	defer document_delete(&doc)

	// Combinators and pseudo-classes are structural: prefix mode narrows
	// names but never loosens structure.
	refs, _ := query(&doc, "ul > .it:first-child", .Prefix)
	defer delete(refs)
	expect_ids(t, &doc, refs, {"a"})
}

@(test)
test_query_iter :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li><li id="b">2</li><li id="c">3</li></ul>`)
	defer document_delete(&doc)

	// Iterator agrees with the slice variant, in order.
	want, _ := query(&doc, "li")
	defer delete(want)

	it, it_err := query_iter(&doc, "li")
	testing.expect(t, it_err.message == "")
	got: [dynamic]Node_Ref
	defer delete(got)
	for ref in next(&it) {
		append(&got, ref)
	}

	testing.expect_value(t, len(got), len(want))
	for ref, i in got {
		testing.expect_value(t, ref, want[i])
	}
}

@(test)
test_query_iter_early_stop :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<ul><li id="a">1</li><li id="b">2</li></ul>`)
	defer document_delete(&doc)

	// Abandon after the first match; explicit delete must not leak
	// (the test runner's memory tracking fails the test on leaks).
	it, it_err := query_iter(&doc, "li")
	testing.expect(t, it_err.message == "")
	defer query_iter_delete(&it)

	ref, ok := next(&it)
	testing.expect(t, ok)
	id, _ := node_attr(&doc, ref, "id")
	testing.expect_value(t, id, "a")
}

@(test)
test_query_iter_exhaustion_is_terminal :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><p id="only">x</p></div>`)
	defer document_delete(&doc)

	it, it_err := query_iter(&doc, "p")
	testing.expect(t, it_err.message == "")
	_, ok := next(&it)
	testing.expect(t, ok)

	// Exhausted: keeps returning false, and double-delete is safe.
	_, ok = next(&it)
	testing.expect(t, !ok)
	_, ok = next(&it)
	testing.expect(t, !ok)
	query_iter_delete(&it)
}

@(test)
test_query_iter_invalid_selector :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><p>x</p></div>`)
	defer document_delete(&doc)

	it, it_err := query_iter(&doc, "div >")
	testing.expect(t, it_err.message != "")
	_, ok := next(&it)
	testing.expect(t, !ok)
}

@(test)
test_query_whitespace_around_combinators :: proc(t: ^testing.T) {
	defer free_all()
	doc := parse(`<div><span id="direct">x</span></div>`)
	defer document_delete(&doc)

	tight, _ := query(&doc, "div>span")
	defer delete(tight)
	expect_ids(t, &doc, tight, {"direct"})

	loose, _ := query(&doc, "div   >   span")
	defer delete(loose)
	expect_ids(t, &doc, loose, {"direct"})
}
