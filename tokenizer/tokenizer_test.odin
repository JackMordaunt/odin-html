package tokenizer

import "core:log"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------
// Token serialization (html5lib array format)
// ---------------------------------------------------------------------------
//
// A single serializer used by both the curated unit tests and the html5lib
// conformance harness so the two layers always agree on output shape:
//
//   Character  ->  ["Character", "<text>"]
//   StartTag   ->  ["StartTag", "<name>", {<attr>: <val>, ...}, <self_closing>]
//   EndTag     ->  ["EndTag", "<name>"]
//   Comment    ->  ["Comment", "<data>"]
//   DOCTYPE    ->  ["DOCTYPE", "<name>", "<public>", "<system>", <correct>]  (correct = !force_quirks)
//   EOF        ->  ["EOF"]
//
// Strings are JSON-escaped so the output round-trips against the vendored
// html5lib expected-output lines (which use \" \\ \n etc.). Attribute
// objects preserve insertion order; the self-closing flag is always emitted
// as the fourth StartTag element (false when not set), matching the
// vendored .test files.

token_to_string :: proc(tok: Token) -> string {
	b: strings.Builder
	defer strings.builder_destroy(&b)

	switch tok.kind {
	case .Character:
		strings.write_string(&b, `["Character", "`)
		json_escape(&b, tok.text)
		strings.write_string(&b, `"]`)
	case .Start_Tag:
		strings.write_string(&b, `["StartTag", "`)
		json_escape(&b, tok.name)
		strings.write_string(&b, `", `)
		write_attrs(&b, tok.attrs)
		if tok.self_closing {
			strings.write_string(&b, `, true`)
		}
		strings.write_string(&b, `]`)
	case .End_Tag:
		strings.write_string(&b, `["EndTag", "`)
		json_escape(&b, tok.name)
		strings.write_string(&b, `"]`)
	case .Comment:
		strings.write_string(&b, `["Comment", "`)
		json_escape(&b, tok.text)
		strings.write_string(&b, `"]`)
	case .Doctype:
		// html5lib: ["DOCTYPE", name, publicId, systemId, correct] where a
		// missing name or identifier is null and correct is the inverse of
		// the force-quirks flag.
		strings.write_string(&b, `["DOCTYPE", `)
		if len(tok.name) > 0 {
			strings.write_string(&b, `"`)
			json_escape(&b, tok.name)
			strings.write_string(&b, `"`)
		} else {
			strings.write_string(&b, `null`)
		}
		strings.write_string(&b, `, `)
		if tok.has_public_id {
			strings.write_string(&b, `"`)
			json_escape(&b, tok.public_id)
			strings.write_string(&b, `"`)
		} else {
			strings.write_string(&b, `null`)
		}
		strings.write_string(&b, `, `)
		if tok.has_system_id {
			strings.write_string(&b, `"`)
			json_escape(&b, tok.system_id)
			strings.write_string(&b, `"`)
		} else {
			strings.write_string(&b, `null`)
		}
		strings.write_string(&b, `, `)
		strings.write_string(&b, tok.force_quirks ? "false" : "true")
		strings.write_string(&b, `]`)
	case .Processing_Instruction:
		strings.write_string(&b, `["ProcessingInstruction", "`)
		json_escape(&b, tok.name)
		strings.write_string(&b, `", "`)
		json_escape(&b, tok.text)
		strings.write_string(&b, `"]`)
	case .EOF:
		strings.write_string(&b, `["EOF"]`)
	}

	// to_string returns a slice into the builder's buffer; clone it so the
	// result outlives builder_destroy above.
	return strings.clone(strings.to_string(b))
}

// json_escape writes s into b with JSON-style escaping for the characters
// that appear in the html5lib expected-output corpus: \" \\ \n \r \t \b \f,
// plus \u00XX for any other C0 control byte.
@(private = "file")
json_escape :: proc(b: ^strings.Builder, s: string) {
	for i in 0..<len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(b, `\"`)
		case '\\':
			strings.write_string(b, `\\`)
		case '\n':
			strings.write_string(b, `\n`)
		case '\r':
			strings.write_string(b, `\r`)
		case '\t':
			strings.write_string(b, `\t`)
		case '\b':
			strings.write_string(b, `\b`)
		case '\f':
			strings.write_string(b, `\f`)
		case:
			if c < 0x20 {
				hex := "0123456789abcdef"
				strings.write_string(b, `\u00`)
				strings.write_byte(b, hex[u8(c >> 4)])
				strings.write_byte(b, hex[u8(c & 0x0f)])
			} else {
				strings.write_byte(b, c)
			}
		}
	}
}

