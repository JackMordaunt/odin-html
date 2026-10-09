package parser

/*
	The input byte stream (HTML §13.2.3) and the Encoding Standard.

	`sniff_encoding` is the encoding sniffing algorithm (§13.2.3.2): BOM,
	override, transport declaration, prescan of the first 1024 bytes,
	autodetection, default. `prescan` and `get_xml_encoding` are the two
	algorithms it delegates to; `extract_meta_encoding` is "extracting a
	character encoding from a meta element". `get_encoding` is the Encoding
	Standard's label lookup.

	`decode` turns bytes into UTF-8 per the Encoding Standard's decoders.
	The single-byte, UTF-8, UTF-16, replacement, and x-user-defined decoders
	live here; the legacy multi-byte decoders are in decode_multibyte.odin.
	Tables come from parser/encoding_tables.odin, generated from the vendored
	Encoding Standard data by scripts/gen_encoding_tables.py.
*/

import "core:strings"

// Confidence is the parser's confidence in the encoding in use (§13.2.3):
// tentative encodings may be changed by a <meta charset> found while
// parsing; certain ones may not; irrelevant means the input was already
// a string.
Confidence :: enum u8 {
	Irrelevant,
	Tentative,
	Certain,
}

// Sniff_Options are the out-of-band inputs to the encoding sniffing
// algorithm.
Sniff_Options :: struct {
	// spec: 13.2.3.2 step 2 — the user has overridden the encoding.
	override:        Maybe(Encoding),
	// spec: 13.2.3.2 step 4 — the transport layer's declaration (e.g. the
	// charset parameter of an HTTP Content-Type), as a label; ignored when
	// it is not a known encoding.
	transport_label: string,
	// spec: 13.2.3.2 step 8 — autodetection. When set, a byte stream that is
	// valid UTF-8 and contains a non-ASCII byte is taken as UTF-8
	// (tentative). The spec singles this out as effective for local files.
	autodetect_utf8: bool,
	// spec: 13.2.3.2 step 9 — the implementation-defined default. The spec's
	// suggested default for all locales it does not list is windows-1252.
	default_encoding: Maybe(Encoding),
}

// sniff_encoding: spec 13.2.3.2 "encoding sniffing algorithm".
sniff_encoding :: proc(input: []byte, opts: Sniff_Options) -> (Encoding, Confidence) {
	// step 1
	if enc, ok := bom_sniff(input); ok {
		return enc, .Certain
	}
	// step 2
	if enc, ok := opts.override.?; ok {
		return enc, .Certain
	}
	// step 4
	if opts.transport_label != "" {
		if enc, ok := get_encoding(opts.transport_label); ok {
			return enc, .Certain
		}
	}
	// step 5: prescan. The spec leaves the end condition to the UA and
	// recommends 1024 bytes only so a network stream is not stalled; with
	// the whole document in memory every byte is "available so far", so the
	// prescan runs over all of it (html5lib's corpus expects declarations
	// after long leading comments to be found).
	if enc, ok := prescan(input); ok {
		return enc, .Tentative
	}
	// step 8: autodetection
	if opts.autodetect_utf8 && is_valid_utf8(input) && !is_ascii(input) {
		return .UTF_8, .Tentative
	}
	// step 9
	if enc, ok := opts.default_encoding.?; ok {
		return enc, .Tentative
	}
	return .Windows_1252, .Tentative
}

// encoding_name returns the Encoding Standard's canonical name.
encoding_name :: proc(enc: Encoding) -> string {
	names := ENCODING_NAMES
	return names[enc]
}

// bom_sniff: Encoding Standard "BOM sniff".
bom_sniff :: proc(input: []byte) -> (Encoding, bool) {
	if len(input) >= 3 && input[0] == 0xEF && input[1] == 0xBB && input[2] == 0xBF {
		return .UTF_8, true
	}
	if len(input) >= 2 {
		if input[0] == 0xFE && input[1] == 0xFF {
			return .UTF_16BE, true
		}
		if input[0] == 0xFF && input[1] == 0xFE {
			return .UTF_16LE, true
		}
	}
	return .UTF_8, false
}

