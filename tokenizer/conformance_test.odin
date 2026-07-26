package tokenizer

import "core:log"
import "core:os"
import "core:sort"
import "core:strings"
import "core:testing"

// Conformance harness for the vendored html5lib tokenizer test corpus.
//
// The corpus lives in tokenizer/html5lib-tests/tokenizer/*.test. Each file
// is a sequence of cases delimited by `#data` sections:
//
//   #data
//   <input HTML, possibly multi-line>
//   #errors
//   <expected parse errors (ignored)>
//   #output
//   ["StartTag", "div", {}, false]
//   ["Character", "x"]
//   ["EOF"]
//   #initialState      (optional)
//   RCDATA
//
// This harness parses those files, runs the tokenizer over each input,
// serializes the actual token stream via token_to_string (shared with the
// curated unit tests), and diffs it against the expected #output lines.
//
// The whole runner is gated behind `#config(CONFORMANCE, false)` so it is
// off by default (the tokenizer is not yet spec-complete). Enable with:
//
//   odin test ./tokenizer -define:CONFORMANCE=true

CONFORMANCE_ENABLED :: #config(CONFORMANCE, false)

// Case is a single parsed html5lib tokenizer test case.
Case :: struct {
	input:         string,         // #data body (lines joined with \n)
	expected:      [dynamic]string, // #output token lines
	initial_state: State,           // from #initialState (default Data)
}

// ---------------------------------------------------------------------------
// .test file parser
// ---------------------------------------------------------------------------

// parse_conformance_file reads an html5lib .test file and returns its cases.
// Returned strings are owned (cloned), so the result outlives the file
// buffer. Returns ok=false if the file could not be read.
parse_conformance_file :: proc(path: string) -> (cases: [dynamic]Case, ok: bool) {
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		return {}, false
	}
	defer delete(data)
	content := string(data)

	lines := strings.split(content, "\n")
	defer delete(lines)

	i := 0
	for i < len(lines) {
		if lines[i] != "#data" {
			i += 1
			continue
		}

		// Begin a new case. The #data body is every line up to the next
		// "#" directive, joined with "\n" (no trailing newline).
		i += 1
		cur: Case
		cur.initial_state = .Data

		data_lines: [dynamic]string
		for i < len(lines) && !strings.has_prefix(lines[i], "#") {
			append(&data_lines, lines[i])
			i += 1
		}
		cur.input = strings.join(data_lines[:], "\n")
		delete(data_lines)

		// Consume the remaining sections of this case. Each is introduced
		// by a "#" directive; "#data" begins the next case, so stop there.
		for i < len(lines) && strings.has_prefix(lines[i], "#") && lines[i] != "#data" {
			directive := lines[i]
			i += 1
			switch directive {
			case "#errors":
				// Expected parse errors are ignored for now.
				for i < len(lines) && !strings.has_prefix(lines[i], "#") {
					i += 1
				}
			case "#output":
				for i < len(lines) && !strings.has_prefix(lines[i], "#") {
					if lines[i] != "" {
						append(&cur.expected, strings.clone(lines[i]))
					}
					i += 1
				}
			case "#initialState":
				if i < len(lines) && !strings.has_prefix(lines[i], "#") {
					cur.initial_state = parse_initial_state(lines[i])
					i += 1
				}
			case:
				// Unknown directive (#newlines, #lastStartTag, ...): skip
				// its body until the next directive.
				for i < len(lines) && !strings.has_prefix(lines[i], "#") {
					i += 1
				}
			}
		}

		append(&cases, cur)
	}

	return cases, true
}

// parse_initial_state maps an html5lib #initialState name to a tokenizer
// State. Unknown names default to Data.
@(private = "file")
parse_initial_state :: proc(name: string) -> State {
	s := strings.trim_space(name)
	switch s {
	case "Data":          return .Data
	case "RCDATA":        return .RCDATA
	case "RAWTEXT":       return .Raw_Text
	case "Script_Data":   return .Script_Data
	case "PLAINTEXT":     return .PLAINTEXT
	case "CDATA_Section": return .CDATA_Section
	}
	return .Data
}

