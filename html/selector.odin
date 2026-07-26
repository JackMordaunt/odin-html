package html

/*
	Selector grammar: compiles a CSS selector string into a Selector tree.

	Supported: tag, .class, #id, [attr], [attr=value], descendant (space),
	child (>), adjacent sibling (+), general sibling (~), grouping (,),
	:nth-child(n), :first-child, :last-child.

	Compilation is strict: a selector that fails to parse yields ok=false
	rather than a best-effort match, so a typo can't silently match nothing
	it shouldn't.
*/

import "../parser"
import "../tracer"

@(private)
Combinator :: enum u8 {
	Descendant, // a b
	Child, // a > b
	Adjacent, // a + b
	Sibling, // a ~ b
}

@(private)
Simple_Kind :: enum u8 {
	Universal, // *
	Tag, // div
	Class, // .item
	Id, // #main
	Attr_Exists, // [href]
	Attr_Equals, // [type=text]
	Nth_Child, // :nth-child(2)
	First_Child, // :first-child
	Last_Child, // :last-child
}

// Simple is one atomic test against a node.
// `name` and `value` slice the selector source string.
// `id` is document-specific: the interned tag or class id, resolved by
// resolve_ids before matching; NO_NAME_ID when the name does not occur in
// the document.
@(private)
Simple :: struct {
	kind:  Simple_Kind,
	name:  string,
	value: string,
	nth:   int,
	id:    u32,
}

// Compound is a run of simples that must all match one node: `li.item#x`.
@(private)
Compound :: struct {
	simples: []Simple,
}

// Complex is a chain of compounds joined by combinators;
// combinators[i] sits between compounds[i] and compounds[i+1].
@(private)
Complex :: struct {
	compounds:   []Compound,
	combinators: []Combinator,
}

// Selector is a comma-separated group of complexes.
@(private)
Selector :: struct {
	complexes: []Complex,
}

@(private = "file")
Selector_Parser :: struct {
	src: string,
	cur: int,
}

// selector_compile parses `src` into a Selector.
// The Selector's strings slice `src`; free it with selector_delete.
@(private)
selector_compile :: proc(src: string) -> (sel: Selector, ok: bool) {
	ctx := tracer.zone_scoped("html.selector_compile")
	// Called on every keystroke in interactive mode — attaching the actual
	// selector text makes it possible to spot which query was slow to
	// compile without cross-referencing timeline position.
	tracer.zone_text(ctx, src)

	p := Selector_Parser {
		src = src,
	}
	complexes: [dynamic]Complex

	for {
		sel_skip_spaces(&p)
		cx, cx_ok := parse_complex(&p)
		if !cx_ok {
			partial := Selector {
				complexes = complexes[:],
			}
			selector_delete(&partial)
			return {}, false
		}
		append(&complexes, cx)

		sel_skip_spaces(&p)
		b, has := sel_peek(&p)
		if !has {
			break
		}
		if b != ',' {
			partial := Selector {
				complexes = complexes[:],
			}
			selector_delete(&partial)
			return {}, false
		}
		p.cur += 1
	}

	return Selector{complexes = complexes[:]}, true
}

@(private)
selector_delete :: proc(sel: ^Selector) {
	for cx in sel.complexes {
		for c in cx.compounds {
			delete(c.simples)
		}
		delete(cx.compounds)
		delete(cx.combinators)
	}
	delete(sel.complexes)
	sel.complexes = nil
}

// parse_complex parses `compound (combinator compound)*`.
@(private = "file")
parse_complex :: proc(p: ^Selector_Parser) -> (cx: Complex, ok: bool) {
	compounds: [dynamic]Compound
	combinators: [dynamic]Combinator

	c, c_ok := parse_compound(p)
	if !c_ok {
		compounds_delete(&compounds, &combinators)
		return
	}
	append(&compounds, c)

	for {
		had_space := sel_skip_spaces(p)
		b, has := sel_peek(p)
		if !has || b == ',' {
			break
		}

		comb := Combinator.Descendant
		switch b {
		case '>':
			comb = .Child
			p.cur += 1
			sel_skip_spaces(p)
		case '+':
			comb = .Adjacent
			p.cur += 1
			sel_skip_spaces(p)
		case '~':
			comb = .Sibling
			p.cur += 1
			sel_skip_spaces(p)
		case:
			if !had_space {
				compounds_delete(&compounds, &combinators)
				return
			}
		}

		next_c, next_ok := parse_compound(p)
		if !next_ok {
			compounds_delete(&compounds, &combinators)
			return
		}
		append(&combinators, comb)
		append(&compounds, next_c)
	}

	return Complex{compounds = compounds[:], combinators = combinators[:]}, true
}

@(private = "file")
compounds_delete :: proc(compounds: ^[dynamic]Compound, combinators: ^[dynamic]Combinator) {
	for c in compounds {
		delete(c.simples)
	}
	delete(compounds^)
	delete(combinators^)
}

