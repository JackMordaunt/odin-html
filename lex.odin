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

Token :: struct {
	kind:  Token_Kind,
	start: u32,
	end:   u32,
}

Token_Kind :: enum u8 {
	Empty,
	Doctype,
	Tag_Start,
	Tag_End,
	Tag_Self_Closing,
	Comment,
	Text,
	Error,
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
		return Token{kind = .Doctype, start = start, end = end}, true
	}

	peek := lexer_peek(l)
	if peek == "" {
		return t, false
	}

	if t, ok := _lexer_next(l); ok {
		return t, true
	}

	// Advance until we find an interesting token.
	// The cursor is reset to undo the advancing that occurs within _lexer_next.
	// This lets us "advance until token" to consume text; anything that isn't a 
	// token is text.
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

	return Token{kind = .Text, start = start, end = end}, true
}

@(private = "file")
_lexer_next :: proc(l: ^Lexer) -> (t: Token, ok: bool) {
	if peek := lexer_peek(l, 4); peek == "<!--" {
		start := l.cursor
		if !lexer_advance_until(l, "-->") do return
		lexer_advance(l, 2)
		end := l.cursor

		defer lexer_advance(l)
		return Token{kind = .Comment, start = start, end = end}, true
	}

	if peek := lexer_peek(l, 2); peek == "</" {
		start := l.cursor
		lexer_advance(l, 2)
		if !lexer_advance_until(l, ">", "<") do return
		end := l.cursor

		kind: Token_Kind = .Tag_End
		if l.source[l.cursor] == '<' {
			kind = .Error
			end -= 1
		}

		defer if kind != .Error do lexer_advance(l)
		return Token{kind = .Tag_End, start = start, end = end}, true
	}

	if peek := lexer_peek(l, 2); peek != "" && peek[0] == '<' && unicode.is_letter(rune(peek[1])) {
		start := l.cursor
		lexer_advance(l, 1)
		if !lexer_advance_until(l, ">", "<") do return
		end := l.cursor

		kind: Token_Kind = .Tag_Start
		if l.source[l.cursor] == '<' {
			kind = .Error
			end -= 1
		} else if l.source[l.cursor - 1] == '/' {
			kind = .Tag_Self_Closing
		}

		defer if kind != .Error do lexer_advance(l)
		return Token{kind = kind, start = start, end = end}, true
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
	lexer_advance_until_string_list,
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
	return lexer_advance_until_proc(l, proc(l: ^Lexer) -> (ok: bool) {
		target := cast(^string)(context.user_ptr)
		return lexer_peek(l, u32(len(target))) == target^
	})
}

lexer_advance_until_string_list :: proc(l: ^Lexer, target: ..string) -> bool {
	target := target
	context.user_ptr = &target
	return lexer_advance_until_proc(l, proc(l: ^Lexer) -> (ok: bool) {
		target := cast(^[]string)(context.user_ptr)
		for t in target {
			if lexer_peek(l, u32(len(t))) == t do return true
		}
		return false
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
	return t.kind
}

// token_lookup returns the substring corresponding to the token.
token_lookup :: proc(t: Token, text: string) -> string {
	return text[t.start:t.end + 1]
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
		if ok {
			append(&got, token)
		}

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
test_lexer_advance_until_string :: proc(t: ^testing.T) {
	l: Lexer
	l.source = "0123456789"

	{
		ok := lexer_advance_until_string(&l, "6")
		testing.expect(t, ok)
		testing.expect_value(t, l.cursor, 6)
	}

	{
		ok := lexer_advance_until_string(&l, "67")
		testing.expect(t, ok)
		testing.expect_value(t, l.cursor, 6)
	}

	{
		ok := lexer_advance_until_string(&l, "678")
		testing.expect(t, ok)
		testing.expect_value(t, l.cursor, 6)
	}

	{
		ok := lexer_advance_until_string(&l, "10")
		testing.expect(t, ok)
		testing.expect_value(t, l.cursor, u32(len(l.source)))
	}
}

@(test)
test_lexer_advance_until_string_list :: proc(t: ^testing.T) {
	l: Lexer
	l.source = "0123456789"

	{
		ok := lexer_advance_until_string_list(&l, "6", "7")
		testing.expect(t, ok)
		testing.expect_value(t, l.cursor, 6)
	}

	{
		ok := lexer_advance_until_string_list(&l, "7", "6")
		testing.expect(t, ok)
		testing.expect_value(t, l.cursor, 6)
	}
}

@(test)
test_lex_comment :: proc(t: ^testing.T) {
	source := "<!-- comment -->"
	want := []Token{Token{kind = .Comment, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_comment_2 :: proc(t: ^testing.T) {
	source := "<!--comment-->"
	want := []Token{Token{kind = .Comment, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_comment_3 :: proc(t: ^testing.T) {
	source := "<!-- \ncomment\n -->"
	want := []Token{Token{kind = .Comment, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_doctype :: proc(t: ^testing.T) {
	source := "<!DOCTYPE html>"
	want := []Token{Token{kind = .Doctype, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_exotic_doctype :: proc(t: ^testing.T) {
	source := "<!DOCTYPE foobar>"
	want := []Token{Token{kind = .Doctype, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_self_closing_tag :: proc(t: ^testing.T) {
	source := `<tag />`
	want := []Token{Token{kind = .Tag_Self_Closing, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_self_closing_tag_2 :: proc(t: ^testing.T) {
	source := `<tag/>`
	want := []Token{Token{kind = .Tag_Self_Closing, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_open_tag :: proc(t: ^testing.T) {
	source := "<tag>"
	want := []Token{Token{kind = .Tag_Start, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_close_tag :: proc(t: ^testing.T) {
	source := "</tag>"
	want := []Token{Token{kind = .Tag_End, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_tag_pair :: proc(t: ^testing.T) {
	source := "<tag></tag>"
	want := []Token {
		Token{kind = .Tag_Start, start = 0, end = 4},
		Token{kind = .Tag_End, start = 5, end = 10},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_tag_pair_with_comment :: proc(t: ^testing.T) {
	source := "<tag><!--comment--></tag>"
	want := []Token {
		Token{kind = .Tag_Start, start = 0, end = 4},
		Token{kind = .Comment, start = 5, end = 18},
		Token{kind = .Tag_End, start = 19, end = 24},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_open_tag_value_attribute :: proc(t: ^testing.T) {
	source := `<tag class=".style">`
	want := []Token{Token{kind = .Tag_Start, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_open_tag_naked_attribute :: proc(t: ^testing.T) {
	source := `<tag class=".style" foobar>`
	want := []Token{Token{kind = .Tag_Start, start = 0, end = u32(len(source) - 1)}}
	_lexer_test(t, source, want)
}

@(test)
test_lex_nested_tags :: proc(t: ^testing.T) {
	source := `<tag><ul><li>one</li><li>two</li></ul></tag>`
	want := []Token {
		Token{kind = .Tag_Start, start = 0, end = 4},
		Token{kind = .Tag_Start, start = 5, end = 8},
		Token{kind = .Tag_Start, start = 9, end = 12},
		Token{kind = .Text, start = 13, end = 15},
		Token{kind = .Tag_End, start = 16, end = 20},
		Token{kind = .Tag_Start, start = 21, end = 24},
		Token{kind = .Text, start = 25, end = 27},
		Token{kind = .Tag_End, start = 28, end = 32},
		Token{kind = .Tag_End, start = 33, end = 37},
		Token{kind = .Tag_End, start = 38, end = 43},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_raw_text_less_than :: proc(t: ^testing.T) {
	source := `<tag> 1 < 2 </tag>`
	want := []Token {
		Token{kind = .Tag_Start, start = 0, end = 4},
		Token{kind = .Text, start = 5, end = 11},
		Token{kind = .Tag_End, start = 12, end = 17},
	}
	_lexer_test(t, source, want)
}

@(test)
test_lex_invalid_tag :: proc(t: ^testing.T) {
	source := `<tag> one <two </tag>`
	want := []Token {
		Token{kind = .Tag_Start, start = 0, end = 4},
		Token{kind = .Text, start = 5, end = 9},
		Token{kind = .Error, start = 10, end = 14},
		Token{kind = .Tag_End, start = 15, end = 20},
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

			name := strconv.itoa(buf[:], int(time.time_to_unix(time.now())))

			if err := os.make_directory("fuzzdata", 0o755); err != nil && err != os.EEXIST {
				log.errorf("preparing fuzzdata directory: %w", err)
			}

			file_path := filepath.join([]string{"fuzzdata", name})
			defer delete(file_path)

			f, err := os.open(file_path, os.O_CREATE | os.O_RDWR | os.O_APPEND, 0o644)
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

		entries, entries_err := os.read_dir(dir, -1)
		if entries_err != os.ERROR_NONE {
			log.errorf("reading fuzzdata entries: %v", err)
		}

		defer {
			for entry in entries {
				os.file_info_delete(entry)
			}
			delete(entries)
		}

		for entry in entries {
			input, input_err := os.read_entire_file_or_err(entry.fullpath)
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

random_string :: proc(char_set: string, length: int) -> strings.Builder {
	b: strings.Builder

	for ii in 0 ..< length {
		strings.write_byte(&b, char_set[rand.int_max(len(char_set))])
	}

	return b
}