// delete_cases frees a [dynamic]Case and its owned strings.
@(private = "file")
delete_cases :: proc(cases: ^[dynamic]Case) {
	for i in 0..<len(cases^) {
		c := &cases^[i]
		delete(c.input)
		for s in c.expected {
			delete(s)
		}
		delete(c.expected)
	}
	delete(cases^)
}

// ---------------------------------------------------------------------------
// Case runner
// ---------------------------------------------------------------------------

// run_case runs the tokenizer over case.input and diffs the serialized
// output against case.expected, logging any mismatch.
@(private = "file")
run_case :: proc(t: ^testing.T, path: string, idx: int, c: Case, loc := #caller_location) {
	tok: Tokenizer
	tok.source = c.input
	tok.state = c.initial_state

	got: [dynamic]string
	defer {
		for s in got {
			delete(s)
		}
		delete(got)
	}

	for {
		token, ok := next(&tok)
		if !ok do break
		append(&got, token_to_string(token))
		token_delete(&token)
	}
	tokenizer_delete(&tok)

	matched := true
	if len(got) != len(c.expected) {
		log.errorf(
			"%s case %d: token count: got %d, want %d",
			path, idx, len(got), len(c.expected),
			location = loc,
		)
		matched = false
	}

	n := min(len(got), len(c.expected))
	for i in 0..<n {
		if got[i] != c.expected[i] {
			log.errorf(
				"%s case %d token %d:\n  got:  %s\n  want: %s",
				path, idx, i, got[i], c.expected[i],
				location = loc,
			)
			matched = false
		}
	}

	if !matched {
		log.errorf("%s case %d input: %q", path, idx, c.input, location = loc)
		testing.expect(t, false, "conformance case mismatch", loc = loc)
	}
}

// ---------------------------------------------------------------------------
// Test runner
// ---------------------------------------------------------------------------

// conformance_dir returns the path to the vendored tokenizer test corpus,
// trying a few candidate locations (the test runner's CWD may be the repo
// root or the package directory). Returns "" if none exists.
@(private = "file")
conformance_dir :: proc() -> string {
	candidates := [2]string{
		"tokenizer/html5lib-tests/tokenizer",
		"html5lib-tests/tokenizer",
	}
	for candidate in candidates {
		if os.is_dir(candidate) {
			return candidate
		}
	}
	return ""
}

@(test)
@(disabled = !CONFORMANCE_ENABLED)
test_conformance :: proc(t: ^testing.T) {
	if !CONFORMANCE_ENABLED do return

	dir_path := conformance_dir()
	if dir_path == "" {
		log.errorf("conformance corpus directory not found")
		testing.expectf(t, false, "conformance corpus directory not found")
		return
	}

	dir, err := os.open(dir_path)
	if err != nil {
		log.errorf("opening conformance directory %q: %v", dir_path, err)
		testing.expectf(t, false, "conformance directory open failed")
		return
	}
	defer os.close(dir)

	entries, derr := os.read_directory(dir, -1, context.allocator)
	if derr != nil {
		log.errorf("reading conformance directory %q: %v", dir_path, derr)
		testing.expectf(t, false, "conformance directory read failed")
		return
	}
	defer os.file_info_slice_delete(entries, context.allocator)

	paths: [dynamic]string
	defer delete(paths)
	for entry in entries {
		if strings.has_suffix(entry.name, ".test") {
			append(&paths, entry.fullpath)
		}
	}
	sort.quick_sort(paths[:])

	file_count := 0
	case_count := 0
	for path in paths {
		cases, ok := parse_conformance_file(path)
		if !ok {
			log.errorf("failed to parse conformance file: %s", path)
			testing.expect(t, false, "conformance file parse failure")
			continue
		}

		file_count += 1
		for i in 0..<len(cases) {
			run_case(t, path, i, cases[i])
			case_count += 1
		}

		delete_cases(&cases)
	}

	log.infof("conformance: ran %d cases across %d files", case_count, file_count)
}
