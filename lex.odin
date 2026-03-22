package html

import "core:log"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode"

DOCTYPE_LITERAL :: "<!DOCTYPE"

Token_Span :: struct {
	kind:  Token_Kind,
	start: u32,
	end:   u32,
}

Token_Atom :: struct {
	kind:  Token_Kind,
	start: u32,
}

Token :: union {
	Token_Atom,
	Token_Span,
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

lexer_next :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	if peek := lexer_peek(l, len(DOCTYPE_LITERAL)); peek == DOCTYPE_LITERAL {
		start := l.cursor
		if !lexer_advance_until(l, `>`) do return t, false
		end := l.cursor
		defer lexer_advance(l)
		return Token_Span{kind = .Doctype, start = start, end = end}, true
	}

	peek := lexer_peek(l)
	if peek == "" {
		return nil, false
	}

	if t, ok := _lexer_next(l); ok {
		return t, true
	}

	// Advance until we find an interesting token.
	// The cursor is reset to undo the advancing that occurs within _lexer_next.
	start := l.cursor
	for {
		if !lexer_advance(l) {
			break
		}

		start := l.cursor
		_, ok := _lexer_next(l)
		l.cursor = start

		if ok {
			break
		}
	}
	end := l.cursor - 1

	return Token_Span{kind = .Raw_Text, start = start, end = end}, true
}

@(private = "file")
_lexer_next :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	if peek := lexer_peek(l, 4); peek == "<!--" {
		defer lexer_advance(l, 4)
		return Token_Span{kind = .Comment_Start, start = l.cursor, end = l.cursor + 3}, true
	}

	if peek := lexer_peek(l, 3); peek == "-->" {
		defer lexer_advance(l, 3)
		return Token_Span{kind = .Comment_End, start = l.cursor, end = l.cursor + 2}, true
	}

	if peek := lexer_peek(l, 2); peek != "" && peek[0] == '<' && unicode.is_letter(rune(peek[1])) {
		lexer_advance(l)
		start := l.cursor
		if !lexer_advance_while_letters(l) do return
		end := l.cursor
		defer lexer_advance(l)
		return Token_Span{kind = .Open_Tag_Start, start = start, end = end}, true
	}

	if peek := lexer_peek(l, 2); peek == "</" {
		lexer_advance(l, 2)
		start := l.cursor
		if !lexer_advance_while_letters(l) do return
		end := l.cursor
		defer lexer_advance(l)
		return Token_Span{kind = .Close_Tag_Start, start = start, end = end}, true
	}

	if peek := lexer_peek(l, 2); peek == "/>" {
		defer lexer_advance(l, 2)
		return Token_Span{kind = .Self_Closing_Tag_End, start = l.cursor, end = l.cursor + 1}, true
	}

	if peek := lexer_peek(l, 1); peek == ">" {
		defer lexer_advance(l, 1)
		return Token_Atom{kind = .Tag_End, start = l.cursor}, true
	}

	if peek := lexer_peek(l, 1); peek == "=" {
		defer lexer_advance(l, 1)
		return Token_Atom{kind = .Assign, start = l.cursor}, true
	}

	if peek := lexer_peek(l, 1); peek == `"` {
		start := l.cursor
		lexer_advance(l, 1)
		if !lexer_advance_until(l, `"`) do return t, false
		end := l.cursor
		defer lexer_advance(l, 1)
		return Token_Span{kind = .Double_Quote_String_Literal, start = start, end = end}, true
	}

	if peek := lexer_peek(l, 1); peek == `'` {
		start := l.cursor
		lexer_advance(l, 1)
		if !lexer_advance_until(l, `'`) do return t, false
		end := l.cursor
		defer lexer_advance(l, 1)
		return Token_Span{kind = .Single_Quote_String_Literal, start = start, end = end}, true
	}

	return

}

lexer_expect :: proc(l: ^Lexer, kind: Token_Kind) -> (t: Token, ok: bool) {
	t = lexer_next(l) or_return
	return t, token_kind(t) == kind
}

lexer_advance :: proc(l: ^Lexer, step: u32 = 1) -> (ok: bool) {
	l.cursor += step
	return l.cursor < u32(len(l.source))
}

lexer_advance_until :: proc {
	lexer_advance_until_string,
	lexer_advance_until_proc,
}

lexer_advance_while_letters :: proc(l: ^Lexer) -> bool {
	return lexer_advance_until_proc(l, proc(l: ^Lexer) -> bool {
		peek := lexer_peek(l, 2)
		if peek == "" {
			return false
		}
		return !(unicode.is_letter(rune(peek[1])) || peek[1] == '-' || peek[1] == '_')
	})
}

