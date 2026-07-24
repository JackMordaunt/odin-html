package lexer

import "core:log"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
check_tokens :: proc(t: ^testing.T, source: string, want: []Token, loc := #caller_location) {
	defer free_all()

	l: Lexer
	l.source = source

	got: [dynamic]Token

	defer if testing.failed(t) {
		log.debugf("got: %v", got)
	}

	for ii := 0; true; ii += 1 {
		token, ok := next(&l)
		append(&got, token)

		log.debugf("%d/%d: token %v %v", ii + 1, len(want), ok, token, location = loc)
		log.debugf("lexer: %v", l, location = loc)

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
		Token{kind = .Comment_Start, start = 0, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 12},
		Token{kind = .Comment_End, start = 13, end = 15},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_comment_2 :: proc(t: ^testing.T) {
	source := "<!--comment-->"
	want := []Token {
		Token{kind = .Comment_Start, start = 0, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 10},
		Token{kind = .Comment_End, start = 11, end = 13},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_comment_3 :: proc(t: ^testing.T) {
	source := "<!-- \ncomment\n -->"
	want := []Token {
		Token{kind = .Comment_Start, start = 0, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 14},
		Token{kind = .Comment_End, start = 15, end = 17},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_doctype :: proc(t: ^testing.T) {
	source := "<!DOCTYPE html>"
	want := []Token{Token{kind = .Doctype, start = 0, end = 14}}
	check_tokens(t, source, want)
}

@(test)
test_lex_exotic_doctype :: proc(t: ^testing.T) {
	source := "<!DOCTYPE foobar>"
	want := []Token{Token{kind = .Doctype, start = 0, end = 16}}
	check_tokens(t, source, want)
}

@(test)
test_lex_self_closing_tag :: proc(t: ^testing.T) {
	source := `<tag />`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 4},
		Token{kind = .Self_Closing_Tag_End, start = 5, end = 6},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_self_closing_tag_2 :: proc(t: ^testing.T) {
	source := `<tag/>`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Self_Closing_Tag_End, start = 4, end = 5},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_open_tag :: proc(t: ^testing.T) {
	source := "<tag>"
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Tag_End, start = 4, end = 4},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_numeric_tag_name :: proc(t: ^testing.T) {
	source := "<h1>x</h1>"
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 2},
		Token{kind = .Tag_End, start = 3, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 4},
		Token{kind = .Close_Tag_Start, start = 7, end = 8},
		Token{kind = .Tag_End, start = 9, end = 9},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_close_tag :: proc(t: ^testing.T) {
	source := "</tag>"
	want := []Token {
		Token{kind = .Close_Tag_Start, start = 2, end = 4},
		Token{kind = .Tag_End, start = 5, end = 5},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_tag_pair :: proc(t: ^testing.T) {
	source := "<tag></tag>"
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Tag_End, start = 4, end = 4},
		Token{kind = .Close_Tag_Start, start = 7, end = 9},
		Token{kind = .Tag_End, start = 10, end = 10},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_tag_pair_with_comment :: proc(t: ^testing.T) {
	source := "<tag><!--comment--></tag>"
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Tag_End, start = 4, end = 4},
		Token{kind = .Comment_Start, start = 5, end = 8},
		Token{kind = .Raw_Text, start = 9, end = 15},
		Token{kind = .Comment_End, start = 16, end = 18},
		Token{kind = .Close_Tag_Start, start = 21, end = 23},
		Token{kind = .Tag_End, start = 24, end = 24},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_open_tag_value_attribute :: proc(t: ^testing.T) {
	source := `<tag class=".style">`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 9},
		Token{kind = .Assign, start = 10, end = 10},
		Token{kind = .Double_Quote_String_Literal, start = 11, end = 18},
		Token{kind = .Tag_End, start = 19, end = 19},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_open_tag_naked_attribute :: proc(t: ^testing.T) {
	source := `<tag class=".style" foobar>`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Raw_Text, start = 4, end = 9},
		Token{kind = .Assign, start = 10, end = 10},
		Token{kind = .Double_Quote_String_Literal, start = 11, end = 18},
		Token{kind = .Raw_Text, start = 19, end = 25},
		Token{kind = .Tag_End, start = 26, end = 26},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_nested_tags :: proc(t: ^testing.T) {
	source := `<tag><ul><li>one</li><li>two</li></ul></tag>`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Tag_End, start = 4, end = 4},
		Token{kind = .Open_Tag_Start, start = 6, end = 7},
		Token{kind = .Tag_End, start = 8, end = 8},
		Token{kind = .Open_Tag_Start, start = 10, end = 11},
		Token{kind = .Tag_End, start = 12, end = 12},
		Token{kind = .Raw_Text, start = 13, end = 15},
		Token{kind = .Close_Tag_Start, start = 18, end = 19},
		Token{kind = .Tag_End, start = 20, end = 20},
		Token{kind = .Open_Tag_Start, start = 22, end = 23},
		Token{kind = .Tag_End, start = 24, end = 24},
		Token{kind = .Raw_Text, start = 25, end = 27},
		Token{kind = .Close_Tag_Start, start = 30, end = 31},
		Token{kind = .Tag_End, start = 32, end = 32},
		Token{kind = .Close_Tag_Start, start = 35, end = 36},
		Token{kind = .Tag_End, start = 37, end = 37},
		Token{kind = .Close_Tag_Start, start = 40, end = 42},
		Token{kind = .Tag_End, start = 43, end = 43},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_raw_text_less_than :: proc(t: ^testing.T) {
	source := `<tag> 1 < 2 </tag>`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Tag_End, start = 4, end = 4},
		Token{kind = .Raw_Text, start = 5, end = 11},
		Token{kind = .Close_Tag_Start, start = 14, end = 16},
		Token{kind = .Tag_End, start = 17, end = 17},
	}
	check_tokens(t, source, want)
}

@(test)
test_lex_invalid_tag :: proc(t: ^testing.T) {
	source := `<tag> one <two three </tag>`
	want := []Token {
		Token{kind = .Open_Tag_Start, start = 1, end = 3},
		Token{kind = .Tag_End, start = 4, end = 4},
		Token{kind = .Raw_Text, start = 5, end = 9},
		Token{kind = .Open_Tag_Start, start = 11, end = 13},
		Token{kind = .Raw_Text, start = 14, end = 20},
		Token{kind = .Close_Tag_Start, start = 23, end = 25},
		Token{kind = .Tag_End, start = 26, end = 26},
	}
	check_tokens(t, source, want)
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

			name := strconv.write_int(buf[:], i64(time.time_to_unix(time.now())), 10)

			if err := os.make_directory("fuzzdata"); err != nil && err != .Exist {
				log.errorf("preparing fuzzdata directory: %w", err)
			}

			file_path, _ := filepath.join([]string{"fuzzdata", name})

			if err := os.write_entire_file_from_string(file_path, target^); err != nil {
				log.errorf("writing to fuzz corpus file: %v", err)
			}

		}, &target)

	log.info("fuzzing ...")

	// Run the known failed fuzz corpus.
	if FUZZ_RUN_FAILED {
		dir, err := os.open("fuzzdata")
		if err != nil {
			log.errorf("opening fuzzdata directory: %v", err)
		}

		defer os.close(dir)

		entries, entries_err := os.read_directory(dir, -1, context.allocator)
		if entries_err != nil {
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
			if input_err != nil {
				log.errorf("reading fuzzdata entry: %v", err)
				continue
			}

			l: Lexer
			l.source = string(input)

			log.debugf("%q", l.source)
			print_tokens(&l)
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
			_, ok := next(&l)
			if !ok {
				break
			}
		}
	}
}

print_tokens :: proc(l: ^Lexer) {
	for token in next(l) {
		context.allocator = context.temp_allocator
		defer free_all()
		if token.start == token.end {
			log.debug(token)
			log.debugf("\t: %q \t(%v)", rune(l.source[token.start]), token)
			log.debugf("\t: %v", l.source)
			log.debugf("\t: %v^", strings.repeat(" ", int(token.start)))
		} else {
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

	for _ in 0 ..< length {
		strings.write_byte(&b, char_set[rand.int_max(len(char_set))])
	}

	return b
}
