package parser

import "core:testing"

// encoding_test.odin — behavior tests for the input byte stream (spec
// 13.2.3) and the Encoding Standard decoders. The html5lib encoding corpus
// covers the prescan in bulk; scripts/encoding_oracle.py covers the decoders
// against an independent transcription. These pin the seams between them:
// label lookup, the sniffing algorithm's precedence, decode's BOM handling,
// and the change-the-encoding re-parse.

@(test)
test_get_encoding_labels :: proc(t: ^testing.T) {
	enc, ok := get_encoding("  UTF8 ")
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.UTF_8)
	enc, ok = get_encoding("latin1")
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.Windows_1252)
	enc, ok = get_encoding("Shift_JIS")
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.Shift_JIS)
	enc, ok = get_encoding("cp1251")
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.Windows_1251)
	_, ok = get_encoding("utf-32")
	testing.expect(t, !ok)
	_, ok = get_encoding("")
	testing.expect(t, !ok)
}

@(test)
test_sniff_precedence :: proc(t: ^testing.T) {
	// spec 13.2.3.2: BOM beats everything, including a transport label.
	bom := []byte{0xFF, 0xFE, '<', 0, 'p', 0, '>', 0}
	enc, conf := sniff_encoding(bom, Sniff_Options{transport_label = "koi8-r"})
	testing.expect_value(t, enc, Encoding.UTF_16LE)
	testing.expect_value(t, conf, Confidence.Certain)

	// A transport declaration beats the prescan and is certain.
	page := transmute([]byte)string(`<meta charset="iso-8859-2"><p>x`)
	enc, conf = sniff_encoding(page, Sniff_Options{transport_label = "windows-1251"})
	testing.expect_value(t, enc, Encoding.Windows_1251)
	testing.expect_value(t, conf, Confidence.Certain)

	// The prescan result is tentative.
	enc, conf = sniff_encoding(page, Sniff_Options{})
	testing.expect_value(t, enc, Encoding.ISO_8859_2)
	testing.expect_value(t, conf, Confidence.Tentative)

	// No declaration: the default, tentative.
	plain := transmute([]byte)string(`<p>hello`)
	enc, conf = sniff_encoding(plain, Sniff_Options{})
	testing.expect_value(t, enc, Encoding.Windows_1252)
	testing.expect_value(t, conf, Confidence.Tentative)
	enc, _ = sniff_encoding(plain, Sniff_Options{default_encoding = Encoding.Shift_JIS})
	testing.expect_value(t, enc, Encoding.Shift_JIS)

	// Autodetection: undeclared valid UTF-8 with non-ASCII bytes.
	utf8 := transmute([]byte)string("<p>café")
	enc, conf = sniff_encoding(utf8, Sniff_Options{autodetect_utf8 = true})
	testing.expect_value(t, enc, Encoding.UTF_8)
	testing.expect_value(t, conf, Confidence.Tentative)
	enc, _ = sniff_encoding(utf8, Sniff_Options{})
	testing.expect_value(t, enc, Encoding.Windows_1252)
}

@(test)
test_prescan_meta_rules :: proc(t: ^testing.T) {
	// spec: a UTF-16 label in <meta> means UTF-8; x-user-defined means
	// windows-1252; a content attribute needs the Content-Type pragma.
	enc, ok := prescan(transmute([]byte)string(`<meta charset=utf-16>`))
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.UTF_8)
	enc, ok = prescan(transmute([]byte)string(`<meta charset="x-user-defined">`))
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.Windows_1252)
	_, ok = prescan(transmute([]byte)string(`<meta content="text/html; charset=koi8-r">`))
	testing.expect(t, !ok)
	enc, ok = prescan(transmute([]byte)string(`<meta content="text/html; charset=koi8-r" http-equiv=Content-Type>`))
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.KOI8_R)
	// Inside a comment it does not count.
	_, ok = prescan(transmute([]byte)string(`<!-- <meta charset=koi8-r> --><p>`))
	testing.expect(t, !ok)
	// An XML declaration is the fallback when the prescan runs out.
	enc, ok = prescan(transmute([]byte)string(`<?xml version="1.0" encoding="ISO-8859-5"?>`))
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.ISO_8859_5)
}

