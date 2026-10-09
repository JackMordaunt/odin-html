package parser

import "core:strings"
import "core:testing"

// tree_test.odin — baseline tests over the html5lib-style tree serialization
// in serialize.odin.
//
// Hand-written trees for the tree construction behaviors the html5lib corpus
// exercises in bulk: implied <html>/<head>/<body>, auto-closing of <p>, <li>,
// <dd>/<dt>, <option>, headings, and head-content placement.

// check_tree parses `input`, serializes the resulting tree, and compares it
// against `want` (a slice of expected lines, each INCLUDING the `| ` prefix
// but NOT a trailing newline). The comparison accounts for the single
// trailing newline that serialize_tree appends after the last line.
check_tree :: proc(t: ^testing.T, input: string, want: []string, loc := #caller_location) {
	doc := parse(input)
	defer document_delete(&doc)
	got := serialize_tree(&doc, 0)
	defer delete(got)
	want_joined := strings.join(want, "\n") or_else ""
	defer delete(want_joined)
	// serialize_tree appends a '\n' after every line, including the last;
	// trim it so the comparison is against the joined expected lines.
	got_trimmed := got[:len(got)-1]
	if got_trimmed != want_joined {
		testing.expectf(t, false, "tree mismatch:\n--- got ---\n%s\n--- want ---\n%s",
			got_trimmed, want_joined, loc = loc)
	}
}

// --- baseline trees --------------------------------------------------------

@(test)
test_tree_baseline_p_nesting :: proc(t: ^testing.T) {
	// After auto-closing, the second <p> is a sibling of the first, not a
	// child: <p> auto-closes an open <p>.
	check_tree(t, "<p>one<p>two", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <p>`,
		`|       "one"`,
		`|     <p>`,
		`|       "two"`,
	})
}

@(test)
test_tree_baseline_li_nesting :: proc(t: ^testing.T) {
	// After auto-closing, the second <li> is a sibling of the first.
	check_tree(t, "<ul><li>one<li>two</ul>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <ul>`,
		`|       <li>`,
		`|         "one"`,
		`|       <li>`,
		`|         "two"`,
	})
}

@(test)
test_tree_baseline_implied_html :: proc(t: ^testing.T) {
	// A synthetic <html> root is created with implied <head> and <body>;
	// <p> lands in the implied <body>.
	check_tree(t, "<p>hello", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <p>`,
		`|       "hello"`,
	})
}

@(test)
test_tree_baseline_explicit :: proc(t: ^testing.T) {
	// An explicit <html> is consumed as the root; <head> and <body> are
	// adopted as the implied nodes and parsed as written.
	check_tree(t, "<html><head><title>T</title></head><body><p>Hi</p></body></html>", []string{
		`| <html>`,
		`|   <head>`,
		`|     <title>`,
		`|       "T"`,
		`|   <body>`,
		`|     <p>`,
		`|       "Hi"`,
	})
}

// --- auto-close tests ----------------------------------------------------

@(test)
test_tree_li_auto_close :: proc(t: ^testing.T) {
	// <li> auto-closes a previous open <li>, producing siblings.
	check_tree(t, "<ul><li>one<li>two<li>three</ul>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <ul>`,
		`|       <li>`,
		`|         "one"`,
		`|       <li>`,
		`|         "two"`,
		`|       <li>`,
		`|         "three"`,
	})
}

@(test)
test_tree_dd_dt_auto_close :: proc(t: ^testing.T) {
	// <dd>/<dt> auto-close each other, producing dt/dd siblings.
	check_tree(t, "<dl><dt>A<dd>1<dt>B<dd>2</dl>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <dl>`,
		`|       <dt>`,
		`|         "A"`,
		`|       <dd>`,
		`|         "1"`,
		`|       <dt>`,
		`|         "B"`,
		`|       <dd>`,
		`|         "2"`,
	})
}

@(test)
test_tree_option_auto_close :: proc(t: ^testing.T) {
	// <option> auto-closes a previous open <option>, producing siblings.
	check_tree(t, "<select><option>a<option>b</select>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <select>`,
		`|       <option>`,
		`|         "a"`,
		`|       <option>`,
		`|         "b"`,
	})
}

@(test)
test_tree_heading_auto_close :: proc(t: ^testing.T) {
	// A heading auto-closes any open heading, producing h1/h2 siblings.
	check_tree(t, "<h1>Title<h2>Sub</h2>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <h1>`,
		`|       "Title"`,
		`|     <h2>`,
		`|       "Sub"`,
	})
}

@(test)
test_tree_optgroup_auto_close :: proc(t: ^testing.T) {
	// <optgroup> auto-closes a previous open <option> and <optgroup>.
	check_tree(t, "<select><optgroup><option>a</optgroup><optgroup><option>b</optgroup></select>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <select>`,
		`|       <optgroup>`,
		`|         <option>`,
		`|           "a"`,
		`|       <optgroup>`,
		`|         <option>`,
		`|           "b"`,
	})
}

// --- implied head/body generation tests ----------------------------------
//
// These cover the implied <html>/<head>/<body> generation: when content
// appears without these wrapper elements, the parser synthesizes them and
// routes head-only elements into <head> and everything else into <body>.

@(test)
test_tree_implied_head_body :: proc(t: ^testing.T) {
	// Bare <p> with no wrappers: <html>, <head>, and <body> are all implied;
	// <p> lands in <body>.
	check_tree(t, "<p>hello", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <p>`,
		`|       "hello"`,
	})
}

@(test)
test_tree_head_body_separation :: proc(t: ^testing.T) {
	// <title> is a head-only element and goes to <head>; <p> switches to
	// <body>. Both containers are implied.
	check_tree(t, "<title>T</title><p>B</p>", []string{
		`| <html>`,
		`|   <head>`,
		`|     <title>`,
		`|       "T"`,
		`|   <body>`,
		`|     <p>`,
		`|       "B"`,
	})
}

@(test)
test_tree_explicit_head_body :: proc(t: ^testing.T) {
	// Explicit <html>/<head>/<body> are adopted as the implied nodes and
	// parsed as written.
	check_tree(t, "<html><head><title>T</title></head><body><p>B</p></body></html>", []string{
		`| <html>`,
		`|   <head>`,
		`|     <title>`,
		`|       "T"`,
		`|   <body>`,
		`|     <p>`,
		`|       "B"`,
	})
}

@(test)
test_tree_text_in_html :: proc(t: ^testing.T) {
	// Bare text with no wrappers: <html>/<head>/<body> are implied and the
	// text lands in <body>.
	check_tree(t, "hello", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     "hello"`,
	})
}

@(test)
test_tree_head_element_after_body :: proc(t: ^testing.T) {
	// spec 13.2.6.4.7: a <meta> start tag "in body" is processed using the
	// "in head" rules, which insert it at the current node — inside <body>,
	// not moved back to <head>.
	check_tree(t, "<p>B</p><meta charset=utf-8>", []string{
		`| <html>`,
		`|   <head>`,
		`|   <body>`,
		`|     <p>`,
		`|       "B"`,
		`|     <meta>`,
		`|       charset="utf-8"`,
	})
}
