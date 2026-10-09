package main

/*
	A standalone fuzz target for the HTML parser.

	Every iteration builds an input one of four ways and parses it; any
	assertion failure or panic (routed through context.assertion_failure_proc)
	is intercepted and the input dumped in hex + ASCII. Bounds-check failures
	trap without unwinding, so the input is also written to
	html_fuzz_crash.txt before every parse; a hard crash leaves it behind.

	Modes, chosen per iteration:
	  generate  a random document from a grammar covering every construct the
	            tree builder has a rule for (tables, templates, foreign
	            content, framesets, raw-text elements, CDATA, processing
	            instructions, DOCTYPE identifiers, entities, NUL, CR)
	  mutate    a real input — the html5lib tree-construction cases and any
	            pages in corpus/real/ — with random byte damage (flips, inserts,
	            deletes, duplicated and spliced ranges, truncation)
	  bytes     a generated document with a random <meta charset>, random
	            high bytes, and random Sniff_Options, through parse_bytes: the
	            sniff → decode → change-the-encoding re-parse path
	  fragment  a generated document through parse_fragment with a random
	            context element, HTML or foreign

	Run:
		odin run scripts/fuzz.odin -file -- 200000          # default seed
		odin run scripts/fuzz.odin -file -- 200000 42       # seed 42
		odin run scripts/fuzz.odin -file -- 5000 7 --dump build/difffuzz

	--dump writes each input to DIR/NNNNNN.html instead of only parsing it,
	restricted to the generate mode and to constructs the lexbor 3.0.0 oracle
	agrees with the current spec on (no processing instructions, no <select>
	family, ASCII plus valid UTF-8), so scripts/difftest.py can diff the two
	implementations over inputs nobody wrote. scripts/difffuzz.sh runs both.

	The seed is fixed by default so a run is reproducible; a different seed
	explores different inputs. Not part of the automated suite (see
	scripts/build.sh): it is non-deterministic across seeds by design.
*/

import "../parser"
import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Tag names the tree builder has a rule for, plus a few ordinary ones.
TAGS: []string = {
	"div", "span", "p", "ul", "ol", "li", "dl", "dd", "dt", "a", "img", "br", "hr",
	"table", "caption", "colgroup", "col", "thead", "tbody", "tfoot", "tr", "td", "th",
	"form", "input", "button", "select", "option", "optgroup", "textarea", "label",
	"script", "style", "title", "meta", "link", "base", "noscript", "noframes", "noembed",
	"h1", "h2", "h3", "h4", "h5", "h6", "pre", "listing", "plaintext", "xmp", "iframe",
	"b", "i", "u", "em", "strong", "font", "nobr", "big", "small", "code", "s", "tt",
	"applet", "marquee", "object", "template", "frameset", "frame", "body", "head", "html",
	"svg", "math", "foreignObject", "desc", "mi", "mo", "mn", "ms", "mtext", "annotation-xml",
	"ruby", "rb", "rt", "rp", "rtc", "search", "main", "article", "section", "image",
	"address", "center", "details", "summary", "figure", "menu", "nav", "custom-widget",
}

// Tags the oracles parse by an older spec; excluded in --dump mode. lexbor
// 3.0.0 predates the 2024 <select> parsing model; Chrome and x/net/html do
// not treat <search> as special, so two of three votes are wrong there.
ORACLE_UNSAFE_TAGS: []string = {"select", "option", "optgroup", "search"}

ATTR_NAMES: []string = {
	"class", "id", "href", "src", "type", "name", "value", "alt", "title", "data-x",
	"colspan", "disabled", "selected", "charset", "http-equiv", "content", "xlink:href",
	"xml:lang", "xmlns", "definitionurl", "viewbox", "encoding", "shadowrootmode", "for",
}

ATTR_VALUES: []string = {
	"x", "hidden", "text/html", "application/xhtml+xml", "utf-8", "windows-1251", "a b c",
	"&amp;", "&lt", "&#65;", "&#xZZ;", "'", "\"", "<", ">", "", "  ", "café", "text/css",
}

