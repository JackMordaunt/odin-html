package parser

import "../conformance"
import "../tokenizer"
import "core:fmt"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"

// conformance_test.odin — html5lib tree-construction conformance harness.
//
// Loads the vendored .dat files from html5lib-tests/tree-construction/,
// parses each #data section with `parse`, serializes the result with
// `serialize_tree`, and compares against the #document section.
//
// #document-fragment cases run through the fragment parsing algorithm with
// the named context element; #script-on/#script-off set the scripting flag.
// #new-errors sections are ignored (treated the same as #errors).
//
// Rather than failing the suite on the first mismatch, the runner records a
// per-case result for every case in the corpus and (when REPORT_PATH is set)
// writes them to a JSON report. Pass/fail policy lives outside this harness:
// scripts/conformance_check.py diffs the report against the checked-in
// expectations and is the thing that fails a build. This file only measures.
//
// Gated behind the CONFORMANCE config flag (off by default; the parser is
// not yet spec-compliant). Enable with:
//
//   odin test ./parser -define:CONFORMANCE=true
//   odin test ./parser -define:CONFORMANCE=true -define:REPORT_PATH=/tmp/tc.json

CONFORMANCE_ENABLED :: #config(CONFORMANCE, false)

// REPORT_PATH, when non-empty, is where the per-case JSON report is written.
REPORT_PATH :: #config(REPORT_PATH, "")

Case :: struct {
	input:        string,
	expected:     string, // serialized tree, newline-joined
	fragment:     string, // #document-fragment context element name; "" for a document
	fragment_ns:  Namespace, // from a "svg " / "math " prefix on the context line
	scripting:    bool, // #script-on
	// #new-errors: the spec-coded parse errors, one "(line:col) code" per
	// line, newline-joined; has_new_errors marks a case that carries the
	// section (possibly empty), which is the population of the
	// tree-construction-errors suite.
	new_errors:     string,
	has_new_errors: bool,
}

// TREE_ERRORS_REPORT_PATH, when non-empty, is where the per-case report of
// the tree-construction-errors suite is written.
TREE_ERRORS_REPORT_PATH :: #config(TREE_ERRORS_REPORT_PATH, "")

// parse_cases reads a .dat/.test file and splits it into Case structs.
// Each case has a #data section and a #document section. Directive
// handling mirrors the html5lib tree-construction format:
//   - #data:        start of input
//   - #errors:      ignored (skip until next #)
//   - #new-errors:  ignored (skip until next #)
//   - #document:    expected serialized tree
//   - #document-fragment: the fragment context element ("svg desc", "td")
//   - #script-off / #script-on: the scripting flag
// The returned slice is owned by the caller (delete it when done).
parse_cases :: proc(path: string) -> []Case {
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil do return nil
	defer delete(data)
	source := string(data)

	cases: [dynamic]Case

	lines := strings.split(source, "\n")
	defer delete(lines)

	i := 0
	for i < len(lines) {
		if strings.has_prefix(lines[i], "#data") {
			i += 1
			input_lines: [dynamic]string
			defer delete(input_lines)
			for i < len(lines) && !strings.has_prefix(lines[i], "#") {
				append(&input_lines, lines[i])
				i += 1
			}
			// A single case may carry any of the following sections in any
			// order after #data; walk them until we've collected #document.
			cur := Case{}
			have_doc := false
			// Process directive sections until the next #data (which starts a
			// new case) or end of file.
			for i < len(lines) && strings.has_prefix(lines[i], "#") && lines[i] != "#data" {
				directive := lines[i]
				i += 1
				switch {
				case directive == "#errors":
					// Skip error lines until the next # directive.
					for i < len(lines) && !strings.has_prefix(lines[i], "#") {
						i += 1
					}
				case directive == "#new-errors":
					err_lines: [dynamic]string
					defer delete(err_lines)
					for i < len(lines) && !strings.has_prefix(lines[i], "#") {
						if lines[i] != "" {
							append(&err_lines, lines[i])
						}
						i += 1
					}
					cur.new_errors = strings.join(err_lines[:], "\n")
					cur.has_new_errors = true
				case directive == "#document-fragment":
					// The single context line names the element, optionally
					// prefixed by its namespace ("svg path", "math mi").
					if i < len(lines) && !strings.has_prefix(lines[i], "#") {
						ctx := strings.trim_space(lines[i])
						switch {
						case strings.has_prefix(ctx, "svg "):
							cur.fragment_ns = .SVG
							ctx = ctx[len("svg "):]
						case strings.has_prefix(ctx, "math "):
							cur.fragment_ns = .MathML
							ctx = ctx[len("math "):]
						}
						cur.fragment = strings.clone(ctx)
						i += 1
					}
				case directive == "#script-off":
					cur.scripting = false
				case directive == "#script-on":
					cur.scripting = true
				case directive == "#document":
					doc_lines: [dynamic]string
					defer delete(doc_lines)
					for i < len(lines) && !strings.has_prefix(lines[i], "#") {
						append(&doc_lines, lines[i])
						i += 1
					}
					// Cases are separated by one blank line; a file may end with
					// more. Neither is part of the tree, so trailing empty lines
					// are dropped and the tree is compared without its final
					// newline.
					for len(doc_lines) > 0 && doc_lines[len(doc_lines) - 1] == "" {
						pop(&doc_lines)
					}
					cur.expected = strings.join(doc_lines[:], "\n")
					have_doc = true
				case:
					// Unknown directive: skip its body lines (if any).
					for i < len(lines) && !strings.has_prefix(lines[i], "#") {
						i += 1
					}
				}
			}
			if have_doc {
				cur.input = strings.join(input_lines[:], "\n")
				append(&cases, cur)
			} else {
				// No #document collected; free the owned strings if any.
				if cur.expected != "" do delete(cur.expected)
				if cur.fragment != "" do delete(cur.fragment)
				if cur.has_new_errors do delete(cur.new_errors)
			}
		} else {
			i += 1
		}
	}
	return cases[:]
}

