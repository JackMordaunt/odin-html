package html

import "core:testing"

@(private = "file")
expect_simple :: proc(t: ^testing.T, got: Simple, want: Simple, loc := #caller_location) {
	testing.expect_value(t, got.kind, want.kind, loc = loc)
	testing.expect_value(t, got.name, want.name, loc = loc)
	testing.expect_value(t, got.value, want.value, loc = loc)
	testing.expect_value(t, got.nth, want.nth, loc = loc)
}

@(test)
test_selector_universal :: proc(t: ^testing.T) {
	defer free_all()
	sel, err := selector_compile("*")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	testing.expect_value(t, len(sel.complexes), 1)
	simples := sel.complexes[0].compounds[0].simples
	testing.expect_value(t, len(simples), 1)
	expect_simple(t, simples[0], Simple{kind = .Universal})
}

@(test)
test_selector_universal_in_chain :: proc(t: ^testing.T) {
	defer free_all()
	sel, err := selector_compile("div > * .item")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	cx := sel.complexes[0]
	testing.expect_value(t, len(cx.compounds), 3)
	expect_simple(t, cx.compounds[1].simples[0], Simple{kind = .Universal})
}

@(test)
test_selector_single_tag :: proc(t: ^testing.T) {
	defer free_all()
	sel, err := selector_compile("div")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	testing.expect_value(t, len(sel.complexes), 1)
	testing.expect_value(t, len(sel.complexes[0].compounds), 1)
	testing.expect_value(t, len(sel.complexes[0].combinators), 0)

	simples := sel.complexes[0].compounds[0].simples
	testing.expect_value(t, len(simples), 1)
	expect_simple(t, simples[0], Simple{kind = .Tag, name = "div"})
}

@(test)
test_selector_compound :: proc(t: ^testing.T) {
	defer free_all()
	sel, err := selector_compile("li.item#x[href][type=text]:nth-child(2)")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	testing.expect_value(t, len(sel.complexes), 1)
	testing.expect_value(t, len(sel.complexes[0].compounds), 1)

	simples := sel.complexes[0].compounds[0].simples
	testing.expect_value(t, len(simples), 6)
	if len(simples) != 6 {
		return
	}
	expect_simple(t, simples[0], Simple{kind = .Tag, name = "li"})
	expect_simple(t, simples[1], Simple{kind = .Class, name = "item"})
	expect_simple(t, simples[2], Simple{kind = .Id, name = "x"})
	expect_simple(t, simples[3], Simple{kind = .Attr_Exists, name = "href"})
	expect_simple(t, simples[4], Simple{kind = .Attr_Equals, name = "type", value = "text"})
	expect_simple(t, simples[5], Simple{kind = .Nth_Child, nth = 2})
}

@(test)
test_selector_combinators :: proc(t: ^testing.T) {
	defer free_all()
	sel, err := selector_compile("a b > c + d ~ e")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	testing.expect_value(t, len(sel.complexes), 1)

	cx := sel.complexes[0]
	testing.expect_value(t, len(cx.compounds), 5)
	testing.expect_value(t, len(cx.combinators), 4)
	if len(cx.combinators) != 4 {
		return
	}
	testing.expect_value(t, cx.combinators[0], Combinator.Descendant)
	testing.expect_value(t, cx.combinators[1], Combinator.Child)
	testing.expect_value(t, cx.combinators[2], Combinator.Adjacent)
	testing.expect_value(t, cx.combinators[3], Combinator.Sibling)

	for compound, i in cx.compounds {
		testing.expect_value(t, len(compound.simples), 1)
		want := []string{"a", "b", "c", "d", "e"}
		expect_simple(t, compound.simples[0], Simple{kind = .Tag, name = want[i]})
	}
}

@(test)
test_selector_group :: proc(t: ^testing.T) {
	defer free_all()
	sel, err := selector_compile("h1, .item , #main")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	testing.expect_value(t, len(sel.complexes), 3)
	if len(sel.complexes) != 3 {
		return
	}
	expect_simple(t, sel.complexes[0].compounds[0].simples[0], Simple{kind = .Tag, name = "h1"})
	expect_simple(t, sel.complexes[1].compounds[0].simples[0], Simple{kind = .Class, name = "item"})
	expect_simple(t, sel.complexes[2].compounds[0].simples[0], Simple{kind = .Id, name = "main"})
}

@(test)
test_selector_attr_values :: proc(t: ^testing.T) {
	defer free_all()

	// Double quotes: value may contain non-ident bytes and spaces.
	dq, dq_err := selector_compile(`[href="/x y/z"]`)
	defer selector_delete(&dq)
	testing.expect(t, dq_err.message == "")
	expect_simple(
		t,
		dq.complexes[0].compounds[0].simples[0],
		Simple{kind = .Attr_Equals, name = "href", value = "/x y/z"},
	)

	// Single quotes.
	sq, sq_err := selector_compile(`[title='a "b" c']`)
	defer selector_delete(&sq)
	testing.expect(t, sq_err.message == "")
	expect_simple(
		t,
		sq.complexes[0].compounds[0].simples[0],
		Simple{kind = .Attr_Equals, name = "title", value = `a "b" c`},
	)

	// Whitespace inside the brackets is tolerated.
	ws, ws_err := selector_compile("[ type = text ]")
	defer selector_delete(&ws)
	testing.expect(t, ws_err.message == "")
	expect_simple(
		t,
		ws.complexes[0].compounds[0].simples[0],
		Simple{kind = .Attr_Equals, name = "type", value = "text"},
	)
}

@(test)
test_selector_nth_child_parsing :: proc(t: ^testing.T) {
	defer free_all()

	sel, err := selector_compile(":nth-child( 12 )")
	defer selector_delete(&sel)

	testing.expect(t, err.message == "")
	expect_simple(t, sel.complexes[0].compounds[0].simples[0], Simple{kind = .Nth_Child, nth = 12})
}

@(test)
test_selector_invalid :: proc(t: ^testing.T) {
	defer free_all()

	invalid := []string {
		"", // empty
		"   ", // only spaces
		"div >", // dangling combinator
		"> div", // leading combinator
		"div,", // dangling comma
		",div", // leading comma
		"div,,p", // empty group member
		".", // class with no name
		"#", // id with no name
		"[]", // attr with no name
		"[=x]", // attr value with no name
		"[href", // unterminated attr
		"[href=]", // missing attr value
		`[href="x]`, // unterminated quote
		":nth-child", // missing parens
		":nth-child()", // missing number
		":nth-child(x)", // non-numeric
		":nth-child(2", // unterminated parens
		":hover", // unsupported pseudo
		"div & p", // unknown combinator character
	}

	for src in invalid {
		sel, err := selector_compile(src)
		testing.expectf(t, err.message != "", "selector %q should fail to compile", src)
		// Failure must return an empty selector (nothing for the caller to free).
		testing.expectf(t, sel.complexes == nil, "selector %q leaked a partial tree", src)
	}
}

@(test)
test_selector_delete_idempotent :: proc(t: ^testing.T) {
	defer free_all()

	sel, err := selector_compile("div > p, span.x")
	testing.expect(t, err.message == "")

	selector_delete(&sel)
	testing.expect_value(t, len(sel.complexes), 0)
	selector_delete(&sel) // double delete must be safe
}