ENTITIES: []string = {
	"amp", "lt", "gt", "quot", "apos", "nbsp", "copy", "notin", "not", "AMP", "unknown_entity",
	"#x41", "#65", "#0", "#xD800", "#x110000", "#x80", "#128512", "#", "#x", "",
}

TEXT_WORDS: []string = {
	"hello", "world", "foo", "bar", "42", "café", "<", ">", "&", "\"", "'", "  ", "\n\t",
	"\r\n", "\r", "", "]]>", "--", "-->", "<!", "</", "?>", "ÿ", "�", "\U0001F600",
}

ENCODING_LABELS: []string = {
	"utf-8", "utf8", "windows-1251", "iso-8859-2", "koi8-r", "shift_jis", "euc-jp", "gbk",
	"gb18030", "big5", "euc-kr", "iso-2022-jp", "utf-16", "utf-16le", "utf-16be",
	"x-user-defined", "replacement", "macintosh", "windows-874", "bogus-label", "",
}

FRAGMENT_CONTEXTS: []string = {
	"div", "td", "tr", "tbody", "table", "caption", "colgroup", "select", "option", "template",
	"title", "textarea", "script", "style", "plaintext", "noscript", "frameset", "html", "body",
	"head", "p", "svg", "math", "foreignObject", "mi", "annotation-xml", "form", "ruby",
}

DEFAULT_SEED :: u64(0xDEAD_BEEF_CAFE_BABE)
CRASH_FILE :: "html_fuzz_crash.txt"

Mode :: enum {
	Generate,
	Mutate,
	Bytes,
	Fragment,
}

// In-memory copy of the input currently being parsed, plus its coordinates.
// fuzz_panic reads these so a caught assertion/panic can print the offending
// bytes without dereferencing freed memory.
g_input: [dynamic]byte
g_iteration: int
g_seed: u64
g_mode: Mode
g_detail: string
g_seeds: [dynamic]string // mutation seed inputs
g_oracle_safe: bool

