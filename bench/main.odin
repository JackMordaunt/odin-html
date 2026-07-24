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

// Iteration counts scale down with input size so giant inputs stay
// tractable: parse targets ~500MB of total work, queries ~2GB of scanned
// arena per selector.
parse_iterations :: proc(size: int) -> int {
	return clamp(512 * 1024 * 1024 / max(size, 1), 1, 20)
}

query_iterations :: proc(size: int) -> int {
	return clamp(2 * 1024 * 1024 * 1024 / max(size, 1), 3, 200)
}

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

	parse_iters := parse_iterations(len(source))
	query_iters := query_iterations(len(source))

	// Parse throughput.
	{
		start := time.tick_now()
		for _ in 0 ..< parse_iters {
			doc := html.parse(source)
			html.document_delete(&doc)
		}
		total := time.tick_since(start)
		per_op := time.Duration(int(total) / parse_iters)
		mb_per_s :=
			f64(len(source)) * f64(parse_iters) / (1024 * 1024) /
			time.duration_seconds(total)
		fmt.printfln("parse                       %4d iters  %10v/op  %8.1f MB/s", parse_iters, per_op, mb_per_s)
	}

	// Query throughput on a pre-parsed document.
	doc := html.parse(source)
	defer html.document_delete(&doc)

	for selector in SELECTORS {
		count := 0
		start := time.tick_now()
		for _ in 0 ..< query_iters {
			refs := html.query(&doc, selector)
			count = len(refs)
			delete(refs)
		}
		total := time.tick_since(start)
		per_op := time.Duration(int(total) / query_iters)
		fmt.printfln("query %-21s %4d iters  %10v/op  %8d matches", selector, query_iters, per_op, count)
	}
}