// write_attrs writes the attribute object in html5lib format:
// {"name": "value", "name2": "value2"} or {} when empty.
@(private = "file")
write_attrs :: proc(b: ^strings.Builder, attrs: []Attribute) {
	if len(attrs) == 0 {
		strings.write_string(b, `{}`)
		return
	}
	strings.write_string(b, `{`)
	for i in 0..<len(attrs) {
		if i > 0 do strings.write_string(b, `, `)
		strings.write_string(b, `"`)
		json_escape(b, attrs[i].name)
		strings.write_string(b, `": "`)
		json_escape(b, attrs[i].value)
		strings.write_string(b, `"`)
	}
	strings.write_string(b, `}`)
}

// skip_parse_errors returns a new slice containing every entry of
// `tokens` except bare "ParseError" strings. The real html5lib tokenizer
// test data intersperses "ParseError" entries (plain strings, not arrays)
// among the expected token arrays to mark where a conformant tokenizer
// would emit a parse error. Our tokenizer does not emit parse errors, so
// the conformance harness (chunk tok-conf) filters them out of the
// expected output before diffing against actual output using this helper.
@(private = "file")
skip_parse_errors :: proc(tokens: []string) -> []string {
	out := make([dynamic]string)
	for t in tokens {
		if t == "ParseError" do continue
		append(&out, t)
	}
	return out[:]
}

// ---------------------------------------------------------------------------
// check_tokens helper
// ---------------------------------------------------------------------------

// check_tokens runs the tokenizer over `source` (starting in the Data
// state), serializes each emitted token via token_to_string, and diffs the
// result against `want`. On mismatch it logs a readable diff and fails the
// test. Mirrors the check_tokens convention in lexer/lexer_test.odin.
@(private = "file")
check_tokens :: proc(
	t: ^testing.T,
	source: string,
	want: []string,
	cdata_allowed := false,
	loc := #caller_location,
) {
	tok: Tokenizer
	tok.source = source
	tok.state = .Data
	// A tree builder sets this when the adjusted current node is a foreign
	// element (spec 13.2.5.42); standalone the tokenizer treats `<![CDATA[`
	// as a bogus comment.
	tok.cdata_allowed = cdata_allowed

	got: [dynamic]string
	defer {
		for s in got { delete(s) }
		delete(got)
	}

	for {
		token, ok := next(&tok)
		if !ok do break
		append(&got, token_to_string(token))
	}
	tokenizer_delete(&tok)

	matched := true
	if len(got) != len(want) {
		log.errorf(
			"token count mismatch: got %d, want %d",
			len(got), len(want),
			location = loc,
		)
		matched = false
	}

	n := min(len(got), len(want))
	for i in 0..<n {
		if got[i] != want[i] {
			log.errorf(
				"token %d mismatch:\n  got:  %s\n  want: %s",
				i, got[i], want[i],
				location = loc,
			)
			matched = false
		}
	}

	if !matched {
		log.errorf("source: %q", source, location = loc)
		log.errorf("got:  %v", got, location = loc)
		log.errorf("want: %v", want, location = loc)
		testing.fail_now(t, "tokenizer output did not match expected", loc = loc)
	}
}

// ---------------------------------------------------------------------------
// Phase-0 curated tests
// ---------------------------------------------------------------------------

// Data state -> a single Character run, no EOF token.
@(test)
test_tok_data_text :: proc(t: ^testing.T) {
	check_tokens(t, "hello", []string{
		`["Character", "hello"]`,
	})
}

// Empty input -> immediate end-of-input, no tokens.
@(test)
test_tok_eof_empty :: proc(t: ^testing.T) {
	check_tokens(t, "", []string{})
}

