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

import back "../vendor/back"
import "../tracer"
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

// Realistic selectors for real-world HTML pages. These match common
// element/class patterns found on Wikipedia, MDN, docs sites, etc.
REAL_SELECTORS :: []string {
	"a",
	"a[href]",
	"div",
	"span",
	"p",
	"img",
	"h1, h2, h3",
	"li",
	"ul > li",
	"table",
	"link",
	"meta",
	"script",
	"style",
	".header",
	".footer",
	".nav",
	".menu",
	".content",
	".container",
	"#content",
	"#main",
	"#header",
	"#footer",
	"input[type]",
}

main :: proc() {
	tracer.zone_scoped("main")

	back.register_segfault_handler()
	context.assertion_failure_proc = back.assertion_failure_proc

	// Route every allocation through Tracy so the Memory tab in the
	// profiler shows real data instead of being empty. Wraps whatever
	// context.allocator already was; must be set before any allocations
	// we want visible (the file read included).
	alloc_data: tracer.Profiled_Allocator_Data
	context.allocator = tracer.make_profiled_allocator(
		self              = &alloc_data,
	
	
		backing = context.allocator,
	)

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
		ctx := tracer.zone_scoped("bench:parse")
		start := time.tick_now()
		for _ in 0 ..< parse_iters {
			doc := html.parse(source)
			html.document_delete(&doc)
		}
		total := time.tick_since(start)
		tracer.zone_value(ctx, u64(len(source) * parse_iters))
		per_op := time.Duration(int(total) / parse_iters)
		mb_per_s :=
			f64(len(source)) * f64(parse_iters) / (1024 * 1024) /
			time.duration_seconds(total)
		fmt.printfln("parse                       %4d iters  %10v/op  %8.1f MB/s", parse_iters, per_op, mb_per_s)
	}

	// Query throughput on a pre-parsed document.
	doc := html.parse(source)
	defer html.document_delete(&doc)

	for selector in REAL_SELECTORS {
		ctx := tracer.zone_scoped("bench:query")
		// Overrides the zone's displayed name with the selector under test,
		// so the timeline distinguishes each selector's bar at a glance
		// instead of showing ten identical "bench:query" entries.
		tracer.zone_name(ctx, selector)

		count := 0
		start := time.tick_now()
		for _ in 0 ..< query_iters {
			refs := html.query(&doc, selector)
			count = len(refs)
			delete(refs)
		}
		total := time.tick_since(start)
		tracer.zone_value(ctx, u64(count))
		per_op := time.Duration(int(total) / query_iters)
		fmt.printfln("query %-21s %4d iters  %10v/op  %8d matches", selector, query_iters, per_op, count)
	}
}
