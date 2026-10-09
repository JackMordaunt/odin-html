package conformance

/*
	Conformance report emission.

	Both conformance harnesses (tree-construction here, tokenizer in the
	tokenizer package) write a machine-readable report keyed by case
	*content*, not by position in the file. The gate
	(scripts/conformance_check.py) compares that report against the checked-in
	expectations, so a corpus case that is edited, reordered, or deleted shows
	up as a changed / missing key rather than silently shifting a pass count.

	This package is test infrastructure: the conformance harnesses in the
	parser and tokenizer packages import it. Nothing in the shipped library
	depends on it.

	Report shape:

		{
		  "suite": "tree-construction",
		  "corpus_dir": "parser/html5lib-tests/tree-construction",
		  "cases": {
		    "tests1.dat#3f9a1c22d0e5b7aa": {"status": "pass",         "group": "train"},
		    "tests1.dat#a71c0399be14d2f0": {"status": "fail",         "group": "holdout"},
		    "template.dat#0d3e1f55c0a19b77": {"status": "skip:fragment", "group": "train"}
		  }
		}

	The report is written only when REPORT_PATH is set, so the ordinary test
	run is unchanged:

		odin test ./parser -define:CONFORMANCE=true -define:REPORT_PATH=/tmp/tc.json
*/

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"

// case_digest returns a stable 16-hex-digit content digest for a conformance
// case. Every input that defines the case must be folded in: two cases that
// differ only in expected output must not collide, and a case must keep its
// digest when other cases around it change.
case_digest :: proc(parts: ..string) -> string {
	b: strings.Builder
	defer strings.builder_destroy(&b)
	for part, i in parts {
		if i > 0 do strings.write_byte(&b, 0)
		strings.write_string(&b, part)
	}
	digest := hash.fnv64a(transmute([]byte)strings.to_string(b))
	return fmt.aprintf("%016x", digest)
}

// case_group splits the corpus into a `train` majority and a `holdout`
// fifth, keyed off the content digest so the split is stable across runs and
// independent of file order. The holdout exists to catch overfitting: work
// that special-cases test inputs raises the train rate without moving the
// holdout rate. See scripts/conformance_check.py.
case_group :: proc(digest: string) -> string {
	// The digest is hex; its last nibble is a uniform 0-15 bucket.
	last := digest[len(digest) - 1]
	v: int
	switch {
	case last >= '0' && last <= '9':
		v = int(last - '0')
	case:
		v = int(last-'a') + 10
	}
	return v < 3 ? "holdout" : "train"
}

// Report accumulates per-case results and writes them as JSON.
Report :: struct {
	suite:      string,
	corpus_dir: string,
	entries:    [dynamic]Report_Entry,
	// A handful of corpus cases are byte-identical duplicates within one
	// file. Their content digests collide by definition, so the second and
	// later occurrences get a `-N` suffix to keep report keys 1:1 with cases.
	seen:       map[string]int,
}

Report_Entry :: struct {
	id:     string, // "<file>#<digest>"
	status: string, // "pass" | "fail" | "skip:<reason>"
	group:  string, // "train" | "holdout"
}

report_add :: proc(r: ^Report, file: string, digest: string, status: string) {
	id := fmt.aprintf("%s#%s", file, digest)
	count := r.seen[id]
	r.seen[id] = count + 1
	if count > 0 {
		suffixed := fmt.aprintf("%s-%d", id, count + 1)
		delete(id)
		id = suffixed
	}
	append(
		&r.entries,
		Report_Entry{id = id, status = strings.clone(status), group = case_group(digest)},
	)
}

report_delete :: proc(r: ^Report) {
	for e in r.entries {
		delete(e.id)
		delete(e.status)
	}
	delete(r.entries)
	// The map's keys alias the first-occurrence entry ids freed above, so
	// only the map's own storage is released here.
	delete(r.seen)
}

// report_write serializes the report to `path`. Keys are `<file>#<digest>`
// and statuses are fixed vocabulary, so no JSON string escaping is required
// beyond rejecting a path we cannot write.
report_write :: proc(r: ^Report, path: string) -> bool {
	b: strings.Builder
	defer strings.builder_destroy(&b)

	fmt.sbprintfln(&b, "{{")
	fmt.sbprintfln(&b, `  "suite": "%s",`, r.suite)
	fmt.sbprintfln(&b, `  "corpus_dir": "%s",`, r.corpus_dir)
	fmt.sbprintfln(&b, `  "cases": {{`)
	for e, i in r.entries {
		comma := i == len(r.entries) - 1 ? "" : ","
		fmt.sbprintfln(
			&b,
			`    "%s": {{"status": "%s", "group": "%s"}}%s`,
			e.id,
			e.status,
			e.group,
			comma,
		)
	}
	fmt.sbprintfln(&b, "  }}")
	fmt.sbprintfln(&b, "}}")

	err := os.write_entire_file(path, transmute([]byte)strings.to_string(b))
	return err == nil
}
