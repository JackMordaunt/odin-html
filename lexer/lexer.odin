package lexer

import "core:strings"
import "core:unicode"

DOCTYPE_LITERAL :: "<!DOCTYPE"

// Pre-computed bit-set of all bytes that can begin a token (the switch
// arms of lex_token). Used by find_token_start for a branch-free scan
// instead of calling is_token_start_byte (a function + switch per byte).
// Real HTML is dominated by long text runs where >99% of bytes are
// prose (letters, spaces, punctuation) — none of which are in this set —
// so the scan skips them in one bit-test per byte.
//
// Ascii_Set is [8]u32 where bit (c&31) of word (c>>5) is set. The
// token-start bytes are: '<'(0x3C) '>'(0x3E) '='(0x3D) '"'(0x22)
// '\''(0x27) '-'(0x2D) '/'(0x2F). All are in word 1 (0x20-0x3F).
// Word 0 (0x00-0x1F) is all-zero.
@(private = "file")
TOKEN_START_SET := strings.Ascii_Set{0, 0x7000_A084, 0, 0, 0, 0, 0, 0}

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
	first, has := peek_byte(l)
	if !has {
		return t, false
	}

	if first == '<' {
		if peek := peek(l, len(DOCTYPE_LITERAL)); peek == DOCTYPE_LITERAL {
			start := l.cursor
			if !advance_until(l, `>`) do return t, false
			end := l.cursor
			defer advance(l)
			return Token{kind = .Doctype, start = start, end = end}, true
		}
	}

	if tok, found := lex_token(l); found {
		return tok, true
	}

	// Raw text: scan forward to the next position where a token starts.
	// The skip loop hops over bytes that cannot begin any token (letters,
	// spaces — the bulk of a document), only running the full lex_token
	// cascade at candidate bytes.
	n := u32(len(l.source))
	start := l.cursor
	scan: for {
		if !advance(l) {
			break scan
		}
		l.cursor = find_token_start(l.source, l.cursor)
		if l.cursor >= n {
			break scan
		}

		probe := l.cursor
		_, found := lex_token(l)
		l.cursor = probe

		if found {
			break scan
		}
	}
	end := l.cursor - 1

	return Token{kind = .Raw_Text, start = start, end = end}, true
}

// is_token_start_byte reports whether a byte can begin any token: every
// arm of lex_token starts with one of these. Kept for reference; the hot
// path uses find_token_start with TOKEN_START_SET instead.
@(private = "file")
is_token_start_byte :: proc(b: byte) -> bool {
	return strings.ascii_set_contains(TOKEN_START_SET, b)
}

// find_token_start returns the index of the first byte at or after `from`
// that can begin a token, or len(source) if there is none.
@(private = "file")
find_token_start :: proc(source: string, from: u32) -> u32 {
	seg := source[from:]
	for i in 0 ..< len(seg) {
		if strings.ascii_set_contains(TOKEN_START_SET, seg[i]) {
			return from + u32(i)
		}
	}
	return from + u32(len(seg))
}

// is_name_start_byte matches the original tag-name-start test:
// unicode.is_letter over the single byte (Latin-1 range included).
@(private = "file")
is_name_start_byte :: proc(b: byte) -> bool {
	switch b {
	case 'a' ..= 'z', 'A' ..= 'Z':
		return true
	}
	return b >= 0x80 && unicode.is_letter(rune(b))
}

// is_name_byte matches the original tag-name-continuation test:
// letter, digit, hyphen, or underscore.
@(private = "file")
is_name_byte :: proc(b: byte) -> bool {
	switch b {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_':
		return true
	}
	return b >= 0x80 && (unicode.is_letter(rune(b)) || unicode.is_digit(rune(b)))
}

@(private = "file")
lex_token :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	b, has := peek_byte(l)
	if !has {
		return
	}

	switch b {
	case '<':
		if peek := peek(l, 4); peek == "<!--" {
			defer advance(l, 4)
			return Token{kind = .Comment_Start, start = l.cursor, end = l.cursor + 3}, true
		}

		next_b, next_has := peek_byte(l, 1)
		if !next_has {
			return
		}
		if is_name_start_byte(next_b) {
			advance(l)
			start := l.cursor
			if !advance_while_letters(l) do return
			end := l.cursor
			defer advance(l)
			return Token{kind = .Open_Tag_Start, start = start, end = end}, true
		}
		if next_b == '/' {
			advance(l, 2)
			start := l.cursor
			if !advance_while_letters(l) do return
			end := l.cursor
			defer advance(l)
			return Token{kind = .Close_Tag_Start, start = start, end = end}, true
		}
		return

	case '-':
		if peek := peek(l, 3); peek == "-->" {
			defer advance(l, 3)
			return Token{kind = .Comment_End, start = l.cursor, end = l.cursor + 2}, true
		}
		return

	case '/':
		if next_b, next_has := peek_byte(l, 1); next_has && next_b == '>' {
			defer advance(l, 2)
			return Token{kind = .Self_Closing_Tag_End, start = l.cursor, end = l.cursor + 1}, true
		}
		return

	case '>':
		defer advance(l, 1)
		return Token{kind = .Tag_End, start = l.cursor, end = l.cursor}, true

	case '=':
		defer advance(l, 1)
		return Token{kind = .Assign, start = l.cursor, end = l.cursor}, true

	case '"':
		start := l.cursor
		advance(l, 1)
		if !advance_until(l, `"`) do return t, false
		end := l.cursor
		defer advance(l, 1)
		return Token{kind = .Double_Quote_String_Literal, start = start, end = end}, true

	case '\'':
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
	// Single-byte targets (quotes, '>') are the common case:
	// index_byte is SIMD-accelerated in core.
	if len(target) == 1 {
		rel := strings.index_byte(l.source[l.cursor:], target[0])
		if rel < 0 {
			l.cursor = u32(len(l.source))
			return false
		}
		l.cursor += u32(rel)
		return true
	}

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
		if !is_name_byte(b) {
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