lexer_advance_until_space :: proc(l: ^Lexer) -> bool {
	return lexer_advance_until_proc(l, proc(l: ^Lexer) -> bool {
		peek := lexer_peek(l, 2)
		if peek == "" {
			return false
		}
		return unicode.is_space(rune(peek[1]))
	})
}

lexer_advance_until_space_or :: proc(l: ^Lexer, or: byte) -> bool {
	or := or
	context.user_ptr = &or
	return lexer_advance_until_proc(l, proc(l: ^Lexer) -> bool {
		or: ^byte = auto_cast context.user_ptr
		peek := lexer_peek(l, 2)
		if peek == "" {
			return false
		}
		return unicode.is_space(rune(peek[1])) || peek[1] == or^
	})
}

lexer_advance_until_string :: proc(l: ^Lexer, target: string) -> bool {
	target := target
	context.user_ptr = &target
	return lexer_advance_until_proc(l, proc(l: ^Lexer) -> bool {
		target := cast(^string)(context.user_ptr)
		return lexer_peek(l) == target^
	})
}

lexer_advance_until_proc :: proc(l: ^Lexer, predicate: proc(l: ^Lexer) -> bool) -> bool {
	for {
		if predicate(l) {
			return true
		}
		if !lexer_advance(l) {
			return false
		}
	}
}

lexer_peek :: proc(l: ^Lexer, step: u32 = 1) -> (p: string) {
	start := l.cursor
	end := l.cursor + step

	if end > u32(len(l.source)) {
		return ""
	}

	return l.source[start:end]
}

// lexer_peek_token returns the next token without advancing the lexer.
lexer_peek_token :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	start := l.cursor
	defer l.cursor = start
	return lexer_next(l)
}

lexer_skip_space :: proc(l: ^Lexer) {
	lexer_advance_until_proc(l, proc(l: ^Lexer) -> bool {
		peek := lexer_peek(l)

		if peek == "" {
			return true
		}

		return !unicode.is_space(rune(peek[0]))
	})
}

// token_kind returns the kind for the token.
token_kind :: proc(t: Token) -> Token_Kind {
	switch t in t {
	case Token_Atom:
		return t.kind
	case Token_Span:
		return t.kind
	}
	return nil
}

// token_lookup returns the substring corresponding to the token.
token_lookup :: proc(t: Token, text: string) -> string {
	switch t in t {
	case Token_Atom:
		return text[t.start:t.start + 1]
	case Token_Span:
		return text[t.start:t.end + 1]
	}
	return ""
}

@(private = "file")
_lexer_test :: proc(t: ^testing.T, source: string, want: []Token, loc := #caller_location) {
	defer free_all()

	lexer: Lexer
	lexer.source = source

	got: [dynamic]Token

	defer if testing.failed(t) {
		log.debugf("got: %v", got)
	}

	for ii := 0; true; ii += 1 {
		token, ok := lexer_next(&lexer)
		append(&got, token)

		log.debugf("%d/%d: token %v %v", ii + 1, len(want), ok, token, location = loc)
		log.debugf("lexer: %v", lexer, location = loc)

		if !ok {
			if ii <= len(want) - 1 {
				log.errorf(
					"short output: got %d tokens; (%v), want %d %v",
					ii,
					token,
					len(want),
					want,
					location = loc,
				)
			}
			break
		}

		if ii >= len(want) {
			log.errorf("got more tokens than expected: %v", token, location = loc)
		} else {
			testing.expect_value(t, token, want[ii], loc = loc)
		}
	}
}