// bom_length returns the length of the BOM that bom_sniff matched.
bom_length :: proc(enc: Encoding) -> int {
	#partial switch enc {
	case .UTF_8:
		return 3
	case .UTF_16BE, .UTF_16LE:
		return 2
	}
	return 0
}

// get_encoding: Encoding Standard "get an encoding" — strip ASCII
// whitespace, ASCII-lowercase, look the label up.
get_encoding :: proc(label: string) -> (Encoding, bool) {
	s := label
	for len(s) > 0 && is_ascii_whitespace(s[0]) {
		s = s[1:]
	}
	for len(s) > 0 && is_ascii_whitespace(s[len(s) - 1]) {
		s = s[:len(s) - 1]
	}
	if len(s) == 0 || len(s) > 32 {
		return .UTF_8, false
	}
	buf: [32]byte
	for i in 0 ..< len(s) {
		c := s[i]
		if 'A' <= c && c <= 'Z' {
			c += 32
		}
		buf[i] = c
	}
	key := string(buf[:len(s)])
	table := ENCODING_LABELS
	lo, hi := 0, len(table)
	for lo < hi {
		mid := (lo + hi) / 2
		switch {
		case table[mid].label < key:
			lo = mid + 1
		case table[mid].label > key:
			hi = mid
		case:
			return table[mid].encoding, true
		}
	}
	return .UTF_8, false
}

// is_ascii_whitespace: the Encoding Standard's / Infra's ASCII whitespace.
is_ascii_whitespace :: #force_inline proc(c: byte) -> bool {
	switch c {
	case '\t', '\n', '\f', '\r', ' ':
		return true
	}
	return false
}

@(private = "file")
to_lower_byte :: #force_inline proc(c: byte) -> byte {
	if 'A' <= c && c <= 'Z' {
		return c + 0x20
	}
	return c
}

// ---------------------------------------------------------------------------
// Prescan (spec 13.2.3.2)
// ---------------------------------------------------------------------------

// Prescan walks `input` with a position pointer; running past the end
// aborts the prescan (spec: "runs out of bytes").
@(private = "file")
Prescan :: struct {
	input: []byte,
	pos:   int,
}

@(private = "file")
prescan_at :: #force_inline proc(p: ^Prescan, offset := 0) -> (b: byte, ok: bool) {
	i := p.pos + offset
	if i >= len(p.input) {
		return 0, false
	}
	return p.input[i], true
}

@(private = "file")
prescan_starts_with_ci :: proc(p: ^Prescan, s: string) -> bool {
	if p.pos + len(s) > len(p.input) {
		return false
	}
	for i in 0 ..< len(s) {
		if to_lower_byte(p.input[p.pos + i]) != s[i] {
			return false
		}
	}
	return true
}

@(private = "file")
is_prescan_space :: #force_inline proc(c: byte) -> bool {
	switch c {
	case 0x09, 0x0A, 0x0C, 0x0D, 0x20:
		return true
	}
	return false
}

// prescan: spec 13.2.3.2 "prescan a byte stream to determine its
// encoding". Returns ok=false when the prescan aborts and get an XML
// encoding fails too.
prescan :: proc(input: []byte) -> (Encoding, bool) {
	p := Prescan{input = input}
	if enc, ok := prescan_body(&p); ok {
		return enc, true
	}
	return get_xml_encoding(input)
}