@(test)
test_extract_meta_encoding :: proc(t: ^testing.T) {
	enc, ok := extract_meta_encoding("text/html; charset = 'EUC-KR' ; x=y")
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.EUC_KR)
	enc, ok = extract_meta_encoding("text/html;CHARSET=big5;")
	testing.expect(t, ok)
	testing.expect_value(t, enc, Encoding.Big5)
	_, ok = extract_meta_encoding("text/html; charset = \"unterminated")
	testing.expect(t, !ok)
	_, ok = extract_meta_encoding("charsets are fun")
	testing.expect(t, !ok)
}

@(test)
test_decode_bom_and_passthrough :: proc(t: ^testing.T) {
	// Valid UTF-8 without a BOM is returned as-is, no copy.
	src := transmute([]byte)string("héllo")
	out, owned := decode(src, .UTF_8)
	testing.expect(t, !owned)
	testing.expect_value(t, string(out), "héllo")

	// A BOM overrides the fallback and is skipped.
	bom := []byte{0xEF, 0xBB, 0xBF, 'a'}
	out, owned = decode(bom, .Windows_1251)
	testing.expect_value(t, string(out), "a")
	if owned do delete(out)

	// windows-1251 through the generated table.
	ru := []byte{0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2}
	out, owned = decode(ru, .Windows_1251)
	testing.expect_value(t, string(out), "Привет")
	if owned do delete(out)

	// Malformed UTF-8 becomes U+FFFD per maximal subpart.
	bad := []byte{'a', 0xE2, 0x82, 'b'}
	out, owned = decode(bad, .UTF_8)
	testing.expect_value(t, string(out), "a�b")
	if owned do delete(out)
}

@(test)
test_parse_bytes_changes_encoding :: proc(t: ^testing.T) {
	// The declaration sits past the prescan (inside a >1 KB comment is
	// still scanned, so hide it behind a byte the prescan cannot cross: a
	// second document-level <meta> found only by the tree builder).
	// Here the prescan finds nothing, the default windows-1252 is
	// tentative, and the tree builder's <meta charset> restarts the parse
	// (spec 13.2.3.4), so the text decodes as windows-1251.
	prefix := "<!DOCTYPE html><title>t</title>"
	body := []byte{'<', 'p', '>', 0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2}
	meta := "<meta http-equiv=\"content-type\" content=\"text/html; charset=windows-1251\">"
	src: [dynamic]byte
	defer delete(src)
	append(&src, prefix)
	append(&src, ..body)
	append(&src, meta)

	doc := parse_bytes(src[:])
	defer document_delete(&doc)
	testing.expect_value(t, doc.encoding, Encoding.Windows_1251)
	p, ok := first_named(&doc, "p")
	testing.expect(t, ok)
	testing.expect_value(t, node_text(&doc, node_first_child(&doc, p)), "Привет")

	// The same declaration agreeing with the sniffed encoding only raises
	// the confidence; no re-parse.
	agree := transmute([]byte)string(`<meta charset="windows-1252"><meta charset="windows-1252"><p>x`)
	doc2 := parse_bytes(agree)
	defer document_delete(&doc2)
	testing.expect_value(t, doc2.encoding, Encoding.Windows_1252)
}

// first_named returns the first element named `name` in document order.
@(private = "file")
first_named :: proc(doc: ^Document, name: string) -> (Node_Ref, bool) {
	for i in 0 ..< len(doc.nodes) {
		if doc.nodes[i].kind == .Element && node_name(doc, i) == name {
			return i, true
		}
	}
	return -1, false
}
