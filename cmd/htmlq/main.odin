package main

import html "../../html"
import "core:fmt"
import "core:os"
import "core:strings"

USAGE :: `usage: htmlq [--json] SELECTOR [file]

Reads HTML from file (or stdin) and prints each node matching the CSS
selector, one per line.

  --json   emit each match as a JSON object {"name", "attrs", "text", "html"}
           instead of raw HTML
`

main :: proc() {
	json_mode := false
	positionals: [dynamic]string
	defer delete(positionals)

	for arg in os.args[1:] {
		switch arg {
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

	if len(positionals) < 1 || len(positionals) > 2 {
		fmt.eprint(USAGE)
		os.exit(2)
	}
	selector := positionals[0]
	path := positionals[1] if len(positionals) == 2 else ""

	input, input_ok := read_input(path)
	if !input_ok {
		os.exit(1)
	}
	defer delete(input)

	doc := html.parse(string(input))
	defer html.document_delete(&doc)

	it, selector_ok := html.query_iter(&doc, selector)
	if !selector_ok {
		fmt.eprintfln("htmlq: invalid selector: %q", selector)
		os.exit(2)
	}

	out: strings.Builder
	defer strings.builder_destroy(&out)

	for ref in html.next(&it) {
		strings.builder_reset(&out)
		if json_mode {
			write_json(&doc, ref, &out)
		} else {
			html.render_html(&doc, ref, &out)
		}
		fmt.println(strings.to_string(out))
	}
}

// read_input reads the file at `path`, or stdin when path is empty.
read_input :: proc(path: string) -> (data: []byte, ok: bool) {
	if path != "" {
		bytes, err := os.read_entire_file_from_path(path, context.allocator)
		if err != nil {
			fmt.eprintfln("htmlq: cannot read file %s: %v", path, err)
			return nil, false
		}
		return bytes, true
	}

	bytes, err := os.read_entire_file_from_file(os.stdin, context.allocator)
	if err != nil {
		fmt.eprintfln("htmlq: cannot read stdin: %v", err)
		return nil, false
	}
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
