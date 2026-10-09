package tokenizer

/*
	Parse error reporting (spec 13.2.2).

	The tokenizer records the errors its states raise in Tokenizer.errors when
	record_errors is set. The input stream preprocessing errors (spec
	13.2.3.5: surrogates, noncharacters, and controls in the input) belong to
	the characters themselves rather than to any state, so they are computed
	in one pass over the source and merged by position with the state
	machine's errors.

	Positions are byte offsets into the source; error_line_col converts them
	to the 1-based line and code-point column the html5lib corpora use.
*/

import "core:slice"
import "core:unicode/utf8"

// stream_errors appends the spec 13.2.3.5 input stream errors for `source`.
stream_errors :: proc(source: string, out: ^[dynamic]Parse_Error) {
	i := 0
	for i < len(source) {
		b := source[i]
		if b < 0x80 {
			// controls other than ASCII whitespace and U+0000
			if (b < 0x20 && b != 0x09 && b != 0x0A && b != 0x0C && b != 0x0D && b != 0) || b == 0x7F {
				append(out, Parse_Error{code = .Control_Character_In_Input_Stream, offset = u32(i)})
			}
			i += 1
			continue
		}
		r, n := utf8.decode_rune_in_string(source[i:])
		cp := u32(r)
		switch {
		case r == utf8.RUNE_ERROR && n == 1:
			// Malformed UTF-8 in a string input: the Encoding Standard decoder
			// would have replaced it; the tree it produces is the parser's
			// concern, not the tokenizer's. Skip.
		case cp >= 0xD800 && cp <= 0xDFFF:
			append(out, Parse_Error{code = .Surrogate_In_Input_Stream, offset = u32(i)})
		case is_noncharacter(cp):
			append(out, Parse_Error{code = .Noncharacter_In_Input_Stream, offset = u32(i)})
		case cp >= 0x80 && cp <= 0x9F:
			append(out, Parse_Error{code = .Control_Character_In_Input_Stream, offset = u32(i)})
		}
		i += max(n, 1)
	}
}

// all_errors returns the tokenizer's recorded errors merged with the input
// stream errors, ordered by position (stream errors first at equal
// positions). The caller owns the result.
all_errors :: proc(t: ^Tokenizer, allocator := context.allocator) -> []Parse_Error {
	merged := make([dynamic]Parse_Error, 0, len(t.errors) + 8, allocator)
	stream_errors(t.source, &merged)
	n_stream := len(merged)
	append(&merged, ..t.errors[:])
	// Both halves are already in position order; a stable sort keeps the
	// stream errors ahead of state errors at the same offset.
	if n_stream > 0 {
		slice.stable_sort_by(merged[:], proc(a, b: Parse_Error) -> bool {
			return a.offset < b.offset
		})
	}
	return merged[:]
}

// error_line_col converts a byte offset into the 1-based line and column
// that html5lib's error expectations use: columns count UTF-16 code units
// (a supplementary-plane character is two), and newlines are counted after
// CR/LF normalization (CRLF and a lone CR each count once).
error_line_col :: proc(source: string, offset: u32) -> (line: int, col: int) {
	line = 1
	col = 1
	i := 0
	end := min(int(offset), len(source))
	for i < end {
		b := source[i]
		switch {
		case b == '\n':
			line += 1
			col = 1
			i += 1
		case b == '\r':
			line += 1
			col = 1
			i += 1
			if i < len(source) && source[i] == '\n' && i < end {
				i += 1
			}
		case b < 0x80:
			col += 1
			i += 1
		case:
			_, n := utf8.decode_rune_in_string(source[i:])
			col += 2 if n == 4 else 1
			i += max(n, 1)
		}
	}
	return
}