@(private = "file")
prescan_body :: proc(p: ^Prescan) -> (Encoding, bool) {
	// step 2: UTF-16 XML declarations
	if len(p.input) >= 6 {
		b := p.input
		if b[0] == 0x3C && b[1] == 0 && b[2] == 0x3F && b[3] == 0 && b[4] == 0x78 && b[5] == 0 {
			return .UTF_16LE, true
		}
		if b[0] == 0 && b[1] == 0x3C && b[2] == 0 && b[3] == 0x3F && b[4] == 0 && b[5] == 0x78 {
			return .UTF_16BE, true
		}
	}
	// step 3: loop
	for {
		c, ok := prescan_at(p)
		if !ok {
			return .UTF_8, false
		}
		switch {
		case c == 0x3C && prescan_starts_with_ci(p, "<!--"):
			// advance to the first '>' preceded by "--", after the '<'
			p.pos += 2 // the "--" of "<!--" may serve as the two dashes
			for {
				d, ok2 := prescan_at(p)
				if !ok2 {
					return .UTF_8, false
				}
				if d == 0x3E && p.pos >= 2 && p.input[p.pos - 1] == 0x2D && p.input[p.pos - 2] == 0x2D {
					break
				}
				p.pos += 1
			}
		case c == 0x3C && prescan_starts_with_ci(p, "<meta") && prescan_meta_delimiter(p):
			p.pos += 5
			if enc, found, aborted := prescan_meta(p); aborted {
				return .UTF_8, false
			} else if found {
				return enc, true
			}
		case c == 0x3C && prescan_tag_start(p):
			// advance to the next whitespace or '>'
			for {
				d, ok2 := prescan_at(p)
				if !ok2 {
					return .UTF_8, false
				}
				if is_prescan_space(d) || d == 0x3E {
					break
				}
				p.pos += 1
			}
			// repeatedly get an attribute until none
			for {
				_, _, got, aborted := prescan_get_attribute(p)
				if aborted {
					return .UTF_8, false
				}
				if !got {
					break
				}
			}
		case c == 0x3C && (prescan_starts_with_ci(p, "<!") || prescan_starts_with_ci(p, "</") || prescan_starts_with_ci(p, "<?")):
			// advance to the first '>' after the '<'
			p.pos += 1
			for {
				d, ok2 := prescan_at(p)
				if !ok2 {
					return .UTF_8, false
				}
				if d == 0x3E {
					break
				}
				p.pos += 1
			}
		case:
			// "Any other byte: do nothing" — skip straight to the next '<'.
			rest := p.input[p.pos + 1:]
			next := index_byte(rest, 0x3C)
			if next < 0 {
				return .UTF_8, false
			}
			p.pos += next
		}
		// next byte
		p.pos += 1
	}
}

@(private = "file")
index_byte :: proc(s: []byte, c: byte) -> int {
	return strings.index_byte(string(s), c)
}

// prescan_meta_delimiter: the byte after "<meta" must be whitespace or '/'.
@(private = "file")
prescan_meta_delimiter :: proc(p: ^Prescan) -> bool {
	d, ok := prescan_at(p, 5)
	if !ok {
		return false
	}
	return is_prescan_space(d) || d == 0x2F
}

// prescan_tag_start: "<", optionally "/", then an ASCII letter.
@(private = "file")
prescan_tag_start :: proc(p: ^Prescan) -> bool {
	off := 1
	if d, ok := prescan_at(p, off); ok && d == 0x2F {
		off += 1
	}
	d, ok := prescan_at(p, off)
	if !ok {
		return false
	}
	return ('A' <= d && d <= 'Z') || ('a' <= d && d <= 'z')
}