main :: proc() {
	iterations := 100_000
	seed := DEFAULT_SEED
	dump_dir := ""

	args := os.args[1:]
	positional := 0
	for i := 0; i < len(args); i += 1 {
		if args[i] == "--dump" && i + 1 < len(args) {
			dump_dir = args[i + 1]
			i += 1
			continue
		}
		n, ok := parse_u64(args[i])
		if !ok {
			fmt.eprintf("fuzz: bad argument %q\n", args[i])
			os.exit(2)
		}
		switch positional {
		case 0:
			iterations = int(n)
		case 1:
			seed = n
		}
		positional += 1
	}
	g_seed = seed
	g_oracle_safe = dump_dir != ""
	rand.reset_u64(seed)

	context.assertion_failure_proc = fuzz_panic

	load_seeds()
	fmt.eprintf("fuzz: %d iterations, seed 0x%x, %d mutation seeds\n", iterations, seed, len(g_seeds))
	if dump_dir != "" {
		os.make_directory(dump_dir)
		fmt.eprintf("fuzz: dumping oracle-safe inputs to %s\n", dump_dir)
	} else {
		fmt.eprintf("fuzz: on a hard crash (trap), the failing input is left in %s\n", CRASH_FILE)
	}

	buf: [dynamic]byte
	defer delete(buf)
	defer delete(g_input)

	for i in 0 ..< iterations {
		g_iteration = i
		clear(&buf)

		mode := Mode.Generate
		if dump_dir == "" {
			switch rand.uint_range(0, 10) {
			case 0, 1, 2, 3:
				mode = .Generate
			case 4, 5, 6:
				mode = .Mutate
			case 7, 8:
				mode = .Bytes
			case 9:
				mode = .Fragment
			}
			if mode == .Mutate && len(g_seeds) == 0 {
				mode = .Generate
			}
		}
		g_mode = mode
		g_detail = ""

		switch mode {
		case .Generate, .Fragment:
			generate(&buf, 0)
		case .Mutate:
			mutate(&buf)
		case .Bytes:
			generate_bytes(&buf)
		}

		clear(&g_input)
		append(&g_input, ..buf[:])
		if dump_dir != "" {
			close_trailing_bogus_comment(&buf)
			name := fmt.tprintf("%s/%06d.html", dump_dir, i)
			if err := os.write_entire_file(name, buf[:]); err != nil {
				fmt.eprintf("fuzz: cannot write %s: %v\n", name, err)
				os.exit(1)
			}
			continue
		}
		write_crash_file()

		switch mode {
		case .Generate, .Mutate:
			doc := parser.parse(string(buf[:]), options = random_options())
			exercise(&doc)
			parser.document_delete(&doc)
		case .Bytes:
			doc := parser.parse_bytes(buf[:], options = random_options())
			exercise(&doc)
			parser.document_delete(&doc)
		case .Fragment:
			ctx := FRAGMENT_CONTEXTS[rand.uint_range(0, uint(len(FRAGMENT_CONTEXTS)))]
			ns := parser.Namespace.HTML
			switch ctx {
			case "svg", "foreignObject":
				ns = .SVG
			case "math", "mi", "annotation-xml":
				ns = .MathML
			}
			g_detail = ctx
			doc := parser.parse_fragment(string(buf[:]), ctx, ns, scripting = rand.uint_range(0, 2) == 0)
			exercise(&doc)
			parser.document_delete(&doc)
		}

		if (i + 1) % 10_000 == 0 {
			fmt.eprintf("  ...%d/%d iterations OK\n", i + 1, iterations)
		}
	}

	if dump_dir == "" {
		// Clean exit: remove the crash file so a stale one isn't mistaken for
		// a real failure on the next run.
		os.remove(CRASH_FILE)
		fmt.eprintf("fuzz: done, %d iterations, no crashes\n", iterations)
	} else {
		fmt.eprintf("fuzz: wrote %d inputs to %s\n", iterations, dump_dir)
	}
}

// exercise walks the finished tree the way consumers do — the html5lib
// serializer, which visits every node and attribute — so the traversal and
// serialization code is fuzzed along with the parser.
exercise :: proc(doc: ^parser.Document) {
	out := parser.serialize_tree(doc, 0)
	delete(out)
}

// close_trailing_bogus_comment appends '>' when the document ends inside a
// "<!" or "<?" bogus comment. lexbor 3.0.0 folds the preceding text into a
// bogus comment cut off by EOF (the spec's comment data is empty), so the
// oracle-safe dump avoids that one construct at EOF.
close_trailing_bogus_comment :: proc(buf: ^[dynamic]byte) {
	last_lt := -1
	for i := len(buf) - 1; i >= 0; i -= 1 {
		if buf[i] == '>' {
			return
		}
		if buf[i] == '<' {
			last_lt = i
			break
		}
	}
	if last_lt >= 0 && last_lt + 1 < len(buf) && (buf[last_lt + 1] == '!' || buf[last_lt + 1] == '?') {
		append(buf, '>')
	}
}

// random_options varies the parser flags so the scripting and error-recording
// paths are exercised too.
random_options :: proc() -> parser.Parse_Options {
	opts: parser.Parse_Options
	opts.scripting = rand.uint_range(0, 3) == 0
	opts.record_errors = rand.uint_range(0, 2) == 0
	opts.sniff.autodetect_utf8 = rand.uint_range(0, 2) == 0
	if rand.uint_range(0, 4) == 0 {
		opts.sniff.transport_label = ENCODING_LABELS[rand.uint_range(0, uint(len(ENCODING_LABELS)))]
	}
	return opts
}

// ---------------------------------------------------------------------------
// Mutation seeds: html5lib tree-construction inputs and real pages
// ---------------------------------------------------------------------------

load_seeds :: proc() {
	load_dat_inputs("parser/html5lib-tests/tree-construction")
	load_files("corpus/real")
}

