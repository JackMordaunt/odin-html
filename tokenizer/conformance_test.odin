package tokenizer

import "../conformance"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:sort"
import "core:strings"
import "core:testing"

// Conformance harness for the vendored html5lib tokenizer test corpus.
//
// The corpus lives in tokenizer/html5lib-tests/tokenizer/*.test. Each file
// is a sequence of cases delimited by `#data` sections (converted from the
// upstream JSON format by scripts/convert_tok_tests.py):
//
//   #data
//   <input HTML, possibly multi-line>
//   #errors
//   <expected parse errors (ignored)>
//   #output
//   ["StartTag", "div", {}, false]
//   ["Character", "x"]
//   ["ParseError"]
//   ["EOF"]
//   #initialState      (optional; omitted for "Data state")
//   RCDATA state
//   #lastStartTag      (optional)
//   a
//
// This harness parses those files, runs the tokenizer over each input,
// serializes the actual token stream via token_to_string (shared with the
// curated unit tests), and diffs it against the expected #output lines.
// Bare ["ParseError"] entries in #output are filtered out before diffing
// (the tokenizer does not yet emit parse errors).
//
// A #lastStartTag directive names the start tag the case assumes was emitted
// before the input; it is loaded into Tokenizer.last_start_tag so the
// RCDATA/RAWTEXT end-tag states can recognise the "appropriate end tag".
//
// Rather than failing the suite on the first mismatch, the runner records a
// per-case result for the whole corpus and (when REPORT_PATH is set) writes a
// JSON report. Pass/fail policy lives in scripts/conformance_check.py, which
// diffs that report against the checked-in expectations.
//
// The whole runner is gated behind `#config(CONFORMANCE, false)` so it is
// off by default (the tokenizer is not yet spec-complete). Enable with:
//
//   odin test ./tokenizer -define:CONFORMANCE=true

CONFORMANCE_ENABLED :: #config(CONFORMANCE, false)

// REPORT_PATH, when non-empty, is where the per-case JSON report is written.
REPORT_PATH :: #config(REPORT_PATH, "")

// LOG_LIMIT caps the number of per-case mismatch log lines so a corpus with
// many failures does not flood the log. Raise it to see every mismatch.
LOG_LIMIT :: #config(CONFORMANCE_LOG_LIMIT, 10)