@(test)
test_lex_comment :: proc(t: ^testing.T) {
	source := "<!-- comment -->"
	want := []Token {
		Token_Span{kind = .Comment_Start, start = 0, end = 3},
		Token_Span{kind = .Raw_Text, start = 4, end = 12},
		Token_Span{kind = .Comment_End, start = 13, end = 15},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_comment_2 :: proc(t: ^testing.T) {
	source := "<!--comment-->"
	want := []Token {
		Token_Span{kind = .Comment_Start, start = 0, end = 3},
		Token_Span{kind = .Raw_Text, start = 4, end = 10},
		Token_Span{kind = .Comment_End, start = 11, end = 13},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_comment_3 :: proc(t: ^testing.T) {
	source := "<!-- \ncomment\n -->"
	want := []Token {
		Token_Span{kind = .Comment_Start, start = 0, end = 3},
		Token_Span{kind = .Raw_Text, start = 4, end = 14},
		Token_Span{kind = .Comment_End, start = 15, end = 17},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_doctype :: proc(t: ^testing.T) {
	source := "<!DOCTYPE html>"
	want := []Token{Token_Span{kind = .Doctype, start = 0, end = 14}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_exotic_doctype :: proc(t: ^testing.T) {
	source := "<!DOCTYPE foobar>"
	want := []Token{Token_Span{kind = .Doctype, start = 0, end = 16}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_self_closing_tag :: proc(t: ^testing.T) {
	source := `<tag />`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Span{kind = .Raw_Text, start = 4, end = 4},
		Token_Span{kind = .Self_Closing_Tag_End, start = 5, end = 6},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_self_closing_tag_2 :: proc(t: ^testing.T) {
	source := `<tag/>`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Span{kind = .Self_Closing_Tag_End, start = 4, end = 5},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_open_tag :: proc(t: ^testing.T) {
	source := "<tag>"
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Atom{kind = .Tag_End, start = 4},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_close_tag :: proc(t: ^testing.T) {
	source := "</tag>"
	want := []Token {
		Token_Span{kind = .Close_Tag_Start, start = 2, end = 4},
		Token_Atom{kind = .Tag_End, start = 5},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_tag_pair :: proc(t: ^testing.T) {
	source := "<tag></tag>"
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Atom{kind = .Tag_End, start = 4},
		Token_Span{kind = .Close_Tag_Start, start = 7, end = 9},
		Token_Atom{kind = .Tag_End, start = 10},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_tag_pair_with_comment :: proc(t: ^testing.T) {
	source := "<tag><!--comment--></tag>"
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Atom{kind = .Tag_End, start = 4},
		Token_Span{kind = .Comment_Start, start = 5, end = 8},
		Token_Span{kind = .Raw_Text, start = 9, end = 15},
		Token_Span{kind = .Comment_End, start = 16, end = 18},
		Token_Span{kind = .Close_Tag_Start, start = 21, end = 23},
		Token_Atom{kind = .Tag_End, start = 24},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_open_tag_value_attribute :: proc(t: ^testing.T) {
	source := `<tag class=".style">`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Span{kind = .Raw_Text, start = 4, end = 9},
		Token_Atom{kind = .Assign, start = 10},
		Token_Span{kind = .Double_Quote_String_Literal, start = 11, end = 18},
		Token_Atom{kind = .Tag_End, start = 19},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_open_tag_naked_attribute :: proc(t: ^testing.T) {
	source := `<tag class=".style" foobar>`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Span{kind = .Raw_Text, start = 4, end = 9},
		Token_Atom{kind = .Assign, start = 10},
		Token_Span{kind = .Double_Quote_String_Literal, start = 11, end = 18},
		Token_Span{kind = .Raw_Text, start = 19, end = 25},
		Token_Atom{kind = .Tag_End, start = 26},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_nested_tags :: proc(t: ^testing.T) {
	source := `<tag><ul><li>one</li><li>two</li></ul></tag>`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Atom{kind = .Tag_End, start = 4},
		Token_Span{kind = .Open_Tag_Start, start = 6, end = 7},
		Token_Atom{kind = .Tag_End, start = 8},
		Token_Span{kind = .Open_Tag_Start, start = 10, end = 11},
		Token_Atom{kind = .Tag_End, start = 12},
		Token_Span{kind = .Raw_Text, start = 13, end = 15},
		Token_Span{kind = .Close_Tag_Start, start = 18, end = 19},
		Token_Atom{kind = .Tag_End, start = 20},
		Token_Span{kind = .Open_Tag_Start, start = 22, end = 23},
		Token_Atom{kind = .Tag_End, start = 24},
		Token_Span{kind = .Raw_Text, start = 25, end = 27},
		Token_Span{kind = .Close_Tag_Start, start = 30, end = 31},
		Token_Atom{kind = .Tag_End, start = 32},
		Token_Span{kind = .Close_Tag_Start, start = 35, end = 36},
		Token_Atom{kind = .Tag_End, start = 37},
		Token_Span{kind = .Close_Tag_Start, start = 40, end = 42},
		Token_Atom{kind = .Tag_End, start = 43},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_raw_text_less_than :: proc(t: ^testing.T) {
	source := `<tag> 1 < 2 </tag>`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Atom{kind = .Tag_End, start = 4},
		Token_Span{kind = .Raw_Text, start = 5, end = 11},
		Token_Span{kind = .Close_Tag_Start, start = 14, end = 16},
		Token_Atom{kind = .Tag_End, start = 17},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_invalid_tag :: proc(t: ^testing.T) {
	source := `<tag> one <two </tag>`
	want := []Token {
		Token_Span{kind = .Open_Tag_Start, start = 1, end = 3},
		Token_Atom{kind = .Tag_End, start = 4},
		Token_Span{kind = .Raw_Text, start = 5, end = 9},
		Token_Span{kind = .Open_Tag_Start, start = 11, end = 13},
		Token_Span{kind = .Raw_Text, start = 14, end = 14},
		Token_Span{kind = .Close_Tag_Start, start = 17, end = 19},
		Token_Atom{kind = .Tag_End, start = 20},
	}
	_lexer_test(t, source, want)
}

FUZZ_ENABLED :: #config(FUZZ, false)
FUZZ_RUN_FAILED :: #config(FUZZ_RUN_FAILED, false)

@(test)
@(disabled = !FUZZ_ENABLED)
test_lex_fuzz_lexer :: proc(t: ^testing.T) {
	if !FUZZ_ENABLED do return

	target: string

	// cleanup saves the failed fuzz target to a file.
	testing.cleanup(t, proc(userdata: rawptr) {
			target: ^string = auto_cast userdata

			if target == nil || target^ == "" {
				return
			}

			buf: [64]byte

			name := strconv.write_int(buf[:], time.time_to_unix(time.now()), 10)

			if err := os.make_directory("fuzzdata", transmute(os.Permissions)u32(0o755));
			   err != nil && err != os.General_Error.Exist {
				log.errorf("preparing fuzzdata directory: %w", err)
			}

			file_path, _ := filepath.join([]string{"fuzzdata", name}, context.allocator)
			defer delete(file_path)

			f, err := os.open(
				file_path,
				os.O_CREATE | os.O_RDWR | os.O_APPEND,
				transmute(os.Permissions)u32(0o644),
			)
			if err != os.ERROR_NONE {
				log.errorf("cannot open fuzz corpus file: %v", err)
			}

			defer os.close(f)

			if _, err := os.write_string(f, target^); err != nil {
				log.errorf("writing to fuzz corpus file: %v", err)
			}

		}, &target)

	log.info("fuzzing ...")

	// Run the known failed fuzz corpus.
	if FUZZ_RUN_FAILED {
		dir, err := os.open("fuzzdata")
		if err != os.ERROR_NONE {
			log.errorf("opening fuzzdata directory: %v", err)
		}

		defer os.close(dir)

		entries, entries_err := os.read_dir(dir, -1, context.allocator)
		if entries_err != os.ERROR_NONE {
			log.errorf("reading fuzzdata entries: %v", err)
		}

		defer {
			for entry in entries {
				os.file_info_delete(entry, context.allocator)
			}
			delete(entries)
		}

		for entry in entries {
			input, input_err := os.read_entire_file_from_path(entry.fullpath, context.allocator)
			if input_err != os.ERROR_NONE {
				log.errorf("reading fuzzdata entry: %v", input_err)
				continue
			}

			l: Lexer
			l.source = string(input)

			log.debugf("%q", l.source)
			lexer_print_tokens(&l)
		}

		return
	}

	// Explore new randomized inputs.

	rand.reset(t.seed)

	// Define the pool characters.
	// Whitespace and angle brackets are weighted higher.
	character_set :: "abcdefghijklmnopqrstuvwxyz        <<<<<>>>>>/=\"!"

	for ii := 1; true; ii += 1 {
		source := random_string(character_set, rand.int_max(100))
		defer strings.builder_destroy(&source)

		src := strings.to_string(source)
		target = src

		l: Lexer
		l.source = src

		for {
			_, ok := lexer_next(&l)
			if !ok {
				break
			}
		}
	}
}

lexer_print_tokens :: proc(l: ^Lexer) {
	for token in lexer_next(l) {
		context.allocator = context.temp_allocator
		defer free_all()
		switch token in token {
		case Token_Atom:
			log.debug(token)
			log.debugf("\t: %q \t(%v)", rune(l.source[token.start]), token)
			log.debugf("\t: %v", l.source)
			log.debugf("\t: %v^", strings.repeat(" ", int(token.start)))
		case Token_Span:
			log.debugf("\t: %q \t(%v)", l.source[token.start:token.end + 1], token)
			log.debugf("\t: %v", l.source)
			padding := strings.repeat(" ", int(token.start))
			underline := ""
			if token.end - token.start - 1 >= 0 {
				underline = strings.repeat("_", int(token.end - token.start - 1))
			}
			log.debugf("\t: %v^%v^", padding, underline)
		}
	}
}

random_string :: proc(char_set: string, length: int) -> strings.Builder {
	b: strings.Builder

	for ii in 0 ..< length {
		strings.write_byte(&b, char_set[rand.int_max(len(char_set))])
	}

	return b
}
