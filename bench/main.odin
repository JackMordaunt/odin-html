package main

/*
	Benchmark harness: parse and query throughput.

	Usage:
		bench file.html

	Prints one line per benchmark: name, iterations, average time per
	operation, and (for parse) MB/s. Query benchmarks run against a single
	pre-parsed document and report the match count so cross-implementation
	comparisons can verify they are measuring the same work.
*/

import html "../html"
import "core:fmt"
import "core:os"
import "core:time"

PARSE_ITERATIONS :: 20
QUERY_ITERATIONS :: 200

SELECTORS :: []string {
	"li",
	".post",
	".tag",
	"section .tag-link",
	"ul > li",
	"li:first-child",
	"a[href]",
	"article[data-post-id]",
	"#footer",
	"h2, h3",
}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: bench file.html")
		os.exit(2)
	}

	data, err := os.read_entire_file_from_path(os.args[1], context.allocator)
	if err != nil {
		fmt.eprintfln("bench: cannot read %s: %v", os.args[1], err)
		os.exit(1)
	}
	defer delete(data)
	source := string(data)

	fmt.printfln("input: %s (%d bytes)", os.args[1], len(source))

	// Parse throughput.
	{
		start := time.tick_now()
		for _ in 0 ..< PARSE_ITERATIONS {
			doc := html.parse(source)
			html.document_delete(&doc)
		}
		total := time.tick_since(start)
		per_op := time.Duration(int(total) / PARSE_ITERATIONS)
		mb_per_s :=
			f64(len(source)) * f64(PARSE_ITERATIONS) / (1024 * 1024) /
			time.duration_seconds(total)
		fmt.printfln("parse                       %4d iters  %10v/op  %8.1f MB/s", PARSE_ITERATIONS, per_op, mb_per_s)
	}

	// Query throughput on a pre-parsed document.
	doc := html.parse(source)
	defer html.document_delete(&doc)

	for selector in SELECTORS {
		count := 0
		start := time.tick_now()
		for _ in 0 ..< QUERY_ITERATIONS {
			refs := html.query(&doc, selector)
			count = len(refs)
			delete(refs)
		}
		total := time.tick_since(start)
		per_op := time.Duration(int(total) / QUERY_ITERATIONS)
		fmt.printfln("query %-21s %4d iters  %10v/op  %8d matches", selector, QUERY_ITERATIONS, per_op, count)
	}
}