@(test)
@(disabled = !CONFORMANCE_ENABLED)
test_conformance :: proc(t: ^testing.T) {
	if !CONFORMANCE_ENABLED do return
	// The test runner's CWD may be the repo root or the package directory;
	// try both candidate locations for the vendored corpus.
	candidates := [2]string {
		"parser/html5lib-tests/tree-construction",
		"html5lib-tests/tree-construction",
	}
	dir_path := ""
	for candidate in candidates {
		if os.is_dir(candidate) {
			dir_path = candidate
			break
		}
	}
	if dir_path == "" {
		testing.expectf(t, false, "conformance corpus directory not found")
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
		if strings.has_suffix(entry.name, ".dat") || strings.has_suffix(entry.name, ".test") {
			append(&names, entry.name)
		}
	}
	// Sort so the report is byte-identical across runs and filesystems.
	slice.sort(names[:])

	report := conformance.Report {
		suite      = "tree-construction",
		corpus_dir = dir_path,
	}
	defer conformance.report_delete(&report)
	errors_report := conformance.Report {
		suite      = "tree-construction-errors",
		corpus_dir = dir_path,
	}
	defer conformance.report_delete(&errors_report)
	errors_total, errors_failed := 0, 0

	total, failed := 0, 0

	for name in names {
		full, _ := filepath.join([]string{dir_path, name})
		defer delete(full)
		cases := parse_cases(full)
		defer {
			for c in cases {
				delete(c.input)
				delete(c.expected)
				if c.fragment != "" do delete(c.fragment)
				if c.has_new_errors do delete(c.new_errors)
			}
			delete(cases)
		}
		for c, i in cases {
			digest := conformance.case_digest(c.input, c.expected)
			defer delete(digest)
			total += 1
			doc := parse(
				c.input,
				context.allocator,
				Parse_Options {
					scripting = c.scripting,
					fragment_context = c.fragment,
					fragment_namespace = c.fragment_ns,
					record_errors = c.has_new_errors,
				},
			)
			if c.has_new_errors {
				errors_total += 1
				err_digest := conformance.case_digest(c.input, c.new_errors)
				defer delete(err_digest)
				got_errors := format_errors(c.input, doc.errors)
				defer delete(got_errors)
				if got_errors == c.new_errors {
					conformance.report_add(&errors_report, name, err_digest, "pass")
				} else {
					errors_failed += 1
					conformance.report_add(&errors_report, name, err_digest, "fail")
					if errors_failed <= 10 {
						log.warnf("tree errors: %s case %d %q:\n  got:  %s\n  want: %s", name, i, c.input, got_errors, c.new_errors)
					}
				}
			}
			got := serialize_tree(&doc, 0)
			if strings.trim_right(got, "\n") == c.expected {
				conformance.report_add(&report, name, digest, "pass")
			} else {
				failed += 1
				conformance.report_add(&report, name, digest, "fail")
				if failed <= 10 { // limit log spam
					log.warnf("conformance: %s case %d: mismatch", name, i)
				}
			}
			delete(got)
			document_delete(&doc)
		}
	}

	if total > 0 {
		log.infof(
			"conformance: %s: %d/%d passed (%.1f%%)",
			dir_path,
			total - failed,
			total,
			f64(total - failed) / f64(total) * 100,
		)
	} else {
		log.infof("conformance: %s: no cases ran", dir_path)
	}

	if errors_total > 0 {
		log.infof("tree-construction-errors: %d/%d passed (%.1f%%)", errors_total - errors_failed, errors_total, f64(errors_total - errors_failed) / f64(errors_total) * 100)
	}

	if REPORT_PATH != "" {
		ok := conformance.report_write(&report, REPORT_PATH)
		testing.expectf(t, ok, "writing conformance report to %s", REPORT_PATH)
	}
	if TREE_ERRORS_REPORT_PATH != "" {
		ok := conformance.report_write(&errors_report, TREE_ERRORS_REPORT_PATH)
		testing.expectf(t, ok, "writing errors report to %s", TREE_ERRORS_REPORT_PATH)
	}
}

// format_errors renders parse errors in the corpus's #new-errors form:
// "(line:col) code", or "(l1:c1-l2:c2) code" for an error that spans a tag,
// one per line.
format_errors :: proc(input: string, errors: []tokenizer.Parse_Error) -> string {
	b: strings.Builder
	names := tokenizer.ERROR_NAMES
	for e, i in errors {
		if i > 0 do strings.write_byte(&b, '\n')
		line, col := tokenizer.error_line_col(input, e.offset)
		if e.end > 0 {
			// The range's end is the position just after the tag's '>'.
			end_line, end_col := tokenizer.error_line_col(input, e.end)
			fmt.sbprintf(&b, "(%d:%d-%d:%d) %s", line, col, end_line, end_col, names[e.code])
		} else {
			fmt.sbprintf(&b, "(%d:%d) %s", line, col, names[e.code])
		}
	}
	return strings.to_string(b)
}
