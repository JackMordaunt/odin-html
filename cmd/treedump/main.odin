package main

/*
	treedump — print a document's html5lib `| `-prefixed tree serialization.

	The differential tester (scripts/difftest.py) runs this and the lexbor
	oracle (scripts/oracle/lexbor_dump.c) over the same page and diffs the two
	trees. Any difference is a divergence from a ~100%-conformant
	implementation on real-world input: bug signal that no fixed corpus can
	supply and no implementation can memorize.

	Usage:
		treedump [--fragment CONTEXT] [--scripting] [file.html]
		cat file.html | treedump

	--fragment runs the fragment parsing algorithm with the named context
	element ("td", "svg path", "math mi"); --scripting sets the scripting flag.
	Both mirror the html5lib #document-fragment / #script-on directives.
*/

import "../../parser"
import "core:fmt"
import "core:os"
import "core:strings"

main :: proc() {
	options: parser.Parse_Options
	path := ""
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "--scripting":
			options.scripting = true
		case "--fragment":
			if i + 1 >= len(args) {
				fmt.eprintln("treedump: --fragment needs a context element")
				os.exit(2)
			}
			i += 1
			ctx := args[i]
			switch {
			case strings.has_prefix(ctx, "svg "):
				options.fragment_namespace = .SVG
				ctx = ctx[len("svg "):]
			case strings.has_prefix(ctx, "math "):
				options.fragment_namespace = .MathML
				ctx = ctx[len("math "):]
			}
			options.fragment_context = ctx
		case:
			if path != "" {
				fmt.eprintln("usage: treedump [--fragment CONTEXT] [--scripting] [file.html]")
				os.exit(2)
			}
			path = args[i]
		}
	}

	source: string
	if path == "" {
		data, err := os.read_entire_file_from_file(os.stdin, context.allocator)
		if err != nil {
			fmt.eprintfln("treedump: cannot read stdin: %v", err)
			os.exit(1)
		}
		source = string(data)
	} else {
		data, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil {
			fmt.eprintfln("treedump: cannot read %s: %v", path, err)
			os.exit(1)
		}
		source = string(data)
	}

	doc := parser.parse(source, context.allocator, options)
	defer parser.document_delete(&doc)

	out := parser.serialize_tree(&doc, 0)
	defer delete(out)
	fmt.print(out)
}
