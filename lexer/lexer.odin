package lexer

import "core:unicode"

DOCTYPE_LITERAL :: "<!DOCTYPE"

// Token is a flat descriptor of a lexical token.
//
// `start` and `end` are inclusive byte offsets into the source string.
// For atoms (single-character tokens) `end == start`.
Token :: struct {
	kind:  Token_Kind,
	start: u32,
	end:   u32,
}

Token_Kind :: enum u8 {
	Open_Tag_Start,
	Tag_End,
	Close_Tag_Start,
	Self_Closing_Tag_End,
	Assign,
	Comment_Start,
	Comment_End,
	Double_Quote_String_Literal,
	Single_Quote_String_Literal,
	Raw_Text,
	Doctype,
}

Lexer :: struct {
	cursor: u32,
	source: string,
}

next :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	if peek := peek(l, len(DOCTYPE_LITERAL)); peek == DOCTYPE_LITERAL {
		start := l.cursor
		if !advance_until(l, `>`) do return t, false
		end := l.cursor
		defer advance(l)
		return Token{kind = .Doctype, start = start, end = end}, true
	}

	peek := peek(l)
	if peek == "" {
		return t, false
	}

	if tok, found := lex_token(l); found {
		return tok, true
	}

	// Advance until we find an interesting token.
	// The cursor is reset to undo the advancing that occurs within lex_token.
	start := l.cursor
	for {
		if !advance(l) {
			break
		}

		probe := l.cursor
		_, found := lex_token(l)
		l.cursor = probe

		if found {
			break
		}
	}
	end := l.cursor - 1

	return Token{kind = .Raw_Text, start = start, end = end}, true
}

@(private = "file")
lex_token :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	if peek := peek(l, 4); peek == "<!--" {
		defer advance(l, 4)
		return Token{kind = .Comment_Start, start = l.cursor, end = l.cursor + 3}, true
	}

	if peek := peek(l, 3); peek == "-->" {
		defer advance(l, 3)
		return Token{kind = .Comment_End, start = l.cursor, end = l.cursor + 2}, true
	}

	if peek := peek(l, 2); peek != "" && peek[0] == '<' && unicode.is_letter(rune(peek[1])) {
		advance(l)
		start := l.cursor
		if !advance_while_letters(l) do return
		end := l.cursor
		defer advance(l)
		return Token{kind = .Open_Tag_Start, start = start, end = end}, true
	}

	if peek := peek(l, 2); peek == "</" {
		advance(l, 2)
		start := l.cursor
		if !advance_while_letters(l) do return
		end := l.cursor
		defer advance(l)
		return Token{kind = .Close_Tag_Start, start = start, end = end}, true
	}

	if peek := peek(l, 2); peek == "/>" {
		defer advance(l, 2)
		return Token{kind = .Self_Closing_Tag_End, start = l.cursor, end = l.cursor + 1}, true
	}

	if peek := peek(l, 1); peek == ">" {
		defer advance(l, 1)
		return Token{kind = .Tag_End, start = l.cursor, end = l.cursor}, true
	}

	if peek := peek(l, 1); peek == "=" {
		defer advance(l, 1)
		return Token{kind = .Assign, start = l.cursor, end = l.cursor}, true
	}

	if peek := peek(l, 1); peek == `"` {
		start := l.cursor
		advance(l, 1)
		if !advance_until(l, `"`) do return t, false
		end := l.cursor
		defer advance(l, 1)
		return Token{kind = .Double_Quote_String_Literal, start = start, end = end}, true
	}

	if peek := peek(l, 1); peek == `'` {
		start := l.cursor
		advance(l, 1)
		if !advance_until(l, `'`) do return t, false
		end := l.cursor
		defer advance(l, 1)
		return Token{kind = .Single_Quote_String_Literal, start = start, end = end}, true
	}

	return

}

expect :: proc(l: ^Lexer, kind: Token_Kind) -> (t: Token, ok: bool) {
	t = next(l) or_return
	return t, token_kind(t) == kind
}

advance :: proc(l: ^Lexer, step: u32 = 1) -> (ok: bool) {
	l.cursor += step
	return l.cursor < u32(len(l.source))
}

// advance_until advances the cursor until the source at the cursor
// matches `target`. Returns true if a match was found, false on EOF.
advance_until :: proc(l: ^Lexer, target: string) -> bool {
	for {
		if peek(l, u32(len(target))) == target {
			return true
		}
		if !advance(l) {
			return false
		}
	}
}

// advance_while_letters advances the cursor while the byte at cursor+1
// is a letter, digit, hyphen, or underscore (digits allow tag names like h1).
// Returns true if stopped at a non-identifier byte, false on EOF.
advance_while_letters :: proc(l: ^Lexer) -> bool {
	for {
		b, ok := peek_byte(l, 1)
		if !ok {
			return false
		}
		if !(unicode.is_letter(rune(b)) || unicode.is_digit(rune(b)) || b == '-' || b == '_') {
			return true
		}
		if !advance(l) {
			return false
		}
	}
}

// advance_until_space advances the cursor until the byte at cursor+1
// is whitespace. Returns true if stopped, false on EOF.
advance_until_space :: proc(l: ^Lexer) -> bool {
	for {
		b, ok := peek_byte(l, 1)
		if !ok {
			return false
		}
		if unicode.is_space(rune(b)) {
			return true
		}
		if !advance(l) {
			return false
		}
	}
}

// advance_until_space_or advances the cursor until the byte at cursor+1
// is whitespace or equals `or`. Returns true if stopped, false on EOF.
advance_until_space_or :: proc(l: ^Lexer, or: byte) -> bool {
	for {
		b, ok := peek_byte(l, 1)
		if !ok {
			return false
		}
		if unicode.is_space(rune(b)) || b == or {
			return true
		}
		if !advance(l) {
			return false
		}
	}
}

peek :: proc(l: ^Lexer, step: u32 = 1) -> (p: string) {
	start := l.cursor
	end := l.cursor + step

	if end > u32(len(l.source)) {
		return ""
	}

	return l.source[start:end]
}

// peek_byte returns the byte at cursor+offset without advancing.
peek_byte :: proc(l: ^Lexer, offset: u32 = 0) -> (b: byte, ok: bool) {
	pos := l.cursor + offset
	if pos >= u32(len(l.source)) {
		return 0, false
	}
	return l.source[pos], true
}

// peek_token returns the next token without advancing the lexer.
peek_token :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	start := l.cursor
	defer l.cursor = start
	return next(l)
}

skip_space :: proc(l: ^Lexer) {
	for {
		b, ok := peek_byte(l)
		if !ok {
			return
		}
		if !unicode.is_space(rune(b)) {
			return
		}
		if !advance(l) {
			return
		}
	}
}

// token_kind returns the kind for the token.
token_kind :: proc(t: Token) -> Token_Kind {
	return t.kind
}

// token_lookup returns the substring corresponding to the token.
// For atoms (end == start) this is the single byte at `start`;
// for spans it is the inclusive range [start, end].
token_lookup :: proc(t: Token, text: string) -> string {
	return text[t.start:t.end + 1]
}
