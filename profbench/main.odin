package main

// Throughput breakdown harness: tokenizer-only vs full parse, and the
// effect of swapping the general-purpose heap for a bump arena.
//
//	profbench MODE file.html    MODE = tok | parse | parse-arena

import html "../html"
import "../tokenizer"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:time"

ITERS :: 5

main :: proc() {
	if len(os.args) != 3 {
		fmt.eprintln("usage: profbench [tok|parse|parse-arena] file.html")
		os.exit(2)
	}
	mode := os.args[1]
	data, err := os.read_entire_file_from_path(os.args[2], context.allocator)
	if err != nil {
		fmt.eprintfln("cannot read %s: %v", os.args[2], err)
		os.exit(1)
	}
	source := string(data)
	mb := f64(len(source)) / (1024 * 1024)

	switch mode {
	case "tok":
		tokens := 0
		start := time.tick_now()
		for _ in 0 ..< ITERS {
			t: tokenizer.Tokenizer
			t.source = source
			t.state = .Data
			tokens = 0
			for {
				tok, ok := tokenizer.next(&t)
				if !ok {
					break
				}
				tokens += 1
				_ = tok
			}
			tokenizer.tokenizer_delete(&t)
		}
		total := time.duration_seconds(time.tick_since(start))
		fmt.printfln("tokenize-only   %8.1f MB/s  (%d tokens)", mb * ITERS / total, tokens)

	case "tok-arena":
		// Same state machine, but every clone lands in a bump arena and
		// nothing is freed: isolates the state machine from malloc/free.
		tokens := 0
		start := time.tick_now()
		for _ in 0 ..< ITERS {
			arena: virtual.Arena
			_ = virtual.arena_init_growing(&arena)
			context.allocator = virtual.arena_allocator(&arena)
			t: tokenizer.Tokenizer
			t.source = source
			t.state = .Data
			tokens = 0
			for {
				_, ok := tokenizer.next(&t)
				if !ok {
					break
				}
				tokens += 1
			}
			virtual.arena_destroy(&arena)
		}
		total := time.duration_seconds(time.tick_since(start))
		fmt.printfln("tokenize-arena  %8.1f MB/s  (%d tokens)", mb * ITERS / total, tokens)

	case "parse":
		start := time.tick_now()
		for _ in 0 ..< ITERS {
			doc := html.parse(source)
			html.document_delete(&doc)
		}
		total := time.duration_seconds(time.tick_since(start))
		fmt.printfln("parse (heap)    %8.1f MB/s", mb * ITERS / total)

	case "parse-arena":
		start := time.tick_now()
		nodes := 0
		for _ in 0 ..< ITERS {
			arena: virtual.Arena
			_ = virtual.arena_init_growing(&arena)
			doc := html.parse(source, virtual.arena_allocator(&arena))
			nodes = len(doc.nodes)
			virtual.arena_destroy(&arena)
		}
		total := time.duration_seconds(time.tick_since(start))
		fmt.printfln("parse (arena)   %8.1f MB/s  (%d nodes)", mb * ITERS / total, nodes)

	case "count":
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		context.allocator = mem.tracking_allocator(&track)
		doc := html.parse(source, context.allocator)
		fmt.printfln(
			"allocations: %d total, %d peak bytes, %d current bytes, %d nodes",
			track.total_allocation_count,
			track.peak_memory_allocated,
			track.current_memory_allocated,
			len(doc.nodes),
		)
		fmt.printfln(
			"per node: %.2f allocs   per input byte: %.3f allocs, %.2f bytes peak",
			f64(track.total_allocation_count) / f64(len(doc.nodes)),
			f64(track.total_allocation_count) / f64(len(source)),
			f64(track.peak_memory_allocated) / f64(len(source)),
		)

	case:
		fmt.eprintln("unknown mode")
		os.exit(2)
	}
}