load_dat_inputs :: proc(dir_path: string) {
	dir, err := os.open(dir_path)
	if err != nil {
		return
	}
	defer os.close(dir)
	entries, _ := os.read_directory(dir, -1, context.allocator)
	defer os.file_info_slice_delete(entries, context.allocator)
	for entry in entries {
		if !strings.has_suffix(entry.name, ".dat") {
			continue
		}
		full, _ := filepath.join([]string{dir_path, entry.name})
		defer delete(full)
		data, rerr := os.read_entire_file_from_path(full, context.allocator)
		if rerr != nil {
			continue
		}
		// Each "#data" section runs to the next line starting with '#'.
		lines := strings.split(string(data), "\n")
		defer delete(lines)
		i := 0
		for i < len(lines) {
			if lines[i] != "#data" {
				i += 1
				continue
			}
			i += 1
			start := i
			for i < len(lines) && !strings.has_prefix(lines[i], "#") {
				i += 1
			}
			append(&g_seeds, strings.join(lines[start:i], "\n"))
		}
		// `data` is intentionally not freed: the seeds slice it.
	}
}

load_files :: proc(dir_path: string) {
	dir, err := os.open(dir_path)
	if err != nil {
		return
	}
	defer os.close(dir)
	entries, _ := os.read_directory(dir, -1, context.allocator)
	defer os.file_info_slice_delete(entries, context.allocator)
	for entry in entries {
		if !strings.has_suffix(entry.name, ".html") {
			continue
		}
		full, _ := filepath.join([]string{dir_path, entry.name})
		defer delete(full)
		data, rerr := os.read_entire_file_from_path(full, context.allocator)
		if rerr != nil {
			continue
		}
		// Real pages are large; keep a slice of up to 8 KB from a random
		// offset so a mutation run stays fast and still sees real structure.
		if len(data) > 8192 {
			start := rand.int_range(0, len(data) - 8192)
			append(&g_seeds, string(data[start:start + 8192]))
		} else {
			append(&g_seeds, string(data))
		}
	}
}

// mutate copies a random seed input and applies 1–8 random edits.
mutate :: proc(buf: ^[dynamic]byte) {
	src := g_seeds[rand.uint_range(0, uint(len(g_seeds)))]
	append_string(buf, src)
	edits := rand.int_range(1, 9)
	for _ in 0 ..< edits {
		if len(buf) == 0 {
			append_string(buf, TEXT_WORDS[rand.uint_range(0, uint(len(TEXT_WORDS)))])
			continue
		}
		pos := rand.int_range(0, len(buf))
		switch rand.uint_range(0, 8) {
		case 0:
			// flip a byte
			buf[pos] = byte(rand.uint_range(0, 256))
		case 1:
			// insert a random byte
			inject_at(buf, pos, byte(rand.uint_range(0, 256)))
		case 2:
			// delete a range
			n := min(rand.int_range(1, 16), len(buf) - pos)
			remove_range(buf, pos, pos + n)
		case 3:
			// duplicate a range
			n := min(rand.int_range(1, 32), len(buf) - pos)
			chunk := make([]byte, n)
			defer delete(chunk)
			copy(chunk, buf[pos:pos + n])
			for k in 0 ..< n {
				inject_at(buf, pos + k, chunk[k])
			}
		case 4:
			// splice a chunk from another seed
			other := g_seeds[rand.uint_range(0, uint(len(g_seeds)))]
			if len(other) > 0 {
				a := rand.int_range(0, len(other))
				n := min(rand.int_range(1, 64), len(other) - a)
				for k in 0 ..< n {
					inject_at(buf, pos + k, other[a + k])
				}
			}
		case 5:
			// truncate
			resize(buf, pos)
		case 6:
			// insert a syntax fragment
			frag := TEXT_WORDS[rand.uint_range(0, uint(len(TEXT_WORDS)))]
			for k in 0 ..< len(frag) {
				inject_at(buf, pos + k, frag[k])
			}
		case 7:
			// insert a NUL or a CR
			inject_at(buf, pos, rand.uint_range(0, 2) == 0 ? 0 : '\r')
		}
	}
}

