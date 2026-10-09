package parser

/*
	The Encoding Standard's legacy multi-byte decoders: gb18030 (which GBK
	shares), Big5, EUC-JP, ISO-2022-JP, Shift_JIS, and EUC-KR.

	Each is a direct transcription of the standard's decoder algorithm. The
	standard's "prepend byte to stream" is expressed by moving the input
	index back so the byte is processed again in the reset state; "return
	error" emits U+FFFD.

	Indexes live in ENCODING_INDEXES (parser/encoding_indexes.bin, generated
	from the vendored indexes.json) as little-endian u32, 0xFFFFFFFF for an
	unmapped pointer.
*/

// index_lookup: Encoding Standard "index code point" for a pointer.
@(private = "file")
index_lookup :: proc(span: Index_Span, pointer: int) -> (rune, bool) {
	if pointer < 0 || pointer >= span.length {
		return 0, false
	}
	i := (span.offset + pointer) * 4
	v := u32(ENCODING_INDEXES[i]) | u32(ENCODING_INDEXES[i + 1]) << 8 |
		u32(ENCODING_INDEXES[i + 2]) << 16 | u32(ENCODING_INDEXES[i + 3]) << 24
	if v == 0xFFFFFFFF {
		return 0, false
	}
	return rune(v), true
}

// gb18030_ranges_code_point: Encoding Standard "index gb18030 ranges code
// point".
@(private = "file")
gb18030_ranges_code_point :: proc(pointer: int) -> (rune, bool) {
	if (pointer > 39419 && pointer < 189000) || pointer > 1237575 {
		return 0, false
	}
	if pointer == 7457 {
		return 0xE7C7, true
	}
	// The last range whose pointer is <= the given pointer.
	span := SPAN_GB18030_RANGES
	offset, cp := -1, -1
	for k in 0 ..< span.length {
		i := (span.offset + k * 2) * 4
		p := int(u32(ENCODING_INDEXES[i]) | u32(ENCODING_INDEXES[i + 1]) << 8 | u32(ENCODING_INDEXES[i + 2]) << 16 | u32(ENCODING_INDEXES[i + 3]) << 24)
		if p > pointer {
			break
		}
		c := int(u32(ENCODING_INDEXES[i + 4]) | u32(ENCODING_INDEXES[i + 5]) << 8 | u32(ENCODING_INDEXES[i + 6]) << 16 | u32(ENCODING_INDEXES[i + 7]) << 24)
		offset, cp = p, c
	}
	if offset < 0 {
		return 0, false
	}
	return rune(cp + pointer - offset), true
}

@(private = "file")
is_ascii_byte :: #force_inline proc(b: byte) -> bool {
	return b <= 0x7F
}

// decode_gb18030: Encoding Standard "gb18030 decoder" (GBK's decoder is the
// same algorithm).
decode_gb18030 :: proc(out: ^[dynamic]byte, input: []byte) {
	first, second, third: byte
	i := 0
	for i <= len(input) {
		if i == len(input) {
			if first != 0 || second != 0 || third != 0 {
				emit_utf8(out, 0xFFFD)
			}
			break
		}
		b := input[i]
		if third != 0 {
			if b < 0x30 || b > 0x39 {
				// prepend second, third, and byte: reprocess from `second`
				first, second, third = 0, 0, 0
				emit_utf8(out, 0xFFFD)
				i -= 2
				continue
			}
			pointer := (int(first) - 0x81) * (10 * 126 * 10) + (int(second) - 0x30) * (10 * 126) +
				(int(third) - 0x81) * 10 + int(b) - 0x30
			first, second, third = 0, 0, 0
			if cp, ok := gb18030_ranges_code_point(pointer); ok {
				emit_utf8(out, cp)
			} else {
				emit_utf8(out, 0xFFFD)
			}
			i += 1
			continue
		}
		if second != 0 {
			if 0x81 <= b && b <= 0xFE {
				third = b
				i += 1
				continue
			}
			// prepend second and byte
			first, second = 0, 0
			emit_utf8(out, 0xFFFD)
			i -= 1
			continue
		}
		if first != 0 {
			if 0x30 <= b && b <= 0x39 {
				second = b
				i += 1
				continue
			}
			lead := int(first)
			first = 0
			offset := 0x41
			if b < 0x7F {
				offset = 0x40
			}
			if (0x40 <= b && b <= 0x7E) || (0x80 <= b && b <= 0xFE) {
				pointer := (lead - 0x81) * 190 + (int(b) - offset)
				if cp, ok := index_lookup(SPAN_GB18030, pointer); ok {
					emit_utf8(out, cp)
					i += 1
					continue
				}
			}
			emit_utf8(out, 0xFFFD)
			if !is_ascii_byte(b) {
				i += 1
			}
			continue
		}
		switch {
		case is_ascii_byte(b):
			append(out, b)
		case b == 0x80:
			emit_utf8(out, 0x20AC)
		case 0x81 <= b && b <= 0xFE:
			first = b
		case:
			emit_utf8(out, 0xFFFD)
		}
		i += 1
	}
}

