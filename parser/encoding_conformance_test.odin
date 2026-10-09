package parser

import "../conformance"
import "core:log"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"

// encoding_conformance_test.odin — html5lib encoding-sniffing conformance
// harness (spec 13.2.3.2).
//
// Loads the vendored .dat files from html5lib-tests/encoding/. Each case is
// a `#data` byte stream and a `#encoding` label naming the encoding the
// sniffing algorithm must return with no out-of-band information and a
// windows-1252 default, i.e. what the prescan finds. The expected label is
// resolved through get_encoding so that spelling differences ("Windows-1252"
// vs "windows-1252") do not matter; the comparison is on the Encoding.
//
// Like the other harnesses this only measures: it writes a per-case report
// (when ENCODING_REPORT_PATH is set) that scripts/conformance_check.py
// diffs against tests/conformance/expectations/encoding.json.
//
//   odin test ./parser -define:CONFORMANCE=true -define:ENCODING_REPORT_PATH=/tmp/enc.json

ENCODING_REPORT_PATH :: #config(ENCODING_REPORT_PATH, "")

Encoding_Case :: struct {
	input:    string, // raw bytes of the #data section, lines joined with \n
	expected: string, // the #encoding label
}

// parse_encoding_cases splits a .dat file into cases. The format is
// `#data`, the byte stream, `#encoding`, one label line, blank line.
parse_encoding_cases :: proc(path: string) -> []Encoding_Case {
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil do return nil
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)

	cases: [dynamic]Encoding_Case
	i := 0
	for i < len(lines) {
		if lines[i] != "#data" {
			i += 1
			continue
		}
		i += 1
		body: [dynamic]string
		defer delete(body)
		for i < len(lines) && lines[i] != "#encoding" {
			append(&body, lines[i])
			i += 1
		}
		if i >= len(lines) {
			break
		}
		i += 1
		if i >= len(lines) {
			break
		}
		expected := strings.trim_space(lines[i])
		i += 1
		append(&cases, Encoding_Case{input = strings.join(body[:], "\n"), expected = strings.clone(expected)})
	}
	return cases[:]
}

@(test)
@(disabled = !CONFORMANCE_ENABLED)
test_encoding_conformance :: proc(t: ^testing.T) {
	if !CONFORMANCE_ENABLED do return
	candidates := [2]string{"parser/html5lib-tests/encoding", "html5lib-tests/encoding"}
	dir_path := ""
	for candidate in candidates {
		if os.is_dir(candidate) {
			dir_path = candidate
			break
		}
	}
	if dir_path == "" {
		testing.expectf(t, false, "encoding corpus directory not found")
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
		if strings.has_suffix(entry.name, ".dat") {
			append(&names, entry.name)
		}
	}
	slice.sort(names[:])

	report := conformance.Report{suite = "encoding", corpus_dir = dir_path}
	defer conformance.report_delete(&report)

	total, failed := 0, 0
	for name in names {
		full, _ := filepath.join([]string{dir_path, name})
		defer delete(full)
		cases := parse_encoding_cases(full)
		defer {
			for c in cases {
				delete(c.input)
				delete(c.expected)
			}
			delete(cases)
		}
		for c, i in cases {
			digest := conformance.case_digest(c.input, c.expected)
			defer delete(digest)
			total += 1
			want, want_ok := get_encoding(c.expected)
			got, _ := sniff_encoding(transmute([]byte)c.input, Sniff_Options{})
			if want_ok && got == want {
				conformance.report_add(&report, name, digest, "pass")
			} else {
				failed += 1
				conformance.report_add(&report, name, digest, "fail")
				if failed <= 10 {
					log.warnf("encoding: %s case %d: want %s, got %s", name, i, c.expected, encoding_name(got))
				}
			}
		}
	}
	if total > 0 {
		log.infof("encoding: %s: %d/%d passed (%.1f%%)", dir_path, total - failed, total, f64(total - failed) / f64(total) * 100)
	}
	if ENCODING_REPORT_PATH != "" {
		ok := conformance.report_write(&report, ENCODING_REPORT_PATH)
		testing.expectf(t, ok, "writing encoding report to %s", ENCODING_REPORT_PATH)
	}
}