// parse_compound parses a run of simples: `li.item[href]:first-child`.
@(private = "file")
parse_compound :: proc(p: ^Selector_Parser) -> (c: Compound, ok: bool) {
	simples: [dynamic]Simple

	for {
		b, has := sel_peek(p)
		if !has {
			break
		}
		if b != '*' && b != '.' && b != '#' && b != '[' && b != ':' && !is_ident_byte(b) {
			break
		}
		s, s_ok := parse_simple(p)
		if !s_ok {
			delete(simples)
			return
		}
		append(&simples, s)
	}

	if len(simples) == 0 {
		delete(simples)
		return
	}
	return Compound{simples = simples[:]}, true
}

@(private = "file")
parse_simple :: proc(p: ^Selector_Parser) -> (s: Simple, ok: bool) {
	b, has := sel_peek(p)
	if !has {
		return
	}

	switch b {
	case '*':
		p.cur += 1
		return Simple{kind = .Universal}, true

	case '.':
		p.cur += 1
		name := sel_read_ident(p)
		if name == "" {
			return
		}
		return Simple{kind = .Class, name = name, id = parser.NO_NAME_ID}, true

	case '#':
		p.cur += 1
		name := sel_read_ident(p)
		if name == "" {
			return
		}
		return Simple{kind = .Id, name = name}, true

	case '[':
		p.cur += 1
		sel_skip_spaces(p)
		name := sel_read_ident(p)
		if name == "" {
			return
		}
		sel_skip_spaces(p)

		nb, nhas := sel_peek(p)
		if !nhas {
			return
		}
		if nb == ']' {
			p.cur += 1
			return Simple{kind = .Attr_Exists, name = name}, true
		}
		if nb != '=' {
			return
		}
		p.cur += 1
		sel_skip_spaces(p)

		value, value_ok := parse_attr_value(p)
		if !value_ok {
			return
		}
		sel_skip_spaces(p)

		eb, ehas := sel_peek(p)
		if !ehas || eb != ']' {
			return
		}
		p.cur += 1
		return Simple{kind = .Attr_Equals, name = name, value = value}, true

	case ':':
		p.cur += 1
		pseudo := sel_read_ident(p)
		switch pseudo {
		case "first-child":
			return Simple{kind = .First_Child}, true
		case "last-child":
			return Simple{kind = .Last_Child}, true
		case "nth-child":
			ob, ohas := sel_peek(p)
			if !ohas || ob != '(' {
				return
			}
			p.cur += 1
			sel_skip_spaces(p)
			n, n_ok := sel_read_int(p)
			if !n_ok {
				return
			}
			sel_skip_spaces(p)
			cb, chas := sel_peek(p)
			if !chas || cb != ')' {
				return
			}
			p.cur += 1
			return Simple{kind = .Nth_Child, nth = n}, true
		case:
			return
		}

	case:
		if !is_ident_byte(b) {
			return
		}
		name := sel_read_ident(p)
		return Simple{kind = .Tag, name = name, id = parser.NO_NAME_ID}, true
	}
}

// parse_attr_value reads a bare identifier or a single/double quoted string.
@(private = "file")
parse_attr_value :: proc(p: ^Selector_Parser) -> (value: string, ok: bool) {
	b, has := sel_peek(p)
	if !has {
		return
	}

	if b == '"' || b == '\'' {
		quote := b
		p.cur += 1
		start := p.cur
		for p.cur < len(p.src) && p.src[p.cur] != quote {
			p.cur += 1
		}
		if p.cur >= len(p.src) {
			return
		}
		value = p.src[start:p.cur]
		p.cur += 1
		return value, true
	}

	value = sel_read_ident(p)
	return value, value != ""
}

@(private = "file")
sel_peek :: proc(p: ^Selector_Parser) -> (b: byte, ok: bool) {
	if p.cur >= len(p.src) {
		return 0, false
	}
	return p.src[p.cur], true
}

@(private = "file")
sel_skip_spaces :: proc(p: ^Selector_Parser) -> (skipped: bool) {
	for p.cur < len(p.src) && is_space_byte(p.src[p.cur]) {
		p.cur += 1
		skipped = true
	}
	return
}

@(private = "file")
sel_read_ident :: proc(p: ^Selector_Parser) -> string {
	start := p.cur
	for p.cur < len(p.src) && is_ident_byte(p.src[p.cur]) {
		p.cur += 1
	}
	return p.src[start:p.cur]
}

@(private = "file")
sel_read_int :: proc(p: ^Selector_Parser) -> (n: int, ok: bool) {
	start := p.cur
	for p.cur < len(p.src) && p.src[p.cur] >= '0' && p.src[p.cur] <= '9' {
		n = n * 10 + int(p.src[p.cur] - '0')
		p.cur += 1
	}
	return n, p.cur > start
}

@(private = "file")
is_ident_byte :: proc(b: byte) -> bool {
	switch b {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_':
		return true
	}
	return false
}

@(private = "file")
is_space_byte :: proc(b: byte) -> bool {
	switch b {
	case ' ', '\t', '\n', '\r':
		return true
	}
	return false
}