// Case is a single parsed html5lib tokenizer test case.
Case :: struct {
	input:          string,          // #data body (lines joined with \n)
	expected:       [dynamic]string, // #output token lines
	initial_state:  State,           // from #initialState (default Data)
	last_start_tag: string,          // from #lastStartTag ("" if not set)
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
			case "#lastStartTag":
				if i < len(lines) && !strings.has_prefix(lines[i], "#") {
					cur.last_start_tag = strings.clone(lines[i])
					i += 1
				}
			case:
				// Unknown directive: skip its body until the next directive.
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
// State. Accepts both the bare ("RCDATA") and "X state" ("RCDATA state")
// forms emitted by the conversion script. Unknown names default to Data.
@(private = "file")
parse_initial_state :: proc(name: string) -> State {
	s := strings.trim_space(name)
	switch s {
	case "Data", "Data state":
		return .Data
	case "RCDATA", "RCDATA state":
		return .RCDATA
	case "RAWTEXT", "RAWTEXT state":
		return .Raw_Text
	case "Script_Data", "Script data state":
		return .Script_Data
	case "PLAINTEXT", "PLAINTEXT state":
		return .PLAINTEXT
	case "CDATA_Section", "CDATA section state":
		return .CDATA_Section
	}
	return .Data
}

// delete_cases frees a [dynamic]Case and its owned strings.
@(private = "file")
delete_cases :: proc(cases: ^[dynamic]Case) {
	for i in 0..<len(cases^) {
		c := &cases^[i]
		delete(c.input)
		if c.last_start_tag != "" {
			delete(c.last_start_tag)
		}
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
// output against case.expected (with ["ParseError"] entries filtered out),
// returning true on a match. Mismatches are logged (rate-limited by the
// caller via `log_limit`).
@(private = "file")
run_case :: proc(
	path: string,
	idx: int,
	c: Case,
	log_limit: ^int,
	loc := #caller_location,
) -> bool {
	tok: Tokenizer
	tok.source = c.input
	tok.state = c.initial_state
	// #lastStartTag names the start tag the case assumes was emitted before
	// the input (spec 13.2.5 "appropriate end tag token").
	append(&tok.last_start_tag, c.last_start_tag)
	// Upstream marks xmlViolation.test's cases with the "xmlViolationTests"
	// key: they expect the spec 13.2.9 infoset coercion. The flat .test format
	// does not carry the key, so the file name stands in for it.
	tok.coerce_to_xml = strings.has_suffix(path, "xmlViolation.test")

	got: [dynamic]string
	defer {
		for s in got {
			delete(s)
		}
		delete(got)
	}

	// html5lib coalesces adjacent character tokens in the expected output;
	// the tokenizer may split a run wherever the spec emits characters one
	// at a time, so runs are joined here before comparison. Token text
	// borrows tokenizer buffers, so it is copied as it arrives.
	run: strings.Builder
	defer strings.builder_destroy(&run)
	flush_run := proc(run: ^strings.Builder, got: ^[dynamic]string) {
		if strings.builder_len(run^) == 0 do return
		append(got, token_to_string(Token{kind = .Character, text = strings.to_string(run^)}))
		strings.builder_reset(run)
	}
	for {
		token, ok := next(&tok)
		if !ok do break
		if token.kind == .Character {
			strings.write_string(&run, token.text)
			continue
		}
		flush_run(&run, &got)
		append(&got, token_to_string(token))
	}
	flush_run(&run, &got)
	tokenizer_delete(&tok)

	// Filter ["ParseError"] entries out of the expected output: the
	// tokenizer does not emit parse errors, so they are not comparable.
	filtered_expected: [dynamic]string
	defer delete(filtered_expected)
	for s in c.expected {
		if s != `["ParseError"]` {
			append(&filtered_expected, s)
		}
	}

	matched := true
	if len(got) != len(filtered_expected) {
		if log_limit^ > 0 {
			log_limit^ -= 1
			log.warnf(
				"%s case %d: token count: got %d, want %d",
				path, idx, len(got), len(filtered_expected),
				location = loc,
			)
		}
		matched = false
	}

	n := min(len(got), len(filtered_expected))
	for i in 0..<n {
		if got[i] != filtered_expected[i] {
			if log_limit^ > 0 {
				log_limit^ -= 1
				log.warnf(
					"%s case %d token %d:\n  got:  %s\n  want: %s",
					path, idx, i, got[i], filtered_expected[i],
					location = loc,
				)
			}
			matched = false
		}
	}

	if !matched && log_limit^ > 0 {
		log_limit^ -= 1
		log.warnf("%s case %d input: %q", path, idx, c.input, location = loc)
	}

	return matched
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

	names: [dynamic]string
	defer delete(names)
	for entry in entries {
		if strings.has_suffix(entry.name, ".test") {
			append(&names, entry.name)
		}
	}
	// Sort so the report is byte-identical across runs and filesystems.
	sort.quick_sort(names[:])

	report := conformance.Report {
		suite      = "tokenizer",
		corpus_dir = dir_path,
	}
	defer conformance.report_delete(&report)

	file_count := 0
	total := 0
	failed := 0
	log_limit := LOG_LIMIT

	for name in names {
		path, _ := filepath.join([]string{dir_path, name})
		defer delete(path)
		cases, ok := parse_conformance_file(path)
		if !ok {
			log.errorf("failed to parse conformance file: %s", path)
			testing.expect(t, false, "conformance file parse failure")
			continue
		}
		defer delete_cases(&cases)

		file_count += 1
		for i in 0 ..< len(cases) {
			c := cases[i]
			expected_joined := strings.join(c.expected[:], "\n")
			defer delete(expected_joined)
			state_name := fmt.aprintf("%v", c.initial_state)
			defer delete(state_name)
			digest := conformance.case_digest(
				c.input,
				expected_joined,
				state_name,
				c.last_start_tag,
			)
			defer delete(digest)

			total += 1
			if run_case(path, i, c, &log_limit) {
				conformance.report_add(&report, name, digest, "pass")
			} else {
				failed += 1
				conformance.report_add(&report, name, digest, "fail")
			}
		}
	}

	if total > 0 {
		log.infof(
			"conformance: %s: %d/%d passed (%.1f%%) across %d files",
			dir_path,
			total - failed,
			total,
			f64(total - failed) / f64(total) * 100,
			file_count,
		)
	} else {
		log.infof(
			"conformance: %s: no cases ran across %d files",
			dir_path,
			file_count,
		)
	}

	if REPORT_PATH != "" {
		ok := conformance.report_write(&report, REPORT_PATH)
		testing.expectf(t, ok, "writing conformance report to %s", REPORT_PATH)
	}
}