// generate_bytes builds a document for parse_bytes: a declared or undeclared
// encoding, random high bytes, sometimes a BOM or a UTF-16 XML declaration.
generate_bytes :: proc(buf: ^[dynamic]byte) {
	switch rand.uint_range(0, 6) {
	case 0:
		append_string(buf, "\xEF\xBB\xBF")
	case 1:
		append_string(buf, "\xFF\xFE")
	case 2:
		append_string(buf, "<\x00?\x00x\x00")
	case 3:
		append_string(buf, "<?xml version='1.0' encoding='")
		append_string(buf, ENCODING_LABELS[rand.uint_range(0, uint(len(ENCODING_LABELS)))])
		append_string(buf, "'?>")
	}
	if rand.uint_range(0, 2) == 0 {
		append_string(buf, "<meta charset=")
		append_string(buf, ENCODING_LABELS[rand.uint_range(0, uint(len(ENCODING_LABELS)))])
		append_string(buf, ">")
	} else if rand.uint_range(0, 2) == 0 {
		append_string(buf, "<meta http-equiv=Content-Type content=\"text/html; charset=")
		append_string(buf, ENCODING_LABELS[rand.uint_range(0, uint(len(ENCODING_LABELS)))])
		append_string(buf, "\">")
	}
	generate(buf, 0)
	// Sprinkle high bytes: lead/trail ranges of the multi-byte encodings and
	// invalid UTF-8.
	for _ in 0 ..< rand.int_range(0, 24) {
		pos := rand.int_range(0, len(buf) + 1)
		inject_at(buf, pos, byte(rand.uint_range(0x80, 0x100)))
	}
	// Occasionally a second, contradicting <meta charset> deep in the body
	// so the change-the-encoding re-parse fires.
	if rand.uint_range(0, 3) == 0 {
		append_string(buf, "<meta charset=")
		append_string(buf, ENCODING_LABELS[rand.uint_range(0, uint(len(ENCODING_LABELS)))])
		append_string(buf, ">")
		generate(buf, 0)
	}
}

// ---------------------------------------------------------------------------
// Grammar
// ---------------------------------------------------------------------------

// generate appends a random HTML document to `buf`. `depth` bounds nesting
// so deeply recursive structures don't blow the parser's stack before the
// fuzzer can report interesting bugs.
generate :: proc(buf: ^[dynamic]byte, depth: int) {
	if depth == 0 {
		emit_preamble(buf)
	}
	n := rand.int_range(0, 24)
	for _ in 0 ..< n {
		emit_node(buf, depth)
	}
	if depth == 0 {
		switch rand.uint_range(0, 16) {
		case 0:
			append_byte(buf, 0)
		case 1:
			append_string(buf, "&")
		case 2:
			append_string(buf, "<")
		case 3:
			append_string(buf, "</")
		case 4:
			append_string(buf, "<!--")
		case 5:
			append_string(buf, "</html><!--after-->x")
		}
	}
}

// emit_preamble: DOCTYPEs of every shape the quirks logic distinguishes,
// leading comments and whitespace, stray bytes.
emit_preamble :: proc(buf: ^[dynamic]byte) {
	switch rand.uint_range(0, 8) {
	case 0:
		append_string(buf, "<!DOCTYPE html>")
	case 1:
		append_string(buf, "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\">")
	case 2:
		append_string(buf, "<!DOCTYPE html PUBLIC '-//W3C//DTD XHTML 1.0 Transitional//EN' 'x'>")
	case 3:
		append_string(buf, "<!DOCTYPE html SYSTEM \"about:legacy-compat\">")
	case 4:
		append_string(buf, "<!DOCTYPE")
	case 5:
		append_string(buf, "<!doctype potato PUBLIC>")
	}
	if rand.uint_range(0, 4) == 0 {
		append_string(buf, "\n  <!-- lead -->\n")
	}
	if rand.uint_range(0, 8) == 0 {
		append_string(buf, "</")
	}
}