// decode_big5: Encoding Standard "Big5 decoder".
decode_big5 :: proc(out: ^[dynamic]byte, input: []byte) {
	lead: byte
	i := 0
	for i <= len(input) {
		if i == len(input) {
			if lead != 0 {
				emit_utf8(out, 0xFFFD)
			}
			break
		}
		b := input[i]
		if lead != 0 {
			l := int(lead)
			lead = 0
			offset := 0x62
			if b < 0x7F {
				offset = 0x40
			}
			if (0x40 <= b && b <= 0x7E) || (0xA1 <= b && b <= 0xFE) {
				pointer := (l - 0x81) * 157 + (int(b) - offset)
				switch pointer {
				case 1133:
					emit_utf8(out, 0x00CA)
					emit_utf8(out, 0x0304)
					i += 1
					continue
				case 1135:
					emit_utf8(out, 0x00CA)
					emit_utf8(out, 0x030C)
					i += 1
					continue
				case 1164:
					emit_utf8(out, 0x00EA)
					emit_utf8(out, 0x0304)
					i += 1
					continue
				case 1166:
					emit_utf8(out, 0x00EA)
					emit_utf8(out, 0x030C)
					i += 1
					continue
				}
				if cp, ok := index_lookup(SPAN_BIG5, pointer); ok {
					emit_utf8(out, cp)
					i += 1
					continue
				}
			}
			emit_utf8(out, 0xFFFD)
			if !is_ascii_byte(b) {
				i += 1
			}
			continue
		}
		switch {
		case is_ascii_byte(b):
			append(out, b)
		case 0x81 <= b && b <= 0xFE:
			lead = b
		case:
			emit_utf8(out, 0xFFFD)
		}
		i += 1
	}
}

// decode_euc_kr: Encoding Standard "EUC-KR decoder".
decode_euc_kr :: proc(out: ^[dynamic]byte, input: []byte) {
	lead: byte
	i := 0
	for i <= len(input) {
		if i == len(input) {
			if lead != 0 {
				emit_utf8(out, 0xFFFD)
			}
			break
		}
		b := input[i]
		if lead != 0 {
			l := int(lead)
			lead = 0
			if 0x41 <= b && b <= 0xFE {
				pointer := (l - 0x81) * 190 + (int(b) - 0x41)
				if cp, ok := index_lookup(SPAN_EUC_KR, pointer); ok {
					emit_utf8(out, cp)
					i += 1
					continue
				}
			}
			emit_utf8(out, 0xFFFD)
			if !is_ascii_byte(b) {
				i += 1
			}
			continue
		}
		switch {
		case is_ascii_byte(b):
			append(out, b)
		case 0x81 <= b && b <= 0xFE:
			lead = b
		case:
			emit_utf8(out, 0xFFFD)
		}
		i += 1
	}
}

// decode_euc_jp: Encoding Standard "EUC-JP decoder".
decode_euc_jp :: proc(out: ^[dynamic]byte, input: []byte) {
	jis0212 := false
	lead: byte
	i := 0
	for i <= len(input) {
		if i == len(input) {
			if lead != 0 {
				emit_utf8(out, 0xFFFD)
			}
			break
		}
		b := input[i]
		if lead == 0x8E && 0xA1 <= b && b <= 0xDF {
			lead = 0
			emit_utf8(out, 0xFF61 - 0xA1 + rune(b))
			i += 1
			continue
		}
		if lead == 0x8F && 0xA1 <= b && b <= 0xFE {
			jis0212 = true
			lead = b
			i += 1
			continue
		}
		if lead != 0 {
			l := int(lead)
			lead = 0
			found := false
			if 0xA1 <= l && l <= 0xFE && 0xA1 <= b && b <= 0xFE {
				pointer := (l - 0xA1) * 94 + (int(b) - 0xA1)
				span := SPAN_JIS0208
				if jis0212 {
					span = SPAN_JIS0212
				}
				if cp, ok := index_lookup(span, pointer); ok {
					emit_utf8(out, cp)
					found = true
				}
			}
			jis0212 = false
			if found {
				i += 1
				continue
			}
			emit_utf8(out, 0xFFFD)
			if !is_ascii_byte(b) {
				i += 1
			}
			continue
		}
		switch {
		case is_ascii_byte(b):
			append(out, b)
		case b == 0x8E || b == 0x8F || (0xA1 <= b && b <= 0xFE):
			lead = b
		case:
			emit_utf8(out, 0xFFFD)
		}
		i += 1
	}
}