// prescan_meta handles the "<meta" branch: attributes, pragma, charset.
// Returns found=true with the encoding, or aborted=true when the input ran
// out.
@(private = "file")
prescan_meta :: proc(p: ^Prescan) -> (enc: Encoding, found: bool, aborted: bool) {
	seen: [dynamic]string
	defer delete(seen)
	got_pragma := false
	need_pragma := -1 // null
	charset_set := false
	charset_ok := false
	charset: Encoding
	for {
		name, value, got, abort := prescan_get_attribute(p)
		if abort {
			return .UTF_8, false, true
		}
		if !got {
			break
		}
		dup := false
		for s in seen {
			if s == name {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		append(&seen, name)
		switch name {
		case "http-equiv":
			if value == "content-type" {
				got_pragma = true
			}
		case "content":
			if e, ok := extract_meta_encoding(value); ok && !charset_set {
				charset = e
				charset_ok = true
				charset_set = true
				need_pragma = 1
			}
		case "charset":
			e, ok := get_encoding(value)
			charset = e
			charset_ok = ok
			charset_set = true
			need_pragma = 0
		}
	}
	// processing
	if need_pragma < 0 {
		return .UTF_8, false, false
	}
	if need_pragma == 1 && !got_pragma {
		return .UTF_8, false, false
	}
	if !charset_ok {
		return .UTF_8, false, false
	}
	if charset == .UTF_16BE || charset == .UTF_16LE {
		charset = .UTF_8
	}
	if charset == .X_User_Defined {
		charset = .Windows_1252
	}
	return charset, true, false
}

// prescan_get_attribute: spec 13.2.3.2 "get an attribute". Names and values
// are lowercased ASCII; the returned strings slice the input for the name
// and a scratch buffer for the value only when quoting forces a copy — both
// are consumed immediately by the caller.
@(private = "file")
prescan_get_attribute :: proc(p: ^Prescan) -> (name: string, value: string, got: bool, aborted: bool) {
	// step 1: skip whitespace and '/'
	for {
		c, ok := prescan_at(p)
		if !ok {
			return "", "", false, true
		}
		if is_prescan_space(c) || c == 0x2F {
			p.pos += 1
			continue
		}
		break
	}
	// step 2
	if c, _ := prescan_at(p); c == 0x3E {
		return "", "", false, false
	}
	// steps 3–4: the name
	name_start := p.pos
	lower_name := false
	for {
		c, ok := prescan_at(p)
		if !ok {
			return "", "", false, true
		}
		if c == 0x3D && p.pos > name_start {
			name = prescan_lower(p.input[name_start:p.pos], lower_name)
			p.pos += 1
			return prescan_value(p, name)
		}
		if is_prescan_space(c) {
			name = prescan_lower(p.input[name_start:p.pos], lower_name)
			// spaces
			for {
				d, ok2 := prescan_at(p)
				if !ok2 {
					return "", "", false, true
				}
				if is_prescan_space(d) {
					p.pos += 1
					continue
				}
				break
			}
			if d, _ := prescan_at(p); d != 0x3D {
				return name, "", true, false
			}
			p.pos += 1
			return prescan_value(p, name)
		}
		if c == 0x2F || c == 0x3E {
			return prescan_lower(p.input[name_start:p.pos], lower_name), "", true, false
		}
		if 'A' <= c && c <= 'Z' {
			lower_name = true
		}
		p.pos += 1
	}
}

// prescan_lower lowercases a byte span when it has uppercase letters. The
// lowercased copy lives in a small ring of scratch buffers; two attributes
// (name and value) are the most alive at once.
@(private = "file")
prescan_scratch: [2][1024]byte
@(private = "file")
prescan_scratch_next: int

@(private = "file")
prescan_lower :: proc(span: []byte, needs_lower: bool) -> string {
	if !needs_lower {
		return string(span)
	}
	buf := &prescan_scratch[prescan_scratch_next]
	prescan_scratch_next = (prescan_scratch_next + 1) % len(prescan_scratch)
	n := min(len(span), len(buf))
	for i in 0 ..< n {
		buf[i] = to_lower_byte(span[i])
	}
	return string(buf[:n])
}

// prescan_value: the "value" steps of "get an attribute".
@(private = "file")
prescan_value :: proc(p: ^Prescan, name: string) -> (string, string, bool, bool) {
	for {
		c, ok := prescan_at(p)
		if !ok {
			return "", "", false, true
		}
		if is_prescan_space(c) {
			p.pos += 1
			continue
		}
		break
	}
	c, _ := prescan_at(p)
	switch {
	case c == 0x22 || c == 0x27:
		quote := c
		p.pos += 1
		start := p.pos
		lower := false
		for {
			d, ok := prescan_at(p)
			if !ok {
				return "", "", false, true
			}
			if d == quote {
				value := prescan_lower(p.input[start:p.pos], lower)
				p.pos += 1
				return name, value, true, false
			}
			if 'A' <= d && d <= 'Z' {
				lower = true
			}
			p.pos += 1
		}
	case c == 0x3E:
		return name, "", true, false
	}
	start := p.pos
	lower := 'A' <= c && c <= 'Z'
	p.pos += 1
	for {
		d, ok := prescan_at(p)
		if !ok {
			return "", "", false, true
		}
		if is_prescan_space(d) || d == 0x3E {
			return name, prescan_lower(p.input[start:p.pos], lower), true, false
		}
		if 'A' <= d && d <= 'Z' {
			lower = true
		}
		p.pos += 1
	}
}

// get_xml_encoding: spec 13.2.3.2 "get an XML encoding".
get_xml_encoding :: proc(input: []byte) -> (Encoding, bool) {
	if len(input) < 5 || string(input[:5]) != "<?xml" {
		return .UTF_8, false
	}
	end := -1
	for i in 0 ..< len(input) {
		if input[i] == 0x3E {
			end = i
			break
		}
	}
	if end < 0 {
		return .UTF_8, false
	}
	decl := input[:end]
	pos := -1
	for i in 0 ..< len(decl) {
		if i + 8 <= len(decl) && string(decl[i:i + 8]) == "encoding" {
			pos = i + 8
			break
		}
	}
	if pos < 0 {
		return .UTF_8, false
	}
	for pos < len(decl) && decl[pos] <= 0x20 {
		pos += 1
	}
	if pos >= len(decl) || decl[pos] != 0x3D {
		return .UTF_8, false
	}
	pos += 1
	for pos < len(decl) && decl[pos] <= 0x20 {
		pos += 1
	}
	if pos >= len(decl) {
		return .UTF_8, false
	}
	quote := decl[pos]
	if quote != 0x22 && quote != 0x27 {
		return .UTF_8, false
	}
	pos += 1
	close := -1
	for i in pos ..< len(decl) {
		if decl[i] == quote {
			close = i
			break
		}
	}
	if close < 0 {
		return .UTF_8, false
	}
	potential := decl[pos:close]
	for c in potential {
		if c <= 0x20 {
			return .UTF_8, false
		}
	}
	enc, ok := get_encoding(string(potential))
	if !ok {
		return .UTF_8, false
	}
	if enc == .UTF_16BE || enc == .UTF_16LE {
		enc = .UTF_8
	}
	return enc, true
}

// extract_meta_encoding: spec "algorithm for extracting a character encoding
// from a meta element", applied to a content attribute value.
extract_meta_encoding :: proc(s: string) -> (Encoding, bool) {
	pos := 0
	for {
		// loop: find "charset" (ASCII case-insensitive)
		found := -1
		for i := pos; i + 7 <= len(s); i += 1 {
			if to_lower_byte(s[i]) == 'c' &&
			   to_lower_byte(s[i + 1]) == 'h' &&
			   to_lower_byte(s[i + 2]) == 'a' &&
			   to_lower_byte(s[i + 3]) == 'r' &&
			   to_lower_byte(s[i + 4]) == 's' &&
			   to_lower_byte(s[i + 5]) == 'e' &&
			   to_lower_byte(s[i + 6]) == 't' {
				found = i
				break
			}
		}
		if found < 0 {
			return .UTF_8, false
		}
		pos = found + 7
		for pos < len(s) && is_ascii_whitespace(s[pos]) {
			pos += 1
		}
		if pos >= len(s) || s[pos] != '=' {
			continue
		}
		pos += 1
		for pos < len(s) && is_ascii_whitespace(s[pos]) {
			pos += 1
		}
		if pos >= len(s) {
			return .UTF_8, false
		}
		c := s[pos]
		if c == '"' || c == '\'' {
			rest := s[pos + 1:]
			for i in 0 ..< len(rest) {
				if rest[i] == c {
					return get_encoding(rest[:i])
				}
			}
			return .UTF_8, false
		}
		end := pos
		for end < len(s) && !is_ascii_whitespace(s[end]) && s[end] != ';' {
			end += 1
		}
		return get_encoding(s[pos:end])
	}
}

// ---------------------------------------------------------------------------
// Decoding (Encoding Standard)
// ---------------------------------------------------------------------------

// decode: Encoding Standard "decode" — a BOM in the input overrides
// `fallback` and is skipped; the rest is decoded to UTF-8. `owned` is true
// when the result is a fresh allocation the caller must delete; when the
// input is already valid UTF-8 (BOM aside) it is returned as-is.
decode :: proc(input: []byte, fallback: Encoding, allocator := context.allocator) -> (out: []byte, owned: bool) {
	enc := fallback
	bytes := input
	if bom, ok := bom_sniff(input); ok {
		enc = bom
		bytes = input[bom_length(bom):]
	}
	if enc == .UTF_8 && is_valid_utf8(bytes) {
		return bytes, false
	}
	buf := make([dynamic]byte, 0, len(bytes) + len(bytes) / 2 + 16, allocator)
	switch enc {
	case .UTF_8:
		decode_utf8(&buf, bytes)
	case .UTF_16BE:
		decode_utf16(&buf, bytes, true)
	case .UTF_16LE:
		decode_utf16(&buf, bytes, false)
	case .Replacement:
		// One U+FFFD for any non-empty input, then nothing.
		if len(bytes) > 0 {
			emit_utf8(&buf, 0xFFFD)
		}
	case .X_User_Defined:
		for b in bytes {
			if b < 0x80 {
				append(&buf, b)
			} else {
				emit_utf8(&buf, 0xF780 + rune(b) - 0x80)
			}
		}
	case .GBK, .Gb18030:
		decode_gb18030(&buf, bytes)
	case .Big5:
		decode_big5(&buf, bytes)
	case .EUC_JP:
		decode_euc_jp(&buf, bytes)
	case .ISO_2022_JP:
		decode_iso_2022_jp(&buf, bytes)
	case .Shift_JIS:
		decode_shift_jis(&buf, bytes)
	case .EUC_KR:
		decode_euc_kr(&buf, bytes)
	case .IBM866, .ISO_8859_2, .ISO_8859_3, .ISO_8859_4, .ISO_8859_5, .ISO_8859_6, .ISO_8859_7,
	     .ISO_8859_8, .ISO_8859_8_I, .ISO_8859_10, .ISO_8859_13, .ISO_8859_14, .ISO_8859_15,
	     .ISO_8859_16, .KOI8_R, .KOI8_U, .Macintosh, .Windows_874, .Windows_1250, .Windows_1251,
	     .Windows_1252, .Windows_1253, .Windows_1254, .Windows_1255, .Windows_1256, .Windows_1257,
	     .Windows_1258, .X_Mac_Cyrillic:
		decode_single_byte(&buf, bytes, single_byte_index(enc))
	}
	return buf[:], true
}

// emit_utf8 appends the UTF-8 encoding of a scalar value.
emit_utf8 :: proc(out: ^[dynamic]byte, cp: rune) {
	c := u32(cp)
	switch {
	case c < 0x80:
		append(out, byte(c))
	case c < 0x800:
		append(out, byte(0xC0 | c >> 6), byte(0x80 | c & 0x3F))
	case c < 0x10000:
		append(out, byte(0xE0 | c >> 12), byte(0x80 | (c >> 6) & 0x3F), byte(0x80 | c & 0x3F))
	case:
		append(
			out,
			byte(0xF0 | c >> 18),
			byte(0x80 | (c >> 12) & 0x3F),
			byte(0x80 | (c >> 6) & 0x3F),
			byte(0x80 | c & 0x3F),
		)
	}
}

// decode_single_byte: Encoding Standard "single-byte decoder".
decode_single_byte :: proc(out: ^[dynamic]byte, input: []byte, index: ^[128]u16) {
	for b in input {
		if b < 0x80 {
			append(out, b)
			continue
		}
		cp := index[b - 0x80]
		if cp == 0 {
			emit_utf8(out, 0xFFFD)
		} else {
			emit_utf8(out, rune(cp))
		}
	}
}

is_ascii :: proc(input: []byte) -> bool {
	for b in input {
		if b >= 0x80 {
			return false
		}
	}
	return true
}

// is_valid_utf8 reports whether `input` decodes without error under the
// Encoding Standard's UTF-8 decoder (no overlongs, surrogates, or values
// above U+10FFFF).
is_valid_utf8 :: proc(input: []byte) -> bool {
	i := 0
	n := len(input)
	for i < n {
		b := input[i]
		if b < 0x80 {
			i += 1
			continue
		}
		needed := 0
		lower, upper: byte = 0x80, 0xBF
		switch {
		case 0xC2 <= b && b <= 0xDF:
			needed = 1
		case 0xE0 <= b && b <= 0xEF:
			if b == 0xE0 {
				lower = 0xA0
			}
			if b == 0xED {
				upper = 0x9F
			}
			needed = 2
		case 0xF0 <= b && b <= 0xF4:
			if b == 0xF0 {
				lower = 0x90
			}
			if b == 0xF4 {
				upper = 0x8F
			}
			needed = 3
		case:
			return false
		}
		for k in 1 ..= needed {
			if i + k >= n {
				return false
			}
			c := input[i + k]
			if c < lower || c > upper {
				return false
			}
			lower, upper = 0x80, 0xBF
		}
		i += needed + 1
	}
	return true
}

// decode_utf8: Encoding Standard "UTF-8 decoder", replacing each maximal
// invalid subpart with U+FFFD.
decode_utf8 :: proc(out: ^[dynamic]byte, input: []byte) {
	cp: u32
	needed, seen := 0, 0
	lower, upper: byte = 0x80, 0xBF
	i := 0
	for i <= len(input) {
		if i == len(input) {
			if needed != 0 {
				emit_utf8(out, 0xFFFD)
			}
			break
		}
		b := input[i]
		if needed == 0 {
			switch {
			case b <= 0x7F:
				append(out, b)
			case 0xC2 <= b && b <= 0xDF:
				needed = 1
				cp = u32(b & 0x1F)
			case 0xE0 <= b && b <= 0xEF:
				if b == 0xE0 {
					lower = 0xA0
				}
				if b == 0xED {
					upper = 0x9F
				}
				needed = 2
				cp = u32(b & 0xF)
			case 0xF0 <= b && b <= 0xF4:
				if b == 0xF0 {
					lower = 0x90
				}
				if b == 0xF4 {
					upper = 0x8F
				}
				needed = 3
				cp = u32(b & 0x7)
			case:
				emit_utf8(out, 0xFFFD)
			}
			i += 1
			continue
		}
		if b < lower || b > upper {
			// error: reset and reprocess this byte
			cp, needed, seen = 0, 0, 0
			lower, upper = 0x80, 0xBF
			emit_utf8(out, 0xFFFD)
			continue
		}
		lower, upper = 0x80, 0xBF
		cp = cp << 6 | u32(b & 0x3F)
		seen += 1
		i += 1
		if seen == needed {
			emit_utf8(out, rune(cp))
			cp, needed, seen = 0, 0, 0
		}
	}
}

// decode_utf16: Encoding Standard "shared UTF-16 decoder".
decode_utf16 :: proc(out: ^[dynamic]byte, input: []byte, big_endian: bool) {
	lead: u32 = 0
	has_lead := false
	i := 0
	for i + 1 < len(input) {
		unit: u32
		if big_endian {
			unit = u32(input[i]) << 8 | u32(input[i + 1])
		} else {
			unit = u32(input[i + 1]) << 8 | u32(input[i])
		}
		i += 2
		if has_lead {
			has_lead = false
			if 0xDC00 <= unit && unit <= 0xDFFF {
				emit_utf8(out, rune(0x10000 + ((lead - 0xD800) << 10) + (unit - 0xDC00)))
				continue
			}
			// error: emit U+FFFD and reprocess this unit
			emit_utf8(out, 0xFFFD)
			i -= 2
			continue
		}
		switch {
		case 0xD800 <= unit && unit <= 0xDBFF:
			lead = unit
			has_lead = true
		case 0xDC00 <= unit && unit <= 0xDFFF:
			emit_utf8(out, 0xFFFD)
		case:
			emit_utf8(out, rune(unit))
		}
	}
	// EOF: a pending lead surrogate or a trailing odd byte is an error.
	if has_lead || i < len(input) {
		emit_utf8(out, 0xFFFD)
	}
}