pick_tag :: proc() -> string {
	for {
		tag := TAGS[rand.uint_range(0, uint(len(TAGS)))]
		if g_oracle_safe {
			unsafe := false
			for u in ORACLE_UNSAFE_TAGS {
				if u == tag {
					unsafe = true
				}
			}
			if unsafe {
				continue
			}
		}
		return tag
	}
}

emit_node :: proc(buf: ^[dynamic]byte, depth: int) {
	r := rand.uint_range(0, 100)
	switch {
	case r < 26:
		emit_text(buf)
	case r < 40:
		emit_start_tag(buf, false)
	case r < 48:
		emit_start_tag(buf, true)
	case r < 58:
		emit_end_tag(buf)
	case r < 64:
		emit_comment(buf)
	case r < 68:
		emit_cdata(buf)
	case r < 72:
		emit_pi(buf)
	case r < 79:
		emit_entity(buf)
	case r < 86:
		emit_malformed(buf)
	case r < 90:
		emit_raw_text_element(buf)
	case:
		if depth < 10 {
			tag := pick_tag()
			append_byte(buf, '<')
			append_string(buf, tag)
			maybe_attrs(buf)
			append_byte(buf, '>')
			generate(buf, depth + 1)
			if rand.uint_range(0, 4) != 0 {
				append_string(buf, "</")
				append_string(buf, tag)
				append_byte(buf, '>')
			}
		} else {
			emit_text(buf)
		}
	}
}

emit_text :: proc(buf: ^[dynamic]byte) {
	words := rand.int_range(0, 6)
	for _ in 0 ..< words {
		w := TEXT_WORDS[rand.uint_range(0, uint(len(TEXT_WORDS)))]
		if g_oracle_safe && w == "�" {
			w = "x"
		}
		append_string(buf, w)
		if rand.uint_range(0, 3) == 0 {
			append_byte(buf, ' ')
		}
	}
}

emit_start_tag :: proc(buf: ^[dynamic]byte, self_closing: bool) {
	tag := pick_tag()
	append_byte(buf, '<')
	if rand.uint_range(0, 8) == 0 {
		append_string(buf, strings.to_upper(tag, context.temp_allocator))
	} else {
		append_string(buf, tag)
	}
	maybe_attrs(buf)
	if self_closing {
		append_string(buf, rand.uint_range(0, 2) == 0 ? "/>" : " />")
	} else {
		append_byte(buf, '>')
	}
}

emit_end_tag :: proc(buf: ^[dynamic]byte) {
	tag := pick_tag()
	append_string(buf, "</")
	append_string(buf, tag)
	switch rand.uint_range(0, 8) {
	case 0:
		// unterminated
	case 1:
		append_string(buf, " x=1>") // attributes on an end tag
	case 2:
		append_string(buf, "/>")
	case:
		append_byte(buf, '>')
	}
}

emit_comment :: proc(buf: ^[dynamic]byte) {
	switch rand.uint_range(0, 6) {
	case 0:
		append_string(buf, "<!-->")
	case 1:
		append_string(buf, "<!--->")
	case 2:
		append_string(buf, "<!--<!--x--!>")
	case 3:
		append_string(buf, "<!x bogus>")
	case:
		append_string(buf, "<!--")
		n := rand.int_range(0, 32)
		for _ in 0 ..< n {
			switch rand.uint_range(0, 10) {
			case 0:
				append_byte(buf, '-')
			case 1:
				append_string(buf, "<!")
			case:
				append_byte(buf, byte(rand.uint_range(33, 126)))
			}
		}
		if rand.uint_range(0, 5) != 0 {
			append_string(buf, "-->")
		}
	}
}