// decode_shift_jis: Encoding Standard "Shift_JIS decoder".
decode_shift_jis :: proc(out: ^[dynamic]byte, input: []byte) {
	lead: byte
	i := 0
	for i <= len(input) {
		if i == len(input) {
			if lead != 0 {
				emit_utf8(out, 0xFFFD)
			}
			break
		}
		b := input[i]
		if lead != 0 {
			l := int(lead)
			lead = 0
			offset := 0x41
			if b < 0x7F {
				offset = 0x40
			}
			lead_offset := 0xC1
			if l < 0xA0 {
				lead_offset = 0x81
			}
			if (0x40 <= b && b <= 0x7E) || (0x80 <= b && b <= 0xFC) {
				pointer := (l - lead_offset) * 188 + (int(b) - offset)
				if 8836 <= pointer && pointer <= 10715 {
					emit_utf8(out, 0xE000 - 8836 + rune(pointer))
					i += 1
					continue
				}
				if cp, ok := index_lookup(SPAN_JIS0208, pointer); ok {
					emit_utf8(out, cp)
					i += 1
					continue
				}
			}
			emit_utf8(out, 0xFFFD)
			if !is_ascii_byte(b) {
				i += 1
			}
			continue
		}
		switch {
		case is_ascii_byte(b) || b == 0x80:
			emit_utf8(out, rune(b))
		case 0xA1 <= b && b <= 0xDF:
			emit_utf8(out, 0xFF61 - 0xA1 + rune(b))
		case (0x81 <= b && b <= 0x9F) || (0xE0 <= b && b <= 0xFC):
			lead = b
		case:
			emit_utf8(out, 0xFFFD)
		}
		i += 1
	}
}

// ISO-2022-JP decoder states.
@(private = "file")
Iso2022_State :: enum u8 {
	ASCII,
	Roman,
	Katakana,
	Lead_Byte,
	Trail_Byte,
	Escape_Start,
	Escape,
}

// decode_iso_2022_jp: Encoding Standard "ISO-2022-JP decoder".
decode_iso_2022_jp :: proc(out: ^[dynamic]byte, input: []byte) {
	state := Iso2022_State.ASCII
	output_state := Iso2022_State.ASCII
	lead: byte
	output_flag := false
	i := 0
	for i <= len(input) {
		eof := i == len(input)
		b: byte
		if !eof {
			b = input[i]
		}
		switch state {
		case .ASCII:
			switch {
			case eof:
				return
			case b == 0x1B:
				state = .Escape_Start
			case b <= 0x7F && b != 0x0E && b != 0x0F:
				output_flag = false
				append(out, b)
			case:
				output_flag = false
				emit_utf8(out, 0xFFFD)
			}
			i += 1
		case .Roman:
			switch {
			case eof:
				return
			case b == 0x1B:
				state = .Escape_Start
			case b == 0x5C:
				output_flag = false
				emit_utf8(out, 0x00A5)
			case b == 0x7E:
				output_flag = false
				emit_utf8(out, 0x203E)
			case b <= 0x7F && b != 0x0E && b != 0x0F:
				output_flag = false
				append(out, b)
			case:
				output_flag = false
				emit_utf8(out, 0xFFFD)
			}
			i += 1
		case .Katakana:
			switch {
			case eof:
				return
			case b == 0x1B:
				state = .Escape_Start
			case 0x21 <= b && b <= 0x5F:
				output_flag = false
				emit_utf8(out, 0xFF61 - 0x21 + rune(b))
			case:
				output_flag = false
				emit_utf8(out, 0xFFFD)
			}
			i += 1
		case .Lead_Byte:
			switch {
			case eof:
				return
			case b == 0x1B:
				state = .Escape_Start
			case 0x21 <= b && b <= 0x7E:
				output_flag = false
				lead = b
				state = .Trail_Byte
			case:
				output_flag = false
				emit_utf8(out, 0xFFFD)
			}
			i += 1
		case .Trail_Byte:
			switch {
			case eof:
				state = .Lead_Byte
				emit_utf8(out, 0xFFFD)
				return
			case b == 0x1B:
				state = .Escape_Start
				emit_utf8(out, 0xFFFD)
			case 0x21 <= b && b <= 0x7E:
				state = .Lead_Byte
				pointer := (int(lead) - 0x21) * 94 + int(b) - 0x21
				if cp, ok := index_lookup(SPAN_JIS0208, pointer); ok {
					emit_utf8(out, cp)
				} else {
					emit_utf8(out, 0xFFFD)
				}
			case:
				state = .Lead_Byte
				emit_utf8(out, 0xFFFD)
			}
			i += 1
		case .Escape_Start:
			if !eof && (b == 0x24 || b == 0x28) {
				lead = b
				state = .Escape
				i += 1
				continue
			}
			// prepend byte (or EOF): reprocess in the output state
			output_flag = false
			state = output_state
			emit_utf8(out, 0xFFFD)
		case .Escape:
			l := lead
			lead = 0
			next := Iso2022_State.ASCII
			matched := false
			if !eof {
				if l == 0x28 {
					switch b {
					case 0x42:
						next, matched = .ASCII, true
					case 0x4A:
						next, matched = .Roman, true
					case 0x49:
						next, matched = .Katakana, true
					}
				} else if l == 0x24 && (b == 0x40 || b == 0x42) {
					next, matched = .Lead_Byte, true
				}
			}
			if matched {
				state, output_state = next, next
				if output_flag {
					emit_utf8(out, 0xFFFD)
				}
				output_flag = true
				i += 1
				continue
			}
			// prepend lead and byte (or EOF): reprocess `lead`, the byte
			// before i, in the output state.
			output_flag = false
			state = output_state
			emit_utf8(out, 0xFFFD)
			i -= 1
		}
	}
}
