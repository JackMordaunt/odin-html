# html

An HTML5 tokenizer, tree builder, and CSS query layer for Odin, built on the
WHATWG HTML parsing algorithm (spec §13.2). Data-oriented: nodes live in
`#soa` arrays and refer to each other by index; every string slices the
source.

## Status

Measured against the unmodified upstream conformance corpora with
`scripts/conformance.sh` (see `docs/CONFORMANCE.md` for what that protects):

| suite | pass | rate |
|---|---|---|
| tree construction (WPT html5lib-tests `37cfee85`) | 1930 / 1934 | 99.8% |
| tree-construction parse errors (`#new-errors`) | 287 / 295 | 97.3% |
| tokenizer (html5lib-tests `0b8d24c1`) | 7024 / 7036 | 99.8% |
| tokenizer parse errors (`errors` arrays) | 6993 / 7036 | 99.4% |
| encoding sniffing (html5lib-tests `224991ec`) | 82 / 82 | 100% |

The tree builder implements every insertion mode, the adoption agency
algorithm, foster parenting, `<template>`, foreign content (SVG / MathML),
fragment parsing, the scripting flag, and processing instructions. The input
byte stream layer (§13.2.3) implements the encoding sniffing algorithm, the
prescan, and every Encoding Standard decoder (verified against an
independent transcription over the full indexes). Parse errors (§13.2.2) are
reported with spec codes and positions when `Parse_Options.record_errors` is
set.

The cases that do not pass, and why, are listed in `docs/CONFORMANCE.md`
under "Known non-passing cases". None of them is a parsing rule this library
gets wrong; they are script execution, a corpus that predates the spec's
processing-instruction change, and corpus-derivation artifacts.

## Usage

```odin
package main

import html "../"
import "core:fmt"

main :: proc() {
	doc := html.parse("<!DOCTYPE html><ul><li>one</li><li>two</li></ul>")
	defer html.document_delete(&doc)

	refs, _ := html.query(&doc, "ul > li")
	defer delete(refs)
	for ref in refs {
		fmt.println(html.node_name(&doc, ref))
	}
}
```

`parse` returns a `Document` whose node 0 is the Document node; its children
are the DOCTYPE, the `<html>` element, and any document-level comments, in
tree order. `parse_fragment(text, "td")` runs the fragment parsing algorithm
and returns the fragment's nodes as children of node 0.
`Parse_Options.scripting` sets the scripting flag (`<noscript>` becomes raw
text). `parse_bytes` takes raw bytes: it runs the encoding sniffing
algorithm (BOM, `Parse_Options.sniff` overrides and transport label, the
`<meta charset>` prescan, autodetection, default windows-1252), decodes with
the Encoding Standard's decoders, and re-parses if a `<meta charset>` found
while parsing contradicts a tentative guess. `Parse_Options.record_errors`
fills `Document.errors` with spec-coded parse errors and byte offsets.

All strings on nodes and attributes slice `Document.source`. The Document
owns one arena; `document_delete` frees everything in one call.

## Layout

| path | role |
|---|---|
| `tokenizer/` | HTML5 tokenizer (state machine, entity table) |
| `parser/` | tree builder, document storage, encoding sniffing, serialization |
| `html/` | porcelain: selectors, query engine, render |
| `cmd/htmlq` | CLI / TUI |
| `cmd/treedump` | html5lib tree dump, used by the differential tester |
| `cmd/tokdump` | token stream dump, for tokenizer-vs-tree debugging |
| `cmd/decode` | byte stream → UTF-8 via the encoding layer |

Dependencies flow one way: `tokenizer ← parser ← html ← cmd/*`.

## Performance

Parse throughput, release build (`-o:aggressive -no-bounds-check`), Apple
M1 Pro, single thread, measured with `./bench-odin <file>`. lexbor 3.0.0 and
Go's `golang.org/x/net/html` (v0.58.0, Go 1.26.1) measured with the same
iteration rule on the same machine.

| input | odin-html | lexbor | Go x/net/html |
|---|---|---|---|
| en.wikipedia.org/wiki/HTML (791 KB) | 205 MB/s | 210 MB/s | 76 MB/s |
| `bench-corpus.html` (105 MB, synthetic) | 165 MB/s | 140 MB/s | 68 MB/s |

Tokenizer alone (`profbench tok`) runs at 503–559 MB/s on those inputs, so
tree construction is roughly two thirds of parse time.

Caveat on the benchmark harness: `bench/main.odin`'s selectors were chosen
for a synthetic corpus and many match zero nodes there, where the seed-tag
prefilter returns early. Query numbers from those rows measure the
prefilter, not the query engine.