emit_cdata :: proc(buf: ^[dynamic]byte) {
	// Only meaningful in foreign content; elsewhere it is a bogus comment.
	if rand.uint_range(0, 2) == 0 {
		append_string(buf, "<svg>")
	}
	append_string(buf, "<![CDATA[")
	n := rand.int_range(0, 32)
	for _ in 0 ..< n {
		switch rand.uint_range(0, 6) {
		case 0:
			append_byte(buf, ']')
		case:
			append_byte(buf, byte(rand.uint_range(32, 126)))
		}
	}
	if rand.uint_range(0, 4) != 0 {
		append_string(buf, "]]>")
	}
}

emit_pi :: proc(buf: ^[dynamic]byte) {
	if g_oracle_safe {
		emit_text(buf)
		return
	}
	switch rand.uint_range(0, 5) {
	case 0:
		append_string(buf, "<?")
	case 1:
		append_string(buf, "<?xml version='1.0'?>")
	case 2:
		append_string(buf, "<?pi data ? more?>")
	case 3:
		append_string(buf, "<?9bad>")
	case:
		append_string(buf, "<?target-name>")
	}
}

emit_entity :: proc(buf: ^[dynamic]byte) {
	append_byte(buf, '&')
	append_string(buf, ENTITIES[rand.uint_range(0, uint(len(ENTITIES)))])
	if rand.uint_range(0, 5) != 0 {
		append_byte(buf, ';')
	}
}

// emit_raw_text_element: the RCDATA/RAWTEXT/script data/PLAINTEXT states,
// including the script-data escape sequences and a mismatching end tag.
emit_raw_text_element :: proc(buf: ^[dynamic]byte) {
	switch rand.uint_range(0, 5) {
	case 0:
		append_string(buf, "<script><!--<script></script>x-->a</script>")
	case 1:
		append_string(buf, "<script>if (a < b && c) { d = '</scr'; }</SCRIPT >")
	case 2:
		append_string(buf, "<textarea>\n&amp;<b></textarea><title>&lt;x</title>")
	case 3:
		append_string(buf, "<style>a { content: '</sty'; }</style><xmp><b>x</xmp>")
	case 4:
		if rand.uint_range(0, 6) == 0 {
			append_string(buf, "<plaintext>everything after this is text</plaintext>")
		} else {
			append_string(buf, "<noframes><b>x</noframes><iframe><p>y</iframe>")
		}
	}
}

emit_malformed :: proc(buf: ^[dynamic]byte) {
	switch rand.uint_range(0, 9) {
	case 0:
		// Chrome drops U+0000 in the data state instead of handing it to the
		// tree builder, so NUL is not oracle-safe; plain-text-unsafe.dat
		// covers it in the corpus.
		for _ in 0 ..< rand.int_range(1, 4) {
			append_byte(buf, 'x' if g_oracle_safe else 0)
		}
	case 1:
		append_byte(buf, '<')
	case 2:
		append_string(buf, " & ")
	case 3:
		tag := pick_tag()
		append_byte(buf, '<')
		append_string(buf, tag)
		append_byte(buf, ' ')
		append_string(buf, ATTR_NAMES[rand.uint_range(0, uint(len(ATTR_NAMES)))])
		append_string(buf, "=\"")
		for _ in 0 ..< 256 {
			append_byte(buf, byte(rand.uint_range(97, 122)))
		}
		append_string(buf, "\">")
	case 4:
		append_string(buf, "</")
	case 5:
		append_byte(buf, '<')
		append_string(buf, "di")
		append_byte(buf, byte(rand.uint_range(1, 128)))
		append_byte(buf, '>')
	case 6:
		append_string(buf, "<a a=1 a=2 =x b c='d\"e' f=g<h>")
	case 7:
		append_string(buf, "<table><td>x<tr><b><table>y</b></table></table>")
	case 8:
		append_string(buf, "<a><b><i>x</a><p>y</b>z</i>")
	}
}

