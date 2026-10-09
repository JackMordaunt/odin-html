package main

import html "../../html"
import "../../tracer"
import "core:debug/trace"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

USAGE :: `usage: htmlq [-q SELECTOR] [-i] [--json] [file]

Reads HTML from file (or stdin). Interactive by default: type the selector
and see matches live; Enter prints the final matches to stdout, Esc/Ctrl-C
aborts.

  -q, --query SELECTOR
           print nodes matching SELECTOR and exit (disables interactive);
           combined with -i, seeds the interactive prompt instead
  -i, --interactive
           stay interactive even when -q is given
  --json   emit each match as a JSON object {"name", "attrs", "text", "html"}
           instead of raw HTML
`

main :: proc() {
	tracer.zone_scoped("main")

	context.assertion_failure_proc = trace.assertion_failure_proc

	// Route every allocation through Tracy so the Memory tab in the
	// profiler shows real data instead of being empty.
	alloc_data: tracer.Profiled_Allocator_Data
	context.allocator = tracer.make_profiled_allocator(
		self              = &alloc_data,
	
	
		backing = context.allocator,
	)

	json_mode := false
	force_interactive := false
	has_query := false
	selector := ""
	positionals: [dynamic]string
	defer delete(positionals)

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		arg := args[i]
		switch arg {
		case "-q", "--query":
			if i + 1 >= len(args) {
				fmt.eprintln("htmlq: -q requires a selector argument")
				os.exit(2)
			}
			i += 1
			selector = args[i]
			has_query = true
		case "-i", "--interactive":
			force_interactive = true
		case "--json":
			json_mode = true
		case "-h", "--help":
			fmt.print(USAGE)
			return
		case:
			if strings.has_prefix(arg, "-") {
				fmt.eprintfln("htmlq: unknown flag: %s", arg)
				os.exit(2)
			}
			append(&positionals, arg)
		}
	}

	// Interactive unless -q alone asks for a one-shot query;
	// -q with -i seeds the interactive prompt.
	interactive := force_interactive || !has_query

	if len(positionals) > 1 {
		fmt.eprint(USAGE)
		os.exit(2)
	}
	path := positionals[0] if len(positionals) == 1 else ""

	// Without a file and with a terminal on stdin there is no HTML to read.
	if path == "" && posix.isatty(posix.STDIN_FILENO) {
		fmt.eprintln("htmlq: no input: provide a file or pipe HTML to stdin")
		fmt.eprint(USAGE)
		os.exit(2)
	}

	input, input_ok := read_input(path)
	if !input_ok {
		os.exit(1)
	}
	defer delete(input)

	// spec 13.2.3.2: sniff the byte stream (BOM, <meta charset>, then a
	// default). Local files are very often undeclared UTF-8, which the spec
	// singles out as worth autodetecting.
	doc := html.parse_bytes(input, options = html.Parse_Options{sniff = {autodetect_utf8 = true}})
	defer html.document_delete(&doc)

	// Owns the selector accepted interactively; "" (a no-op delete) otherwise.
	accepted_selector: string
	defer delete(accepted_selector)

	if interactive {
		when TERM_SUPPORTED {
			accepted, term_ok: bool
			accepted_selector, accepted, term_ok = run_interactive(&doc, selector)
			if !term_ok {
				fmt.eprintln("htmlq: interactive mode needs a terminal (cannot open /dev/tty)")
				os.exit(1)
			}
			if !accepted {
				os.exit(130)
			}
			selector = accepted_selector
		} else {
			fmt.eprintln("htmlq: interactive mode is not supported on this platform")
			os.exit(1)
		}
	}

	// Interactive emits with the same prefix semantics the preview showed —
	// Enter must print exactly what was on screen. One-shot -q stays exact.
	mode := html.Match_Mode.Prefix if interactive else html.Match_Mode.Exact
	if !emit_matches(&doc, selector, json_mode, mode) {
		os.exit(2)
	}
}

// emit_matches prints every node matching `selector` to stdout, one per
// line, raw or JSON. Returns false if the selector fails to parse.
emit_matches :: proc(
	doc: ^html.Document,
	selector: string,
	json_mode: bool,
	mode: html.Match_Mode,
) -> bool {
	ctx := tracer.zone_scoped("htmlq.emit_matches")
	tracer.zone_text(ctx, selector)

	it, sel_err := html.query_iter(doc, selector, mode)
	if sel_err.message != "" {
		fmt.eprintfln("htmlq: invalid selector: %s at offset %d", sel_err.message, sel_err.offset)
		return false
	}

	out: strings.Builder
	defer strings.builder_destroy(&out)

	count := 0
	for ref in html.next(&it) {
		strings.builder_reset(&out)
		if json_mode {
			write_json(doc, ref, &out)
		} else {
			html.render_html(doc, ref, &out)
		}
		fmt.println(strings.to_string(out))
		count += 1
	}
	tracer.zone_value(ctx, u64(count))
	return true
}

// read_input reads the file at `path`, or stdin when path is empty.
read_input :: proc(path: string) -> (data: []byte, ok: bool) {
	ctx := tracer.zone_scoped("htmlq.read_input")

	if path != "" {
		bytes, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil {
			fmt.eprintfln("htmlq: cannot read file %s: %v", path, err)
			return nil, false
		}
		tracer.zone_value(ctx, u64(len(bytes)))
		return bytes, true
	}

	bytes, err := os.read_entire_file_from_file(os.stdin, context.allocator)
	if err != nil {
		fmt.eprintfln("htmlq: cannot read stdin: %v", err)
		return nil, false
	}
	tracer.zone_value(ctx, u64(len(bytes)))
	return bytes, true
}

// write_json writes one match as a single-line JSON object:
// {"name": tag, "attrs": {name: value, ...}, "text": text content, "html": outer html}
write_json :: proc(doc: ^html.Document, ref: html.Node_Ref, sb: ^strings.Builder) {
	strings.write_string(sb, `{"name":`)
	write_json_string(sb, html.node_name(doc, ref))

	strings.write_string(sb, `,"attrs":{`)
	for attr, i in html.node_attrs(doc, ref) {
		if i > 0 {
			strings.write_byte(sb, ',')
		}
		write_json_string(sb, attr.name)
		strings.write_byte(sb, ':')
		write_json_string(sb, attr.value)
	}
	strings.write_byte(sb, '}')

	tmp: strings.Builder
	defer strings.builder_destroy(&tmp)

	strings.write_string(sb, `,"text":`)
	html.text_content(doc, ref, &tmp)
	write_json_string(sb, strings.to_string(tmp))

	strings.write_string(sb, `,"html":`)
	strings.builder_reset(&tmp)
	html.render_html(doc, ref, &tmp)
	write_json_string(sb, strings.to_string(tmp))

	strings.write_byte(sb, '}')
}

// write_json_string writes `s` as a JSON string literal, escaping quotes,
// backslashes, and control characters. Multi-byte UTF-8 passes through.
write_json_string :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			strings.write_string(sb, `\"`)
		case '\\':
			strings.write_string(sb, `\\`)
		case '\n':
			strings.write_string(sb, `\n`)
		case '\r':
			strings.write_string(sb, `\r`)
		case '\t':
			strings.write_string(sb, `\t`)
		case:
			if c < 0x20 {
				fmt.sbprintf(sb, "\\u%04x", c)
			} else {
				strings.write_byte(sb, c)
			}
		}
	}
	strings.write_byte(sb, '"')
}

