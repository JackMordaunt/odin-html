package tokenizer

import "../conformance"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:sort"
import "core:strings"
import "core:testing"

// errors_conformance_test.odin — html5lib tokenizer parse-error harness
// (spec 13.2.2).
//
// The flat .test files the token harness reads do not carry the upstream
// `errors` arrays, so this harness reads the vendored upstream JSON in
// tokenizer/html5lib-tests/json/ directly. For every case and every initial
// state it runs the tokenizer with error recording on and compares the
// (code, line, col) list, in order, with the expected one. Cases without an
// `errors` key expect no errors and are checked for that.
//
// Suite "tokenizer-errors"; report written when TOKENIZER_ERRORS_REPORT_PATH
// is set. Measures only; scripts/conformance_check.py is the gate.

TOKENIZER_ERRORS_REPORT_PATH :: #config(TOKENIZER_ERRORS_REPORT_PATH, "")

@(private = "file")
Expected_Error :: struct {
	code: string,
	line: int,
	col:  int,
}

// unescape_double resolves the literal \uHHHH sequences of a doubleEscaped
// case (they survive JSON decoding as six characters each).
@(private = "file")
unescape_double :: proc(s: string) -> string {
	if !strings.contains(s, "\\u") {
		return strings.clone(s)
	}
	b: strings.Builder
	i := 0
	for i < len(s) {
		if i + 6 <= len(s) && s[i] == '\\' && s[i + 1] == 'u' {
			v: rune
			ok := true
			for k in 2 ..< 6 {
				c := s[i + k]
				switch {
				case '0' <= c && c <= '9':
					v = v * 16 + rune(c - '0')
				case 'a' <= c && c <= 'f':
					v = v * 16 + rune(c - 'a' + 10)
				case 'A' <= c && c <= 'F':
					v = v * 16 + rune(c - 'A' + 10)
				case:
					ok = false
				}
			}
			if ok {
				// Surrogate pairs in doubleEscaped input encode a supplementary
				// character; lone surrogates cannot be represented in UTF-8 and
				// are written as U+FFFD, which is also what a decoder would do.
				if v >= 0xD800 && v <= 0xDBFF && i + 12 <= len(s) && s[i + 6] == '\\' && s[i + 7] == 'u' {
					lo: rune
					for k in 8 ..< 12 {
						c := s[i + k]
						switch {
						case '0' <= c && c <= '9':
							lo = lo * 16 + rune(c - '0')
						case 'a' <= c && c <= 'f':
							lo = lo * 16 + rune(c - 'a' + 10)
						case 'A' <= c && c <= 'F':
							lo = lo * 16 + rune(c - 'A' + 10)
						}
					}
					if lo >= 0xDC00 && lo <= 0xDFFF {
						strings.write_rune(&b, 0x10000 + ((v - 0xD800) << 10) + (lo - 0xDC00))
						i += 12
						continue
					}
				}
				if v >= 0xD800 && v <= 0xDFFF {
					v = 0xFFFD
				}
				strings.write_rune(&b, v)
				i += 6
				continue
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}

@(private = "file")
state_from_name :: proc(name: string) -> State {
	switch name {
	case "RCDATA state":
		return .RCDATA
	case "RAWTEXT state":
		return .Raw_Text
	case "Script data state":
		return .Script_Data
	case "PLAINTEXT state":
		return .PLAINTEXT
	case "CDATA section state":
		return .CDATA_Section
	}
	return .Data
}

// run_errors_case tokenizes the input and returns the errors as
// "code line:col" lines, newline-joined.
@(private = "file")
run_errors_case :: proc(input: string, state: State, last_start_tag: string, coerce: bool) -> string {
	tok: Tokenizer
	tok.source = input
	tok.state = state
	tok.record_errors = true
	tok.coerce_to_xml = coerce
	append(&tok.last_start_tag, last_start_tag)
	for {
		_, ok := next(&tok)
		if !ok do break
	}
	errs := all_errors(&tok)
	defer delete(errs)
	tokenizer_delete(&tok)
	b: strings.Builder
	names := ERROR_NAMES
	for e, i in errs {
		line, col := error_line_col(input, e.offset)
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%s %d:%d", names[e.code], line, col)
	}
	return strings.to_string(b)
}

@(private = "file")
expected_to_string :: proc(errs: []Expected_Error) -> string {
	b: strings.Builder
	for e, i in errs {
		if i > 0 do strings.write_byte(&b, '\n')
		fmt.sbprintf(&b, "%s %d:%d", e.code, e.line, e.col)
	}
	return strings.to_string(b)
}

@(test)
@(disabled = !CONFORMANCE_ENABLED)
test_errors_conformance :: proc(t: ^testing.T) {
	if !CONFORMANCE_ENABLED do return
	candidates := [2]string{"tokenizer/html5lib-tests/json", "html5lib-tests/json"}
	dir_path := ""
	for c in candidates {
		if os.is_dir(c) {
			dir_path = c
			break
		}
	}
	if dir_path == "" {
		testing.expectf(t, false, "tokenizer JSON corpus directory not found")
		return
	}
	dir, err := os.open(dir_path)
	if err != nil {
		testing.expectf(t, false, "cannot open %s: %v", dir_path, err)
		return
	}
	defer os.close(dir)
	entries, _ := os.read_directory(dir, -1, context.allocator)
	defer os.file_info_slice_delete(entries, context.allocator)
	names: [dynamic]string
	defer delete(names)
	for entry in entries {
		if strings.has_suffix(entry.name, ".test") {
			append(&names, entry.name)
		}
	}
	sort.quick_sort(names[:])

	report := conformance.Report{suite = "tokenizer-errors", corpus_dir = dir_path}
	defer conformance.report_delete(&report)
	total, failed := 0, 0
	log_limit := LOG_LIMIT

	for name in names {
		path, _ := filepath.join([]string{dir_path, name})
		defer delete(path)
		data, rerr := os.read_entire_file_from_path(path, context.allocator)
		if rerr != nil {
			testing.expectf(t, false, "cannot read %s", path)
			continue
		}
		defer delete(data)
		root, perr := json.parse(data)
		if perr != nil {
			testing.expectf(t, false, "cannot parse %s: %v", path, perr)
			continue
		}
		defer json.destroy_value(root)
		obj := root.(json.Object)
		tests_val, has_tests := obj["tests"]
		coerce := false
		if !has_tests {
			tests_val, has_tests = obj["xmlViolationTests"]
			coerce = true
		}
		if !has_tests do continue
		for case_val in tests_val.(json.Array) {
			c := case_val.(json.Object)
			double := false
			if d, ok := c["doubleEscaped"]; ok {
				double = d.(json.Boolean)
			}
			raw_input := c["input"].(json.String)
			input := double ? unescape_double(raw_input) : strings.clone(raw_input)
			defer delete(input)
			last_start_tag := ""
			if l, ok := c["lastStartTag"]; ok {
				last_start_tag = l.(json.String)
			}
			expected: [dynamic]Expected_Error
			defer delete(expected)
			if errs, ok := c["errors"]; ok {
				for e in errs.(json.Array) {
					eo := e.(json.Object)
					append(
						&expected,
						Expected_Error {
							code = eo["code"].(json.String),
							line = int(eo["line"].(json.Float)),
							col = int(eo["col"].(json.Float)),
						},
					)
				}
			}
			want := expected_to_string(expected[:])
			defer delete(want)
			states: [dynamic]string
			defer delete(states)
			if s, ok := c["initialStates"]; ok {
				for st in s.(json.Array) {
					append(&states, st.(json.String))
				}
			} else {
				append(&states, "Data state")
			}
			for state_name in states {
				digest := conformance.case_digest(input, want, state_name, last_start_tag)
				defer delete(digest)
				total += 1
				got := run_errors_case(input, state_from_name(state_name), last_start_tag, coerce)
				defer delete(got)
				if got == want {
					conformance.report_add(&report, name, digest, "pass")
				} else {
					failed += 1
					conformance.report_add(&report, name, digest, "fail")
					if log_limit > 0 {
						log_limit -= 1
						log.warnf("errors: %s %q [%s]:\n  got:  %s\n  want: %s", name, input, state_name, got, want)
					}
				}
			}
		}
	}
	if total > 0 {
		log.infof("tokenizer-errors: %d/%d passed (%.1f%%)", total - failed, total, f64(total - failed) / f64(total) * 100)
	}
	if TOKENIZER_ERRORS_REPORT_PATH != "" {
		ok := conformance.report_write(&report, TOKENIZER_ERRORS_REPORT_PATH)
		testing.expectf(t, ok, "writing report to %s", TOKENIZER_ERRORS_REPORT_PATH)
	}
}