maybe_attrs :: proc(buf: ^[dynamic]byte) {
	count := rand.int_range(0, 4)
	for _ in 0 ..< count {
		append_byte(buf, ' ')
		append_string(buf, ATTR_NAMES[rand.uint_range(0, uint(len(ATTR_NAMES)))])
		switch rand.uint_range(0, 4) {
		case 0:
		case 1:
			append_byte(buf, '=')
			append_string(buf, ATTR_VALUES[rand.uint_range(0, uint(len(ATTR_VALUES)))])
		case 2:
			append_string(buf, "=\"")
			append_string(buf, ATTR_VALUES[rand.uint_range(0, uint(len(ATTR_VALUES)))])
			append_byte(buf, '"')
		case 3:
			append_string(buf, "='")
			append_string(buf, ATTR_VALUES[rand.uint_range(0, uint(len(ATTR_VALUES)))])
			if rand.uint_range(0, 4) != 0 {
				append_byte(buf, '\'')
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

append_string :: proc(buf: ^[dynamic]byte, s: string) {
	for i in 0 ..< len(s) {
		append(buf, s[i])
	}
}

append_byte :: proc(buf: ^[dynamic]byte, b: byte) {
	append(buf, b)
}

// fuzz_panic is installed as context.assertion_failure_proc. It fires on
// assert/panic/type-assertion failures anywhere in the call graph (including
// inside the parser and tokenizer). Bounds-check failures bypass it (they
// trap directly); for those, rely on the crash file.
fuzz_panic :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	fmt.eprintln("\n================ FUZZ CRASH ================")
	fmt.eprintf("kind:     %s\n", prefix)
	fmt.eprintf("message:  %s\n", message)
	fmt.eprintf("location: %s:%d\n", loc.file_path, loc.line)
	fmt.eprintf("iteration: %d  mode: %v %s\n", g_iteration, g_mode, g_detail)
	fmt.eprintf("seed:      0x%x\n", g_seed)
	fmt.eprintf("input length: %d bytes\n", len(g_input))
	fmt.eprintln("---- ASCII ----")
	fmt.eprintln(string(g_input[:]))
	fmt.eprintln("---- HEX ----")
	dump_hex(g_input[:])
	fmt.eprintln("===========================================")
	os.exit(1)
}

// write_crash_file writes the current input to CRASH_FILE so that an
// unrecoverable trap leaves the offending bytes on disk.
write_crash_file :: proc() {
	if err := os.write_entire_file(CRASH_FILE, g_input[:]); err != nil {
		fmt.eprintf("fuzz: warning: could not write %s: %v\n", CRASH_FILE, err)
	}
}

// dump_hex prints `data` as a hex+ASCII dump (16 bytes per line).
dump_hex :: proc(data: []byte) {
	if len(data) == 0 {
		fmt.eprintln("(empty input)")
		return
	}
	hex_part: [48]byte
	ascii: [16]byte
	for offset in 0 ..< len(data) {
		col := offset % 16
		b := data[offset]
		hex_part[col * 3 + 0] = hex_nibble(b >> 4)
		hex_part[col * 3 + 1] = hex_nibble(b & 0x0F)
		hex_part[col * 3 + 2] = ' '
		if b >= 32 && b < 127 {
			ascii[col] = b
		} else {
			ascii[col] = '.'
		}
		if col == 15 || offset == len(data) - 1 {
			last := col
			pad := 15 - last
			for i in 0 ..< pad {
				hex_part[(last + 1 + i) * 3 + 0] = ' '
				hex_part[(last + 1 + i) * 3 + 1] = ' '
				hex_part[(last + 1 + i) * 3 + 2] = ' '
			}
			fmt.eprintf("%08x  %s |%s|\n", offset - last, string(hex_part[:]), string(ascii[:last + 1]))
		}
	}
}

hex_nibble :: proc(b: byte) -> byte {
	if b < 10 {
		return b + '0'
	}
	return b - 10 + 'a'
}

// parse_u64 parses a non-negative decimal integer; ok=false on error.
parse_u64 :: proc(s: string) -> (val: u64, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	for c in s {
		if c < '0' || c > '9' {
			return 0, false
		}
		val = val * 10 + u64(c - '0')
	}
	return val, true
}