// `a<b` -> '<' followed by a letter begins a start tag; EOF inside the
// tag is an eof-in-tag parse error that drops the tag (spec 13.2.5.8), so
// only the text run `a` is emitted.
@(test)
test_tok_data_then_lt :: proc(t: ^testing.T) {
	check_tokens(t, "a<b", []string{
		`["Character", "a"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-1a curated tests: tag states
// ---------------------------------------------------------------------------

// `<div>` -> a single StartTag with no attributes.
@(test)
test_tok_start_tag_simple :: proc(t: ^testing.T) {
	check_tokens(t, "<div>", []string{
		`["StartTag", "div", {}]`,
	})
}

// `</div>` -> a single EndTag.
@(test)
test_tok_end_tag :: proc(t: ^testing.T) {
	check_tokens(t, "</div>", []string{
		`["EndTag", "div"]`,
	})
}

// `<DIV>` -> tag names are lowercased.
@(test)
test_tok_tag_name_uppercase :: proc(t: ^testing.T) {
	check_tokens(t, "<DIV>", []string{
		`["StartTag", "div", {}]`,
	})
}

// `<A HREF>` -> attribute names are lowercased. Attribute *value* parsing
// is Phase 1b, so `HREF` here is a boolean attribute (no `=`).
@(test)
test_tok_attr_name_uppercase :: proc(t: ^testing.T) {
	check_tokens(t, "<A HREF>", []string{
		`["StartTag", "a", {"href": ""}]`,
	})
}

// `<input disabled>` -> boolean attribute with an empty value.
@(test)
test_tok_boolean_attr :: proc(t: ^testing.T) {
	check_tokens(t, "<input disabled>", []string{
		`["StartTag", "input", {"disabled": ""}]`,
	})
}

// `<a x x>` -> duplicate attributes: the first occurrence wins. Value
// parsing is Phase 1b, so both are boolean attributes here.
@(test)
test_tok_dup_attr_first_wins :: proc(t: ^testing.T) {
	check_tokens(t, "<a x x>", []string{
		`["StartTag", "a", {"x": ""}]`,
	})
}

// `1 < 2` -> a '<' not followed by a letter, '!', '/', or '?' is a literal
// character (spec 13.2.5.6 anything-else). The run before the '<' is
// flushed on entering the tag-open state; the '<' rejoins the source run
// that follows it, so the rest is one zero-copy token.
@(test)
test_tok_lt_in_text :: proc(t: ^testing.T) {
	check_tokens(t, "1 < 2", []string{
		`["Character", "1 "]`,
		`["Character", "< 2"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-1b curated tests: attribute values & self-closing tags
// ---------------------------------------------------------------------------

// `<a href="x">` -> double-quoted attribute value.
@(test)
test_tok_attr_double_quoted :: proc(t: ^testing.T) {
	check_tokens(t, `<a href="x">`, []string{
		`["StartTag", "a", {"href": "x"}]`,
	})
}

// `<a href='x'>` -> single-quoted attribute value.
@(test)
test_tok_attr_single_quoted :: proc(t: ^testing.T) {
	check_tokens(t, `<a href='x'>`, []string{
		`["StartTag", "a", {"href": "x"}]`,
	})
}

// `<input width=100>` -> unquoted attribute value.
@(test)
test_tok_attr_unquoted :: proc(t: ^testing.T) {
	check_tokens(t, "<input width=100>", []string{
		`["StartTag", "input", {"width": "100"}]`,
	})
}

// `<br/>` -> self-closing start tag with no attributes.
@(test)
test_tok_self_closing :: proc(t: ^testing.T) {
	check_tokens(t, "<br/>", []string{
		`["StartTag", "br", {}, true]`,
	})
}

// `<br />` -> self-closing start tag with a space before the slash.
@(test)
test_tok_self_closing_space :: proc(t: ^testing.T) {
	check_tokens(t, "<br />", []string{
		`["StartTag", "br", {}, true]`,
	})
}

// `<a x=1 y="2" z>` -> multiple attributes of mixed value kinds; the
// boolean attribute `z` gets an empty value.
@(test)
test_tok_multiple_attrs :: proc(t: ^testing.T) {
	check_tokens(t, `<a x=1 y="2" z>`, []string{
		`["StartTag", "a", {"x": "1", "y": "2", "z": ""}]`,
	})
}

// `<div` at EOF -> eof-in-tag parse error: the unfinished tag is dropped
// and only an end-of-file token follows (spec 13.2.5.8).
@(test)
test_tok_eof_in_tag :: proc(t: ^testing.T) {
	check_tokens(t, "<div", []string{})
}

// `<a x="\n">` -> a newline inside a quoted attribute value is preserved
// (CR/LF normalization turns a lone CR into LF; a literal LF is kept).
@(test)
test_tok_attr_value_newline :: proc(t: ^testing.T) {
	check_tokens(t, "<a x=\"\n\">", []string{
		`["StartTag", "a", {"x": "\n"}]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-2a curated tests: comment states
// ---------------------------------------------------------------------------

// `<!-- x -->` -> a Comment token with data " x ".
@(test)
test_tok_comment_simple :: proc(t: ^testing.T) {
	check_tokens(t, "<!-- x -->", []string{
		`["Comment", " x "]`,
	})
}

// `<!---->` -> an empty Comment (Comment_Start -> Comment_Start_Dash ->
// Comment_End -> `>`).
@(test)
test_tok_comment_empty :: proc(t: ^testing.T) {
	check_tokens(t, "<!---->", []string{
		`["Comment", ""]`,
	})
}

// `<!-- -- -->` -> a Comment with data " -- ": the inner `--` drops into
// Comment_End, and the space triggers the "append `--`, reconsume" path.
@(test)
test_tok_comment_dash_dash :: proc(t: ^testing.T) {
	check_tokens(t, "<!-- -- -->", []string{
		`["Comment", " -- "]`,
	})
}

// `<!--x--!>` -> Comment_End_Bang closes the comment with data "x".
@(test)
test_tok_comment_bang :: proc(t: ^testing.T) {
	check_tokens(t, "<!--x--!>", []string{
		`["Comment", "x"]`,
	})
}

// `<!-- x` at EOF -> emit the accumulated Comment, then end-of-input.
@(test)
test_tok_comment_abrupt_eof :: proc(t: ^testing.T) {
	check_tokens(t, "<!-- x", []string{
		`["Comment", " x"]`,
	})
}

// `<? foo >` -> a bogus comment whose data includes the leading `?`.
@(test)
test_tok_bogus_comment :: proc(t: ^testing.T) {
	check_tokens(t, "<? foo >", []string{
		`["Comment", "? foo "]`,
	})
}

// `<!--<!-->` -> the nested `<!-->` runs through the comment less-than
// sign bang dash dash states (spec 13.2.5.46–49); both '<' and '!' are
// appended to the data, the `--` is the terminator.
@(test)
test_tok_comment_lt_bang :: proc(t: ^testing.T) {
	check_tokens(t, "<!--<!-->", []string{
		`["Comment", "<!"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-3a curated tests: basic doctype states
// ---------------------------------------------------------------------------

// `<!DOCTYPE html>` -> a DOCTYPE token with name "html", no public/system
// identifiers, and force_quirks false.
@(test)
test_tok_doctype_simple :: proc(t: ^testing.T) {
	check_tokens(t, "<!DOCTYPE html>", []string{
		`["DOCTYPE", "html", null, null, true]`,
	})
}

// `<!doctype html>` -> the DOCTYPE keyword is matched case-insensitively
// and the name is lowercased.
@(test)
test_tok_doctype_uppercase :: proc(t: ^testing.T) {
	check_tokens(t, "<!doctype html>", []string{
		`["DOCTYPE", "html", null, null, true]`,
	})
}

// `<!DOCTYPE>` -> a DOCTYPE with a missing name and force_quirks on (correct=false)
// (Before_DOCTYPE_Name sees '>' and emits immediately).
@(test)
test_tok_doctype_no_name :: proc(t: ^testing.T) {
	check_tokens(t, "<!DOCTYPE>", []string{
		`["DOCTYPE", null, null, null, false]`,
	})
}

// `<!DOCTYPE foo bar>` -> the name is "foo"; the trailing "bar" is not a
// PUBLIC/SYSTEM keyword, so force_quirks is set and the rest is consumed
// as a bogus doctype.
@(test)
test_tok_doctype_bogus :: proc(t: ^testing.T) {
	check_tokens(t, "<!DOCTYPE foo bar>", []string{
		`["DOCTYPE", "foo", null, null, false]`,
	})
}

// `<!DOCTYPE html` at EOF -> the in-progress DOCTYPE is emitted with
// force_quirks true, then end-of-input.
@(test)
test_tok_doctype_eof :: proc(t: ^testing.T) {
	check_tokens(t, "<!DOCTYPE html", []string{
		`["DOCTYPE", "html", null, null, false]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-3b curated tests: public/system identifier doctype states
// ---------------------------------------------------------------------------

// `<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://...">` -> a
// DOCTYPE with both a public and a system identifier, force_quirks off (correct=true).
@(test)
test_tok_doctype_public :: proc(t: ^testing.T) {
	check_tokens(t, `<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN" "http://www.w3.org/TR/html4/strict.dtd">`, []string{
		`["DOCTYPE", "html", "-//W3C//DTD HTML 4.01//EN", "http://www.w3.org/TR/html4/strict.dtd", true]`,
	})
}

// `<!DOCTYPE html SYSTEM "http://...">` -> a DOCTYPE with only a system
// identifier, force_quirks false.
@(test)
test_tok_doctype_system :: proc(t: ^testing.T) {
	check_tokens(t, `<!DOCTYPE html SYSTEM "http://www.w3.org/TR/html4/strict.dtd">`, []string{
		`["DOCTYPE", "html", null, "http://www.w3.org/TR/html4/strict.dtd", true]`,
	})
}

// `<!DOCTYPE html PUBLIC '...' '...'>` -> single-quoted identifiers.
@(test)
test_tok_doctype_single_quoted :: proc(t: ^testing.T) {
	check_tokens(t, `<!DOCTYPE html PUBLIC '-//W3C//DTD HTML 4.01//EN' 'http://www.w3.org/TR/html4/strict.dtd'>`, []string{
		`["DOCTYPE", "html", "-//W3C//DTD HTML 4.01//EN", "http://www.w3.org/TR/html4/strict.dtd", true]`,
	})
}

// `<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN">` -> a public
// identifier with no system identifier, force_quirks false.
@(test)
test_tok_doctype_no_system :: proc(t: ^testing.T) {
	check_tokens(t, `<!DOCTYPE html PUBLIC "-//W3C//DTD HTML 4.01//EN">`, []string{
		`["DOCTYPE", "html", "-//W3C//DTD HTML 4.01//EN", null, true]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-4a curated tests: RCDATA, RAWTEXT, PLAINTEXT states
// ---------------------------------------------------------------------------

// `<textarea>a & b</textarea>` -> RCDATA content is entity-decoded raw
// text; for now `&` is literal. Emits StartTag, Character "a & b", EndTag.
@(test)
test_tok_rcdata_textarea :: proc(t: ^testing.T) {
	check_tokens(t, "<textarea>a & b</textarea>", []string{
		`["StartTag", "textarea", {}]`,
		`["Character", "a & b"]`,
		`["EndTag", "textarea"]`,
	})
}

// `<title>x</title>` -> RCDATA content "x", then a matching end tag.
@(test)
test_tok_rcdata_end_tag :: proc(t: ^testing.T) {
	check_tokens(t, "<title>x</title>", []string{
		`["StartTag", "title", {}]`,
		`["Character", "x"]`,
		`["EndTag", "title"]`,
	})
}

// `<title>x</titl</title>` -> the partial `</titl` does not match the
// opening tag name, so it is emitted as character data; the full
// `</title>` then closes the element.
@(test)
test_tok_rcdata_partial_close :: proc(t: ^testing.T) {
	check_tokens(t, "<title>x</titl</title>", []string{
		`["StartTag", "title", {}]`,
		`["Character", "x</titl"]`,
		`["EndTag", "title"]`,
	})
}

// `<style>a < b { c }</style>` -> RAWTEXT content preserves `<` as literal
// text (no end tag unless it matches `</style>`).
@(test)
test_tok_rawtext_style :: proc(t: ^testing.T) {
	check_tokens(t, "<style>a < b { c }</style>", []string{
		`["StartTag", "style", {}]`,
		`["Character", "a < b { c }"]`,
		`["EndTag", "style"]`,
	})
}

// `<style>if (a < b)</style>` -> the `<` inside the raw text is preserved.
@(test)
test_tok_rawtext_lt_literal :: proc(t: ^testing.T) {
	check_tokens(t, "<style>if (a < b)</style>", []string{
		`["StartTag", "style", {}]`,
		`["Character", "if (a < b)"]`,
		`["EndTag", "style"]`,
	})
}

// `<plaintext>abc<div>def` -> after <plaintext>, everything (including
// `<div>`) is plain character data until EOF.
@(test)
test_tok_plaintext :: proc(t: ^testing.T) {
	check_tokens(t, "<plaintext>abc<div>def", []string{
		`["StartTag", "plaintext", {}]`,
		`["Character", "abc<div>def"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-4b curated tests: script-data states
// ---------------------------------------------------------------------------

// `<script>var x = 1;</script>` -> script content is raw text until the
// matching `</script>` end tag.
@(test)
test_tok_script_data_simple :: proc(t: ^testing.T) {
	check_tokens(t, "<script>var x = 1;</script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "var x = 1;"]`,
		`["EndTag", "script"]`,
	})
}

// `<script>if (a < b)</script>` -> a '<' inside script data that does not
// begin a matching end tag is preserved as literal text.
@(test)
test_tok_script_data_lt :: proc(t: ^testing.T) {
	check_tokens(t, "<script>if (a < b)</script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "if (a < b)"]`,
		`["EndTag", "script"]`,
	})
}

// `<script><!-- comment --></script>` -> the `<!--` enters escaped mode;
// the closing `-->` exits it, and the trailing `</script>` closes the
// element. The full `<!-- comment -->` is preserved as character data.
@(test)
test_tok_script_data_escape :: proc(t: ^testing.T) {
	check_tokens(t, "<script><!-- comment --></script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!-- comment -->"]`,
		`["EndTag", "script"]`,
	})
}

// `<script><!-- --></script>` -> a minimal escaped region: `<!--` enters
// escaped mode, ` ` is escaped text, `-->` exits it.
@(test)
test_tok_script_data_escape_dash :: proc(t: ^testing.T) {
	check_tokens(t, "<script><!-- --></script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!-- -->"]`,
		`["EndTag", "script"]`,
	})
}

// `<script><!--<script></script>--></script>` -> inside the escaped region
// the nested `</script>` is NOT recognised as a closing tag; the element
// only closes at the real `</script>` after `-->`.
@(test)
test_tok_script_data_nested :: proc(t: ^testing.T) {
	check_tokens(t, "<script><!--<script></script>--></script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!--<script></script>-->"]`,
		`["EndTag", "script"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-4c curated tests: script-data double-escape states
// ---------------------------------------------------------------------------

// `<script><!--<script>x</script>--></script>` -> inside the escaped region
// the nested `<script>` starts double-escaped mode, so the inner
// `</script>` is NOT recognised as the closing tag. The `-->` exits
// double-escaped mode and the trailing `</script>` closes the element.
// The full `<!--<script>x</script>-->` is one Character token.
@(test)
test_tok_script_double_escape_simple :: proc(t: ^testing.T) {
	check_tokens(t, "<script><!--<script>x</script>--></script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!--<script>x</script>-->"]`,
		`["EndTag", "script"]`,
	})
}

// `<script><!--<script><!--</script>--></script>--></script>` -> a deeply
// nested pattern. The first `<script>` starts double-escaped mode; the
// inner `<!--</script>-->` is plain text within double-escaped mode (the
// `</script>` is not the end tag). The `-->` exits double-escaped mode to
// script data, so the next `</script>` closes the element. The trailing
// `--></script>` is then tokenized as data outside the script element.
@(test)
test_tok_script_double_escape_nested :: proc(t: ^testing.T) {
	check_tokens(t, "<script><!--<script><!--</script>--></script>--></script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!--<script><!--</script>-->"]`,
		`["EndTag", "script"]`,
		`["Character", "-->"]`,
		`["EndTag", "script"]`,
	})
}

// `<script><!-- < --></script>` -> a `<` inside an escaped region that is
// not followed by `/` or a letter is emitted as literal text (via the
// escaped less-than-sign state), and the `-->` exits escaped mode so the
// final `</script>` closes the element.
@(test)
test_tok_script_escaped_lt :: proc(t: ^testing.T) {
	check_tokens(t, "<script><!-- < --></script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!-- < -->"]`,
		`["EndTag", "script"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-5c curated tests: character reference (entity) decoding
// ---------------------------------------------------------------------------

// `&amp; &lt; &gt;` -> decoded entities coalesce with surrounding text into
// a single Character token: "& < >".
@(test)
test_tok_entity_named :: proc(t: ^testing.T) {
	check_tokens(t, "&amp; &lt; &gt;", []string{
		`["Character", "& < >"]`,
	})
}

// `&#65;` -> decimal numeric reference decodes to "A".
@(test)
test_tok_entity_decimal :: proc(t: ^testing.T) {
	check_tokens(t, "&#65;", []string{
		`["Character", "A"]`,
	})
}

// `&#x41;` -> hexadecimal numeric reference decodes to "A".
@(test)
test_tok_entity_hex :: proc(t: ^testing.T) {
	check_tokens(t, "&#x41;", []string{
		`["Character", "A"]`,
	})
}

// `<a title="x &amp; y">` -> entity decoded inside a quoted attribute value.
@(test)
test_tok_entity_in_attr :: proc(t: ^testing.T) {
	check_tokens(t, `<a title="x &amp; y">`, []string{
		`["StartTag", "a", {"title": "x & y"}]`,
	})
}

// `<textarea>&amp;</textarea>` -> entity decoded in RCDATA content.
@(test)
test_tok_entity_in_rcdata :: proc(t: ^testing.T) {
	check_tokens(t, "<textarea>&amp;</textarea>", []string{
		`["StartTag", "textarea", {}]`,
		`["Character", "&"]`,
		`["EndTag", "textarea"]`,
	})
}

// Invalid references: `&;` is a literal ampersand followed by ';'; `&#;`
// and `&#x;` (absence-of-digits-in-numeric-character-reference, spec
// 13.2.5.80/81) flush the consumed text verbatim.
@(test)
test_tok_entity_invalid :: proc(t: ^testing.T) {
	check_tokens(t, "&;", []string{
		`["Character", "&;"]`,
	})
	check_tokens(t, "&#;", []string{
		`["Character", "&#;"]`,
	})
	check_tokens(t, "&#x;", []string{
		`["Character", "&#x;"]`,
	})
}

// Longest-prefix matching: `&notit;` matches the legacy entity `not`
// (valid without a semicolon), emitting `¬` and leaving `it;` as literal
// text. `&notin;` matches the `notin` entity (which requires a `;`), so it
// decodes to `∉`.
@(test)
test_tok_entity_ambiguous :: proc(t: ^testing.T) {
	check_tokens(t, "&notit;", []string{
		"[\"Character\", \"\u00ACit;\"]",
	})
	check_tokens(t, "&notin;", []string{
		"[\"Character\", \"\u2209\"]",
	})
}

// `&amp` without a semicolon: `amp` is a legacy entity, so it still decodes
// to "&" (the following byte, here EOF, is left for the return state).
@(test)
test_tok_entity_no_semicolon :: proc(t: ^testing.T) {
	check_tokens(t, "&amp", []string{
		`["Character", "&"]`,
	})
}

// ---------------------------------------------------------------------------
// Phase-6a curated tests: CDATA sections and null/CR-LF normalization
// ---------------------------------------------------------------------------

// `<![CDATA[x]]>` in foreign content -> a single Character token "x"; the
// `]]>` terminator is not part of the content.
@(test)
test_tok_cdata_simple :: proc(t: ^testing.T) {
	check_tokens(t, "<![CDATA[x]]>", []string{
		`["Character", "x"]`,
	}, cdata_allowed = true)
}

// `<![CDATA[x]]>` in HTML content -> cdata-in-html-content parse error: a
// bogus comment whose data starts with "[CDATA[" (spec 13.2.5.42).
@(test)
test_tok_cdata_in_html_content :: proc(t: ^testing.T) {
	check_tokens(t, "<![CDATA[x]]>", []string{
		`["Comment", "[CDATA[x]]"]`,
	})
}

// `<![CDATA[]]]>` -> the `]]>` terminator is preceded by a literal `]`: the
// first two `]`s enter the bracket/end states (pending, not appended), the
// third `]` is appended as content, then `>` closes. Content is "]".
@(test)
test_tok_cdata_bracket :: proc(t: ^testing.T) {
	check_tokens(t, "<![CDATA[]]]>", []string{
		`["Character", "]"]`,
	}, cdata_allowed = true)
}

// `<![CDATA[a < b]]>` -> `<` is literal text inside a CDATA section (no tag
// or entity processing), so the whole run is one Character token.
@(test)
test_tok_cdata_with_lt :: proc(t: ^testing.T) {
	check_tokens(t, "<![CDATA[a < b]]>", []string{
		`["Character", "a < b"]`,
	}, cdata_allowed = true)
}

// `<![CDATA[]]x]]>` -> exercises the CDATA_Section_End "anything else"
// branch: the pending `]]` is appended and the byte is reconsumed, so the
// content is "]]x".
@(test)
test_tok_cdata_bracket_reconsume :: proc(t: ^testing.T) {
	check_tokens(t, "<![CDATA[]]x]]>", []string{
		`["Character", "]]x"]`,
	}, cdata_allowed = true)
}

// `<![CDATA[]]>` -> an empty CDATA section emits no Character token (the
// `]]>` terminator is consumed with nothing accumulated).
@(test)
test_tok_cdata_empty :: proc(t: ^testing.T) {
	check_tokens(t, "<![CDATA[]]>", []string{}, cdata_allowed = true)
}

// `a\0b` in the Data state -> unexpected-null-character parse error; the
// NUL itself is emitted (spec 13.2.5.1) and the tree builder decides what
// to do with it. RCDATA/RAWTEXT/script data replace it with U+FFFD.
@(test)
test_tok_null_byte :: proc(t: ^testing.T) {
	check_tokens(t, "a\x00b", []string{
		`["Character", "a\u0000b"]`,
	})
}

// CR normalization (spec 13.2.3.5) in the raw-text states, which scan runs
// zero-copy and must switch to an owned buffer to rewrite the byte.
@(test)
test_tok_cr_in_raw_text_states :: proc(t: ^testing.T) {
	check_tokens(t, "<title>a\rb\r\nc</title>", []string{
		`["StartTag", "title", {}]`,
		`["Character", "a\nb\nc"]`,
		`["EndTag", "title"]`,
	})
	check_tokens(t, "<style>a\rb</style>", []string{
		`["StartTag", "style", {}]`,
		`["Character", "a\nb"]`,
		`["EndTag", "style"]`,
	})
	check_tokens(t, "<script><!--a\rb-->\r</script>", []string{
		`["StartTag", "script", {}]`,
		`["Character", "<!--a\nb-->\n"]`,
		`["EndTag", "script"]`,
	})
	check_tokens(t, "<plaintext>a\r\nb\r", []string{
		`["StartTag", "plaintext", {}]`,
		`["Character", "a\nb\n"]`,
	})
}

// An empty raw-text element must not leave the tokenizer in owned mode: the
// "</" at EOF here is emitted from the source (spec 13.2.5.7), which only
// works if the run is a source slice again after </style>.
@(test)
test_tok_empty_raw_text_then_eof_end_tag :: proc(t: ^testing.T) {
	check_tokens(t, "<style></style></", []string{
		`["StartTag", "style", {}]`,
		`["EndTag", "style"]`,
		`["Character", "</"]`,
	})
}

// A '<' that does not start a tag, followed by CRLF: the tag-open state
// reconsumes the CRLF (consumed as one LF) in Data, which must see the '\r'
// again to normalize it, not the '\n' half of the pair.
@(test)
test_tok_lt_then_crlf :: proc(t: ^testing.T) {
	check_tokens(t, "a<\r\nb", []string{
		`["Character", "a"]`,
		`["Character", "<\nb"]`,
	})
	check_tokens(t, "<div x=1\r\n/>", []string{
		`["StartTag", "div", {"x": "1"}, true]`,
	})
}

// `a\r\nb` -> CR+LF normalizes to a single LF (the zero-copy run is
// switched to owned mode so the rewritten byte is reflected).
@(test)
test_tok_cr_lf :: proc(t: ^testing.T) {
	check_tokens(t, "a\r\nb", []string{
		`["Character", "a\nb"]`,
	})
}

// `a\rb` -> a lone CR normalizes to LF.
@(test)
test_tok_cr_only :: proc(t: ^testing.T) {
	check_tokens(t, "a\rb", []string{
		`["Character", "a\nb"]`,
	})
}

// `<a x="\0">` -> a NUL inside a quoted attribute value is replaced by
// U+FFFD in the attribute value.
@(test)
test_tok_null_in_attr :: proc(t: ^testing.T) {
	check_tokens(t, "<a x=\"\x00\">", []string{
		"[\"StartTag\", \"a\", {\"x\": \"\uFFFD\"}]",
	})
}

// `<di\0v>` -> a NUL inside a tag name is replaced by U+FFFD.
@(test)
test_tok_null_in_tag_name :: proc(t: ^testing.T) {
	check_tokens(t, "<di\x00v>", []string{
		"[\"StartTag\", \"di\uFFFDv\", {}]",
	})
}
