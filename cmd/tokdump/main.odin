package main

/*
	tokdump — print the tokenizer's token stream for a file, one token per
	line, in the html5lib tokenizer test format. For debugging divergences
	between the token stream and the tree.

	Usage:
		tokdump file.html            # standalone: the tokenizer picks
		                             # RCDATA/RAWTEXT states by tag name
		cat file.html | tokdump
*/

import "../../tokenizer"
import "core:fmt"
import "core:os"
import "core:strings"

main :: proc() {
	data: []byte
	err: os.Error
	switch len(os.args) {
	case 1:
		data, err = os.read_entire_file_from_file(os.stdin, context.allocator)
	case 2:
		data, err = os.read_entire_file_from_path(os.args[1], context.allocator)
	case:
		fmt.eprintln("usage: tokdump [file.html]")
		os.exit(2)
	}
	if err != nil {
		fmt.eprintfln("tokdump: cannot read input: %v", err)
		os.exit(1)
	}

	t: tokenizer.Tokenizer
	t.source = string(data)
	t.state = .Data
	t.record_errors = true
	defer tokenizer.tokenizer_delete(&t)

	names := tokenizer.ERROR_NAMES
	for {
		tok, ok := tokenizer.next(&t)
		if !ok {
			break
		}
		switch tok.kind {
		case .Character:
			fmt.printfln("Character %q%s", tok.text, tok.text_is_source ? "" : " (owned)")
		case .Start_Tag:
			b: strings.Builder
			for a in tok.attrs {
				fmt.sbprintf(&b, " %s=%q", a.name, a.value)
			}
			fmt.printfln("StartTag <%s%s>%s", tok.name, strings.to_string(b), tok.self_closing ? " self-closing" : "")
			strings.builder_destroy(&b)
		case .End_Tag:
			fmt.printfln("EndTag </%s>", tok.name)
		case .Comment:
			fmt.printfln("Comment %q", tok.text)
		case .Doctype:
			fmt.printfln("DOCTYPE %q public=%q system=%q force-quirks=%v", tok.name, tok.public_id, tok.system_id, tok.force_quirks)
		case .Processing_Instruction:
			fmt.printfln("PI <?%s %s?>", tok.name, tok.text)
		case .EOF:
			fmt.println("EOF")
		}
	}
	errs := tokenizer.all_errors(&t)
	defer delete(errs)
	for e in errs {
		line, col := tokenizer.error_line_col(t.source, e.offset)
		fmt.printfln("error (%d:%d) %s", line, col, names[e.code])
	}
}
