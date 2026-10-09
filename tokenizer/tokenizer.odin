package tokenizer

// State mirrors the HTML5 tokenization state machine. All states are
// declared up front so the dispatch loop can switch over them even
// before they are implemented; unimplemented states fall through to the
// default case and report EOF. Only `Data` is implemented in this phase.
State :: enum u16 {
	Data,
	// Tag states
	Tag_Open,
	End_Tag_Open,
	Tag_Name,
	Before_Attribute_Name,
	Attribute_Name,
	After_Attribute_Name,
	Before_Attribute_Value,
	Attribute_Value_Double_Quoted,
	Attribute_Value_Single_Quoted,
	Attribute_Value_Unquoted,
	After_Attribute_Value_Quoted,
	Self_Closing_Start_Tag,
	// Comment states
	Markup_Declaration_Open,
	Bogus_Comment,
	Comment_Start,
	Comment_Start_Dash,
	Comment,
	Comment_Less_Than_Sign,
	Comment_Less_Than_Sign_Bang,
	Comment_Less_Than_Sign_Bang_Dash,
	Comment_Less_Than_Sign_Bang_Dash_Dash,
	Comment_End_Dash,
	Comment_End,
	Comment_End_Bang,
	// Doctype states
	DOCTYPE,
	Before_DOCTYPE_Name,
	DOCTYPE_Name,
	After_DOCTYPE_Name,
	Bogus_DOCTYPE,
	After_DOCTYPE_Public_Keyword,
	Before_DOCTYPE_Public_Identifier,
	DOCTYPE_Public_Identifier_Double_Quoted,
	DOCTYPE_Public_Identifier_Single_Quoted,
	After_DOCTYPE_Public_Identifier,
	Between_DOCTYPE_Public_And_System_Identifiers,
	After_DOCTYPE_System_Keyword,
	Before_DOCTYPE_System_Identifier,
	DOCTYPE_System_Identifier_Double_Quoted,
	DOCTYPE_System_Identifier_Single_Quoted,
	After_DOCTYPE_System_Identifier,
	// Raw text states
	RCDATA,
	Raw_Text,
	PLAINTEXT,
	RCDATA_Less_Than_Sign,
	RCDATA_End_Tag_Open,
	RCDATA_End_Tag_Name,
	Raw_Text_Less_Than_Sign,
	Raw_Text_End_Tag_Open,
	Raw_Text_End_Tag_Name,
	// Script data states
	Script_Data,
	Script_Data_Less_Than_Sign,
	Script_Data_End_Tag_Open,
	Script_Data_End_Tag_Name,
	Script_Data_Escape_Start,
	Script_Data_Escape_Start_Dash,
	Script_Data_Escaped,
	Script_Data_Escaped_Dash,
	Script_Data_Escaped_Dash_Dash,
	Script_Data_Escaped_Less_Than_Sign,
	Script_Data_Double_Escape_Start,
	Script_Data_Double_Escaped,
	Script_Data_Double_Escaped_Dash,
	Script_Data_Double_Escaped_Dash_Dash,
	Script_Data_Double_Escaped_Less_Than_Sign,
	Script_Data_Double_Escape_End,
	// Character reference states
	Character_Reference,
	Named_Character_Reference,
	Ambiguous_Ampersand,
	Numeric_Character_Reference,
	Decimal_Character_Reference,
	Hexadecimal_Character_Reference_Start,
	Hexadecimal_Character_Reference,
	Numeric_Character_Reference_End,
	// CDATA states
	CDATA_Section,
	CDATA_Section_Bracket,
	CDATA_Section_End,
	// Processing instruction states
	Processing_Instruction_Open,
	Processing_Instruction_Target,
	After_Processing_Instruction_Target,
	Processing_Instruction_Data,
	Processing_Instruction_Questionable,
}

// Tokenizer is the stateful HTML5 tokenizer. Dynamic buffers are owned
// by the tokenizer; slices handed out in Token structs reference either
// `source` (zero-copy) or `char_buf` (decoded-entity buffer).
Tokenizer :: struct {
	source:           string,
	cursor:           u32,
	state:            State,
	// Tag construction (reused across tokens):
	tag_name:         [dynamic]byte,
	// Attribute construction. A name or value that appears verbatim in the
	// source is tracked as a source span and never copied; only a part that
	// the spec rewrites (lowercasing, NUL replacement, entity decoding, CR
	// normalization) falls back to `attr_buf`. Parts of the current tag share
	// one buffer so the views handed out in Token.attrs stay valid for the
	// whole tag.
	attr_buf:         [dynamic]byte,
	attr_parts:       [dynamic]Attr_Parts,
	cur_name:         Part,
	cur_value:        Part,
	attrs:            [dynamic]Attribute, // resolved views, rebuilt per tag
	self_closing:     bool,
	is_end_tag:       bool,
	// Character run accumulation (zero-copy slice or decoded buffer):
	char_start:       u32, // start of current literal run in source
	char_buf:         [dynamic]byte, // decoded-entity buffer (empty when unused)
	char_owned:       bool, // text is from char_buf, not a source slice
	// Comment construction (accumulated comment data):
	comment_data:     [dynamic]byte,
	// Raw-text end-tag matching. `last_start_tag` is the name of the last
	// start tag emitted; an end tag in RCDATA/RAWTEXT/script data is
	// "appropriate" only when it matches it (spec 13.2.5 "appropriate end
	// tag token").
	pending_end_tag:  [dynamic]byte,
	last_start_tag:   [dynamic]byte,
	// Processing instruction target (data accumulates in comment_data):
	pi_target:        [dynamic]byte,
	// spec: 13.2.5.42 — `<![CDATA[` is a CDATA section only when the tree
	// builder's adjusted current node is a foreign element; the tree builder
	// keeps this current. Standalone, it is a bogus comment.
	cdata_allowed:    bool,
	// Doctype construction:
	doctype_name:     [dynamic]byte,
	public_id:        [dynamic]byte,
	system_id:        [dynamic]byte,
	has_public_id:    bool, // identifier present (possibly empty) vs missing
	has_system_id:    bool,
	force_quirks:     bool,
	// The spec makes the tree builder switch the tokenizer into RCDATA /
	// RAWTEXT / script data / PLAINTEXT when it inserts the element
	// (13.2.6.4.4 "in head", 13.2.6.4.7 "in body"). A standalone tokenizer
	// has no tree builder, so by default it switches itself by tag name; a
	// tree builder sets this flag and assigns `state` after each start tag.
	tree_builder_sets_state: bool,
	// spec: 13.2.9 "Coercing an HTML DOM into an infoset" — when set,
	// character data, attribute values, and comments are rewritten so an XML
	// tool chain accepts them: U+000C becomes a space, other non-XML
	// characters become U+FFFD, "--" in a comment becomes "- -", and a
	// comment ending in "-" gets a trailing space. Off by default; the
	// section is optional ("may") and only tokenizer output changes.
	coerce_to_xml:    bool,
	xml_buf:          [dynamic]byte, // coerced copies when coerce_to_xml rewrites
	// spec: 13.2.2 — parse errors. Recorded only when record_errors is set;
	// the hot path pays one predictable branch at each error site.
	record_errors:    bool,
	errors:           [dynamic]Parse_Error,
	// last_pos is the offset of the byte consume() last returned, i.e. the
	// spec's "current input character"; error positions are taken from it.
	last_pos:         u32,
	// token_start is the offset of the '<' that began the current tag.
	token_start:      u32,
	// True when script-data end-tag matching was entered from the escaped
	// less-than-sign state (so a failed match returns to Script_Data_Escaped
	// rather than Script_Data).
	escaped_end_tag:  bool,
	// Character-reference decoding: the state to resume in after an entity
	// is decoded (Data, RCDATA, or an attribute-value state), and the
	// numeric codepoint accumulated by the decimal/hex reference states.
	return_state:     State,
	entity_codepoint: u32,
	// Emitted token awaiting re-delivery to the caller of next():
	pending:          ^Token,
}

// tokenizer_delete frees all dynamic arrays owned by the Tokenizer.
// Call after parsing is complete. Does NOT free source (borrowed) or
// tokens already emitted. Tokens own nothing, so any token still held by
// the caller dangles once the tokenizer is deleted or advanced.
tokenizer_delete :: proc(t: ^Tokenizer) {
	delete(t.tag_name)
	delete(t.attr_buf)
	delete(t.attr_parts)
	delete(t.attrs)
	delete(t.char_buf)
	delete(t.comment_data)
	delete(t.pending_end_tag)
	delete(t.last_start_tag)
	delete(t.doctype_name)
	delete(t.pi_target)
	delete(t.xml_buf)
	delete(t.errors)
	delete(t.public_id)
	delete(t.system_id)
}

// next is the main entry point. It runs the state machine until a token
// is emitted, then returns it. When the input is exhausted it returns
// (Token{}, false).
//
// Each state proc returns:
//   - tok:           the emitted token (valid when has_token is true)
//   - has_token:     whether a token was emitted this call
//   - continue_loop: whether to keep running the state machine
//
// A state that emits a token returns (tok, true, _); the loop delivers it
// immediately. A state that only transitions returns ({}, false, true). At
// EOF a state returns ({}, false, false) so the loop reports end-of-input.
next :: proc(t: ^Tokenizer) -> (tok: Token, ok: bool) {
	for {
		emitted: Token
		has_token: bool
		continue_loop: bool

		#partial switch t.state {
		case .Data:
			emitted, has_token, continue_loop = state_data(t)
		case .Tag_Open:
			emitted, has_token, continue_loop = state_tag_open(t)
		case .End_Tag_Open:
			emitted, has_token, continue_loop = state_end_tag_open(t)
		case .Tag_Name:
			emitted, has_token, continue_loop = state_tag_name(t)
		case .Before_Attribute_Name:
			emitted, has_token, continue_loop = state_before_attribute_name(t)
		case .Attribute_Name:
			emitted, has_token, continue_loop = state_attribute_name(t)
		case .After_Attribute_Name:
			emitted, has_token, continue_loop = state_after_attribute_name(t)
		case .Before_Attribute_Value:
			emitted, has_token, continue_loop = state_before_attribute_value(t)
		case .Attribute_Value_Double_Quoted:
			emitted, has_token, continue_loop = state_attribute_value_double_quoted(t)
		case .Attribute_Value_Single_Quoted:
			emitted, has_token, continue_loop = state_attribute_value_single_quoted(t)
		case .Attribute_Value_Unquoted:
			emitted, has_token, continue_loop = state_attribute_value_unquoted(t)
		case .After_Attribute_Value_Quoted:
			emitted, has_token, continue_loop = state_after_attribute_value_quoted(t)
		case .Self_Closing_Start_Tag:
			emitted, has_token, continue_loop = state_self_closing_start_tag(t)
		case .Markup_Declaration_Open:
			emitted, has_token, continue_loop = state_markup_declaration_open(t)
		case .Bogus_Comment:
			emitted, has_token, continue_loop = state_bogus_comment(t)
		case .Comment_Start:
			emitted, has_token, continue_loop = state_comment_start(t)
		case .Comment_Start_Dash:
			emitted, has_token, continue_loop = state_comment_start_dash(t)
		case .Comment:
			emitted, has_token, continue_loop = state_comment(t)
		case .Comment_Less_Than_Sign:
			emitted, has_token, continue_loop = state_comment_less_than_sign(t)
		case .Comment_Less_Than_Sign_Bang:
			emitted, has_token, continue_loop = state_comment_less_than_sign_bang(t)
		case .Comment_Less_Than_Sign_Bang_Dash:
			emitted, has_token, continue_loop = state_comment_less_than_sign_bang_dash(t)
		case .Comment_Less_Than_Sign_Bang_Dash_Dash:
			emitted, has_token, continue_loop = state_comment_less_than_sign_bang_dash_dash(t)
		case .Comment_End_Dash:
			emitted, has_token, continue_loop = state_comment_end_dash(t)
		case .Comment_End:
			emitted, has_token, continue_loop = state_comment_end(t)
		case .Comment_End_Bang:
			emitted, has_token, continue_loop = state_comment_end_bang(t)
		case .DOCTYPE:
			emitted, has_token, continue_loop = state_doctype(t)
		case .Before_DOCTYPE_Name:
			emitted, has_token, continue_loop = state_before_doctype_name(t)
		case .DOCTYPE_Name:
			emitted, has_token, continue_loop = state_doctype_name(t)
		case .After_DOCTYPE_Name:
			emitted, has_token, continue_loop = state_after_doctype_name(t)
		case .Bogus_DOCTYPE:
			emitted, has_token, continue_loop = state_bogus_doctype(t)
		case .After_DOCTYPE_Public_Keyword:
			emitted, has_token, continue_loop = state_after_doctype_public_keyword(t)
		case .Before_DOCTYPE_Public_Identifier:
			emitted, has_token, continue_loop = state_before_doctype_public_identifier(t)
		case .DOCTYPE_Public_Identifier_Double_Quoted:
			emitted, has_token, continue_loop = state_doctype_public_identifier_double_quoted(t)
		case .DOCTYPE_Public_Identifier_Single_Quoted:
			emitted, has_token, continue_loop = state_doctype_public_identifier_single_quoted(t)
		case .After_DOCTYPE_Public_Identifier:
			emitted, has_token, continue_loop = state_after_doctype_public_identifier(t)
		case .Between_DOCTYPE_Public_And_System_Identifiers:
			emitted, has_token, continue_loop =
				state_between_doctype_public_and_system_identifiers(t)
		case .After_DOCTYPE_System_Keyword:
			emitted, has_token, continue_loop = state_after_doctype_system_keyword(t)
		case .Before_DOCTYPE_System_Identifier:
			emitted, has_token, continue_loop = state_before_doctype_system_identifier(t)
		case .DOCTYPE_System_Identifier_Double_Quoted:
			emitted, has_token, continue_loop = state_doctype_system_identifier_double_quoted(t)
		case .DOCTYPE_System_Identifier_Single_Quoted:
			emitted, has_token, continue_loop = state_doctype_system_identifier_single_quoted(t)
		case .After_DOCTYPE_System_Identifier:
			emitted, has_token, continue_loop = state_after_doctype_system_identifier(t)
		case .RCDATA:
			emitted, has_token, continue_loop = state_rcdata(t)
		case .Raw_Text:
			emitted, has_token, continue_loop = state_raw_text(t)
		case .PLAINTEXT:
			emitted, has_token, continue_loop = state_plaintext(t)
		case .RCDATA_Less_Than_Sign:
			emitted, has_token, continue_loop = state_rcdata_less_than_sign(t)
		case .RCDATA_End_Tag_Open:
			emitted, has_token, continue_loop = state_rcdata_end_tag_open(t)
		case .RCDATA_End_Tag_Name:
			emitted, has_token, continue_loop = state_rcdata_end_tag_name(t)
		case .Raw_Text_Less_Than_Sign:
			emitted, has_token, continue_loop = state_raw_text_less_than_sign(t)
		case .Raw_Text_End_Tag_Open:
			emitted, has_token, continue_loop = state_raw_text_end_tag_open(t)
		case .Raw_Text_End_Tag_Name:
			emitted, has_token, continue_loop = state_raw_text_end_tag_name(t)
		case .Script_Data:
			emitted, has_token, continue_loop = state_script_data(t)
		case .Script_Data_Less_Than_Sign:
			emitted, has_token, continue_loop = state_script_data_less_than_sign(t)
		case .Script_Data_End_Tag_Open:
			emitted, has_token, continue_loop = state_script_data_end_tag_open(t)
		case .Script_Data_End_Tag_Name:
			emitted, has_token, continue_loop = state_script_data_end_tag_name(t)
		case .Script_Data_Escape_Start:
			emitted, has_token, continue_loop = state_script_data_escape_start(t)
		case .Script_Data_Escape_Start_Dash:
			emitted, has_token, continue_loop = state_script_data_escape_start_dash(t)
		case .Script_Data_Escaped:
			emitted, has_token, continue_loop = state_script_data_escaped(t)
		case .Script_Data_Escaped_Dash:
			emitted, has_token, continue_loop = state_script_data_escaped_dash(t)
		case .Script_Data_Escaped_Dash_Dash:
			emitted, has_token, continue_loop = state_script_data_escaped_dash_dash(t)
		case .Script_Data_Escaped_Less_Than_Sign:
			emitted, has_token, continue_loop = state_script_data_escaped_less_than_sign(t)
		case .Script_Data_Double_Escape_Start:
			emitted, has_token, continue_loop = state_script_data_double_escape_start(t)
		case .Script_Data_Double_Escaped:
			emitted, has_token, continue_loop = state_script_data_double_escaped(t)
		case .Script_Data_Double_Escaped_Dash:
			emitted, has_token, continue_loop = state_script_data_double_escaped_dash(t)
		case .Script_Data_Double_Escaped_Dash_Dash:
			emitted, has_token, continue_loop = state_script_data_double_escaped_dash_dash(t)
		case .Script_Data_Double_Escaped_Less_Than_Sign:
			emitted, has_token, continue_loop = state_script_data_double_escaped_less_than_sign(t)
		case .Script_Data_Double_Escape_End:
			emitted, has_token, continue_loop = state_script_data_double_escape_end(t)
		case .Character_Reference:
			emitted, has_token, continue_loop = state_character_reference(t)
		case .Named_Character_Reference:
			emitted, has_token, continue_loop = state_named_character_reference(t)
		case .Ambiguous_Ampersand:
			emitted, has_token, continue_loop = state_ambiguous_ampersand(t)
		case .Numeric_Character_Reference:
			emitted, has_token, continue_loop = state_numeric_character_reference(t)
		case .Decimal_Character_Reference:
			emitted, has_token, continue_loop = state_decimal_character_reference(t)
		case .Hexadecimal_Character_Reference_Start:
			emitted, has_token, continue_loop = state_hexadecimal_character_reference_start(t)
		case .Hexadecimal_Character_Reference:
			emitted, has_token, continue_loop = state_hexadecimal_character_reference(t)
		case .Numeric_Character_Reference_End:
			emitted, has_token, continue_loop = state_numeric_character_reference_end(t)
		case .CDATA_Section:
			emitted, has_token, continue_loop = state_cdata_section(t)
		case .CDATA_Section_Bracket:
			emitted, has_token, continue_loop = state_cdata_section_bracket(t)
		case .CDATA_Section_End:
			emitted, has_token, continue_loop = state_cdata_section_end(t)
		case .Processing_Instruction_Open:
			emitted, has_token, continue_loop = state_processing_instruction_open(t)
		case .Processing_Instruction_Target:
			emitted, has_token, continue_loop = state_processing_instruction_target(t)
		case .After_Processing_Instruction_Target:
			emitted, has_token, continue_loop = state_after_processing_instruction_target(t)
		case .Processing_Instruction_Data:
			emitted, has_token, continue_loop = state_processing_instruction_data(t)
		case .Processing_Instruction_Questionable:
			emitted, has_token, continue_loop = state_processing_instruction_questionable(t)
		}

		if has_token do return emitted, true
		if !continue_loop do return {}, false
	}
}

// Stop tables mark the bytes that a run-scanning state cannot consume
// blindly: everything else is copied straight through. One table lookup per
// byte replaces the per-byte trip through next()'s state dispatch, which was
// the tokenizer's dominant cost.
//
// A byte is a stop byte when it terminates the run, needs rewriting
// (uppercase, NUL), starts a character reference, or is a CR (which
// normalizes to LF and so cannot be part of a verbatim source span).
@(private = "file")
STOP_DATA := #partial [256]bool{'<' = true, '&' = true, 0 = true, '\r' = true}

@(private = "file")
STOP_TAG_NAME := stop_table_with_upper(
	#partial [256]bool {
		' ' = true,
		'\t' = true,
		'\n' = true,
		'\f' = true,
		'\r' = true,
		'/' = true,
		'>' = true,
		0 = true,
	},
)

@(private = "file")
STOP_ATTR_NAME := stop_table_with_upper(
	#partial [256]bool {
		' ' = true,
		'\t' = true,
		'\n' = true,
		'\f' = true,
		'\r' = true,
		'/' = true,
		'=' = true,
		'>' = true,
		0 = true,
		'"' = true, // unexpected-character-in-attribute-name
		'\'' = true,
		'<' = true,
	},
)

@(private = "file")
STOP_ATTR_VALUE_DOUBLE := #partial [256]bool {
	'"' = true,
	'&' = true,
	0 = true,
	'\r' = true,
}

@(private = "file")
STOP_ATTR_VALUE_SINGLE := #partial [256]bool {
	'\'' = true,
	'&' = true,
	0 = true,
	'\r' = true,
}

@(private = "file")
STOP_ATTR_VALUE_UNQUOTED := #partial [256]bool {
	' ' = true,
	'\t' = true,
	'\n' = true,
	'\f' = true,
	'\r' = true,
	'&' = true,
	'>' = true,
	0 = true,
	'"' = true, // unexpected-character-in-unquoted-attribute-value
	'\'' = true,
	'<' = true,
	'=' = true,
	'`' = true,
}

// stop_table_with_upper marks A-Z as stop bytes: those need lowercasing, so
// they cannot be taken as part of a verbatim run.
@(private = "file")
stop_table_with_upper :: proc "contextless" (table: [256]bool) -> [256]bool {
	out := table
	for c in 'A' ..= 'Z' {
		out[c] = true
	}
	return out
}

// scan_run returns the length of the run of non-stop bytes at the cursor.
@(private = "file")
scan_run :: proc(t: ^Tokenizer, stop: ^[256]bool) -> u32 {
	i := t.cursor
	n := u32(len(t.source))
	for i < n && !stop[t.source[i]] {
		i += 1
	}
	return i - t.cursor
}

// Part is one half of an attribute (its name or its value) under
// construction. While the accepted bytes match the source verbatim it is
// just the span [src, src+n) of `source`; the first rewritten byte copies
// what has accumulated into `attr_buf` and the part becomes [off, off+len)
// of that buffer instead.
Part :: struct {
	src:      u32,
	n:        u32,
	off:      u32,
	len:      u32,
	buffered: bool,
}

// part_push accepts byte `b` for a part. The byte is free when it is exactly
// the source byte just consumed and follows the part contiguously; otherwise
// the part switches to the buffer.
@(private = "file")
part_push :: proc(t: ^Tokenizer, p: ^Part, b: byte) {
	if !p.buffered {
		pos := t.cursor - 1
		if p.n == 0 {
			p.src = pos
		}
		if p.src + p.n == pos && t.source[pos] == b {
			p.n += 1
			return
		}
		// Rewritten (lowercased, NUL-replaced, entity-decoded) or
		// non-contiguous (a collapsed CRLF): move to the buffer.
		p.off = u32(len(t.attr_buf))
		p.len = p.n
		if p.n > 0 {
			append(&t.attr_buf, t.source[p.src:p.src + p.n])
		}
		p.buffered = true
	}
	append(&t.attr_buf, b)
	p.len += 1
}

// part_push_run accepts `n` verbatim source bytes at the cursor in one go.
// The cursor is advanced past them.
@(private = "file")
part_push_run :: proc(t: ^Tokenizer, p: ^Part, n: u32) {
	if n == 0 {
		return
	}
	src := t.cursor
	t.cursor += n
	if !p.buffered {
		if p.n == 0 {
			p.src = src
			p.n = n
			return
		}
		if p.src + p.n == src {
			p.n += n
			return
		}
		// Non-contiguous: materialize what we have first.
		p.off = u32(len(t.attr_buf))
		p.len = p.n
		append(&t.attr_buf, t.source[p.src:p.src + p.n])
		p.buffered = true
	}
	append(&t.attr_buf, t.source[src:src + n])
	p.len += n
}

// part_is_empty reports whether a part has accepted no bytes at all.
@(private = "file")
part_is_empty :: #force_inline proc(p: Part) -> bool {
	return !p.buffered && p.n == 0
}

// part_string resolves a part to a string. Buffer-backed parts are only
// valid until the next tag begins; source-backed parts are valid as long as
// the source is.
@(private = "file")
part_string :: proc(t: ^Tokenizer, p: Part) -> string {
	if p.buffered {
		return string(t.attr_buf[p.off:][:p.len])
	}
	if p.n == 0 {
		return ""
	}
	return t.source[p.src:][:p.n]
}

// Attr_Parts is a finalized attribute: the name and value parts as they
// stood when the attribute closed.
Attr_Parts :: struct {
	name:  Part,
	value: Part,
}

// ---------------------------------------------------------------------------
// Byte helpers
// ---------------------------------------------------------------------------

// peek_byte returns the byte at cursor+offset without advancing.
peek_byte :: proc(t: ^Tokenizer, offset: u32 = 0) -> (b: byte, ok: bool) {
	pos := t.cursor + offset
	if pos >= u32(len(t.source)) {
		return 0, false
	}
	return t.source[pos], true
}

// consume advances the cursor by one and returns the consumed byte.
// CR/LF normalization is applied here: a '\r' is reported as '\n', and
// a '\r' immediately followed by '\n' consumes both as a single '\n'.
consume :: proc(t: ^Tokenizer) -> (b: byte, ok: bool) {
	if t.cursor >= u32(len(t.source)) {
		return 0, false
	}

	t.last_pos = t.cursor
	b = t.source[t.cursor]
	t.cursor += 1

	// CR/LF normalization: CRLF and lone CR both normalize to LF.
	if b == '\r' {
		b = '\n'
		// Skip a following LF so CRLF collapses to a single LF.
		if t.cursor < u32(len(t.source)) && t.source[t.cursor] == '\n' {
			t.cursor += 1
		}
	}

	return b, true
}

// reconsume puts the current input character back so the next state
// consumes it again (spec: "reconsume in the X state"). It rewinds to the
// position consume() recorded rather than one byte, because a CRLF pair
// was consumed as a single LF.
@(private = "file")
reconsume :: #force_inline proc(t: ^Tokenizer) {
	t.cursor = t.last_pos
}

// perr records a parse error (spec 13.2.2) at the current input character.
@(private = "file")
perr :: #force_inline proc(t: ^Tokenizer, code: Error_Code) {
	if t.record_errors {
		append(&t.errors, Parse_Error{code = code, offset = t.last_pos})
	}
}

// perr_at records a parse error at an explicit byte offset.
@(private = "file")
perr_at :: #force_inline proc(t: ^Tokenizer, code: Error_Code, offset: u32) {
	if t.record_errors {
		append(&t.errors, Parse_Error{code = code, offset = offset})
	}
}

// perr_eof records an error detected at end of input.
@(private = "file")
perr_eof :: #force_inline proc(t: ^Tokenizer, code: Error_Code) {
	perr_at(t, code, u32(len(t.source)))
}

// peek returns up to n bytes at the current cursor as a string without
// advancing. If fewer than n bytes remain, the returned string is
// correspondingly shorter (possibly empty).
peek :: proc(t: ^Tokenizer, n: u32 = 1) -> string {
	start := t.cursor
	end := t.cursor + n
	if end > u32(len(t.source)) {
		end = u32(len(t.source))
	}
	if start >= end {
		return ""
	}
	return t.source[start:end]
}

// skip_whitespace advances the cursor past any run of ASCII whitespace
// bytes (space, tab, LF, FF, CR). CR/LF normalization is not applied
// here; callers that care about normalized newlines should consume()
// individually.
skip_whitespace :: proc(t: ^Tokenizer) {
	for {
		b, has := peek_byte(t)
		if !has {
			return
		}
		switch b {
		case ' ', '\t', '\n', '\f', '\r':
			t.cursor += 1
		case:
			return
		}
	}
}

// ---------------------------------------------------------------------------
// Data state
// ---------------------------------------------------------------------------

// state_data implements the "Data" state: accumulate a run of literal
// characters (as a zero-copy slice of source) and, on '<', flush that
// run as a Character token. In Phase 0 the tag sub-machine is not yet
// implemented, so a '<' that begins a tag is emitted as a literal
// Character instead of transitioning to Tag_Open; Phase 1a will replace
// that branch with the real Tag_Open dispatch.
//
// Returns (tok, has_token, continue_loop) per the next() contract.
state_data :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		// Consume the whole run of ordinary text at once. When the run is
		// owned (entities were decoded earlier) it has to be copied; the
		// zero-copy case just moves the cursor.
		if run := scan_run(t, &STOP_DATA); run > 0 {
			if t.char_owned {
				append(&t.char_buf, t.source[t.cursor:t.cursor + run])
			}
			t.cursor += run
		}
		b, has := peek_byte(t)
		if !has {
			// EOF: flush any pending character run first.
			if flushed, ok := flush_character(t); ok {
				// Deliver the run now; the next call will hit EOF again.
				return flushed, true, true
			}
			// Nothing to flush: signal end-of-input.
			return {}, false, false
		}

		if b == '<' {
			if flushed, ok := flush_character(t); ok {
				// Emit the preceding text run first; stay in Data so the
				// next call re-evaluates the '<'.
				return flushed, true, true
			}
			// Consume '<' and enter the tag sub-machine.
			t.token_start = t.cursor
			t.cursor += 1
			t.char_start = t.cursor
			t.state = .Tag_Open
			return {}, false, true
		}

		if b == '&' {
			// Character reference: consume '&', decode in the
			// Character_Reference sub-machine, then return to Data.
			enter_character_reference(t, .Data)
			return {}, false, true
		}

		if b == 0 {
			// spec: 13.2.5.1 — unexpected-null-character parse error; the
			// NUL is emitted as-is (the tree builder decides its fate).
			perr_at(t, .Unexpected_Null_Character, t.cursor)
			t.cursor += 1
			if t.char_owned {
				append(&t.char_buf, 0)
			}
			continue
		}

		// '\r': consume() rewrites CR (and CRLF) to LF, but a zero-copy run
		// cannot represent the rewritten byte, so switch to owned mode and
		// append the normalized LF directly.
		char_owned_begin(t)
		consumed, _ := consume(t)
		append(&t.char_buf, consumed)
	}
}

// flush_character emits any accumulated Character run as a token and
// resets the run. Returns the token and true if a run was produced.
//
// The token's `text` is either a slice of `source` (the common, zero-copy
// case) or the contents of `char_buf` (when entities were decoded into it).
@(private = "file")
flush_character :: proc(t: ^Tokenizer) -> (tok: Token, ok: bool) {
	if t.char_owned {
		if len(t.char_buf) == 0 {
			// Nothing accumulated (e.g. an empty raw-text element): leave
			// owned mode so the next run is a zero-copy source slice again.
			t.char_owned = false
			t.char_start = t.cursor
			return {}, false
		}
		// Borrowed view of char_buf. The buffer is cleared when the next
		// run switches to owned mode (char_owned_begin), not here, so the
		// view stays valid until the caller's next call to next().
		tok = Token {
				kind = .Character,
				text = string(t.char_buf[:]),
			}
		t.char_owned = false
		t.char_start = t.cursor
		coerce_token_text(t, &tok)
		return tok, true
	}

	if t.cursor <= t.char_start {
		return {}, false
	}
	tok = Token {
			kind           = .Character,
			text           = t.source[t.char_start:t.cursor],
			text_is_source = true,
		}
	t.char_start = t.cursor
	coerce_token_text(t, &tok)
	return tok, true
}

// coerce_token_text applies the spec 13.2.9 character rules to a character
// token's text when coerce_to_xml is set.
@(private = "file")
coerce_token_text :: proc(t: ^Tokenizer, tok: ^Token) {
	if !t.coerce_to_xml {
		return
	}
	if coerced, changed := coerce_xml_chars(&t.xml_buf, tok.text); changed {
		tok.text = coerced
		tok.text_is_source = false
	}
}

// coerce_xml_chars rewrites `s` per spec 13.2.9: U+000C → U+0020; other
// non-XML characters (C0 controls other than TAB/LF/CR, U+FFFE, U+FFFF) →
// U+FFFD. Returns the input unchanged when nothing needs rewriting.
@(private = "file")
coerce_xml_chars :: proc(buf: ^[dynamic]byte, s: string) -> (out: string, changed: bool) {
	needs := false
	for i in 0 ..< len(s) {
		c := s[i]
		if (c < 0x20 && c != '\t' && c != '\n' && c != '\r') ||
		   (c == 0xEF && i + 2 < len(s) && s[i + 1] == 0xBF && (s[i + 2] == 0xBE || s[i + 2] == 0xBF)) {
			needs = true
			break
		}
	}
	if !needs {
		return s, false
	}
	clear(buf)
	i := 0
	for i < len(s) {
		c := s[i]
		switch {
		case c == 0x0C:
			append(buf, ' ')
		case c < 0x20 && c != '\t' && c != '\n' && c != '\r':
			append(buf, "\xEF\xBF\xBD")
		case c == 0xEF && i + 2 < len(s) && s[i + 1] == 0xBF && (s[i + 2] == 0xBE || s[i + 2] == 0xBF):
			append(buf, "\xEF\xBF\xBD")
			i += 2
		case:
			append(buf, c)
		}
		i += 1
	}
	return string(buf[:]), true
}

// ---------------------------------------------------------------------------
// Character-reference (entity) decoding helpers
// ---------------------------------------------------------------------------
//
// When the tokenizer sees `&` in Data, RCDATA, or an attribute-value state,
// it consumes the `&` and enters the Character_Reference sub-machine. The
// sub-machine decodes a named or numeric entity and appends the result to
// the appropriate buffer:
//
//   - Data/RCDATA: the decoded text is appended to `char_buf` (the run is
//     switched to "owned" mode first, so the preceding literal text and the
//     decoded entity coalesce into a single Character token).
//   - Attribute-value states: the decoded text is appended to `attr_value`.
//
// `return_state` records which state to resume in after decoding.

// is_ascii_alphanumeric reports whether b is an ASCII letter or digit.
// Entity names are alphanumeric (e.g. `amp`, `frac12`).
@(private = "file")
is_ascii_alphanumeric :: proc(b: byte) -> bool {
	return is_ascii_letter(b) || (b >= '0' && b <= '9')
}

// is_attr_return_state reports whether a return state is one of the
// attribute-value states (where decoded text goes to `attr_value` rather
// than `char_buf`).
@(private = "file")
is_attr_return_state :: proc(rs: State) -> bool {
	return(
		rs == .Attribute_Value_Double_Quoted ||
		rs == .Attribute_Value_Single_Quoted ||
		rs == .Attribute_Value_Unquoted \
	)
}

// enter_character_reference consumes the `&` that begins a character
// reference, records the state to resume in, and transitions to
// Character_Reference. For Data/RCDATA it first switches the pending
// literal run to "owned" mode (copying it into `char_buf`) so that decoded
// entity text coalesces with the surrounding literal text into a single
// Character token. For attribute-value states it leaves `char_buf` alone
// (decoded text is appended to `attr_value` instead).
@(private = "file")
enter_character_reference :: proc(t: ^Tokenizer, return_state: State) {
	if !is_attr_return_state(return_state) {
		// Data/RCDATA: capture the pending literal run (which excludes the
		// '&' itself, since it has not been consumed yet) into `char_buf`.
		// char_start is re-anchored below, after the '&' is consumed.
		char_owned_begin(t)
	}
	// Consume the '&'.
	t.cursor += 1
	if !is_attr_return_state(return_state) {
		// The literal run resumes after the '&'.
		t.char_start = t.cursor
	}
	t.return_state = return_state
	t.state = .Character_Reference
}

// char_owned_begin switches the pending character run from a zero-copy
// source slice to the owned char_buf, copying whatever literal text has
// accumulated so far. Clearing happens here rather than at flush time so an
// already-emitted Character token keeps pointing at valid bytes.
@(private = "file")
char_owned_begin :: proc(t: ^Tokenizer) {
	if t.char_owned {
		return
	}
	clear(&t.char_buf)
	if t.cursor > t.char_start {
		append(&t.char_buf, t.source[t.char_start:t.cursor])
	}
	t.char_owned = true
	t.char_start = t.cursor
}

// append_char_ref appends a literal string (a decoded named entity, a
// literal '&', or a literal "&#"/"&#x" fallback) to the buffer appropriate
// for the current return state.
@(private = "file")
append_char_ref :: proc(t: ^Tokenizer, s: string) {
	if is_attr_return_state(t.return_state) {
		for i in 0 ..< len(s) {
			part_push(t, &t.cur_value, s[i])
		}
	} else {
		for i in 0 ..< len(s) {
			append(&t.char_buf, s[i])
		}
	}
}

// append_char_ref_codepoint appends a single code point (a decoded numeric
// reference) encoded as UTF-8 to the appropriate buffer.
@(private = "file")
append_char_ref_codepoint :: proc(t: ^Tokenizer, cp: u32) {
	decoded := decode_numeric_codepoint(cp)
	buf: [4]byte
	n := encode_utf8(decoded, buf[:])
	if is_attr_return_state(t.return_state) {
		for i in 0 ..< n {
			part_push(t, &t.cur_value, buf[i])
		}
	} else {
		for i in 0 ..< n {
			append(&t.char_buf, buf[i])
		}
	}
}

// hex_value returns the numeric value of a hex digit byte (0-15), or -1 if
// the byte is not a hex digit.
@(private = "file")
hex_value :: proc(b: byte) -> int {
	if b >= '0' && b <= '9' {
		return int(b - '0')
	}
	if b >= 'a' && b <= 'f' {
		return int(b - 'a') + 10
	}
	if b >= 'A' && b <= 'F' {
		return int(b - 'A') + 10
	}
	return -1
}

// decode_numeric_codepoint maps a raw numeric character-reference code
// point to the rune it represents, applying the HTML5 special cases:
// null, surrogates, and out-of-range values become U+FFFD; the 0x80-0x9F
// C1 range is mapped through the windows-1252 table.
@(private = "file")
decode_numeric_codepoint :: proc(cp: u32) -> u32 {
	if cp == 0 {
		return 0xFFFD
	}
	if cp >= 0xD800 && cp <= 0xDFFF {
		return 0xFFFD
	}
	if cp > 0x10FFFF {
		return 0xFFFD
	}
	// spec: 13.2.5.84 — the windows-1252 table for 0x80–0x9F. Codes not in
	// the table (0x81, 0x8D, 0x8F, 0x90, 0x9D) stay as they are.
	switch cp {
	case 0x80: return 0x20AC
	case 0x82: return 0x201A
	case 0x83: return 0x0192
	case 0x84: return 0x201E
	case 0x85: return 0x2026
	case 0x86: return 0x2020
	case 0x87: return 0x2021
	case 0x88: return 0x02C6
	case 0x89: return 0x2030
	case 0x8A: return 0x0160
	case 0x8B: return 0x2039
	case 0x8C: return 0x0152
	case 0x8E: return 0x017D
	case 0x91: return 0x2018
	case 0x92: return 0x2019
	case 0x93: return 0x201C
	case 0x94: return 0x201D
	case 0x95: return 0x2022
	case 0x96: return 0x2013
	case 0x97: return 0x2014
	case 0x98: return 0x02DC
	case 0x99: return 0x2122
	case 0x9A: return 0x0161
	case 0x9B: return 0x203A
	case 0x9C: return 0x0153
	case 0x9E: return 0x017E
	case 0x9F: return 0x0178
	}
	return cp
}

// encode_utf8 writes the UTF-8 encoding of `cp` into `buf` and returns the
// number of bytes written (1-4). `cp` is assumed to be a valid Unicode
// scalar value (callers route invalid code points through U+FFFD first).
@(private = "file")
encode_utf8 :: proc(cp: u32, buf: []byte) -> int {
	if cp < 0x80 {
		buf[0] = byte(cp)
		return 1
	} else if cp < 0x800 {
		buf[0] = 0xC0 | byte(cp >> 6)
		buf[1] = 0x80 | byte(cp & 0x3F)
		return 2
	} else if cp < 0x10000 {
		buf[0] = 0xE0 | byte(cp >> 12)
		buf[1] = 0x80 | byte((cp >> 6) & 0x3F)
		buf[2] = 0x80 | byte(cp & 0x3F)
		return 3
	} else {
		buf[0] = 0xF0 | byte(cp >> 18)
		buf[1] = 0x80 | byte((cp >> 12) & 0x3F)
		buf[2] = 0x80 | byte((cp >> 6) & 0x3F)
		buf[3] = 0x80 | byte(cp & 0x3F)
		return 4
	}
}

// ---------------------------------------------------------------------------
// Tag-state helpers
// ---------------------------------------------------------------------------

// is_ascii_letter reports whether b is an ASCII alphabetic byte.
@(private = "file")
is_ascii_letter :: proc(b: byte) -> bool {
	return (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z')
}

// to_lower lowercases an ASCII byte; non-letters are returned unchanged.
@(private = "file")
to_lower :: proc(b: byte) -> byte {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}
	return b
}

// is_html_whitespace reports whether b is one of the HTML whitespace
// bytes (tab, LF, FF, space). CR is normalized to LF by consume, so it
// is covered by the LF case.
@(private = "file")
is_html_whitespace :: proc(b: byte) -> bool {
	switch b {
	case ' ', '\t', '\n', '\f':
		return true
	case:
		return false
	}
}

// reset_tag_buffers clears all per-tag construction state so the next
// tag starts from a clean slate.
@(private = "file")
reset_tag_buffers :: proc(t: ^Tokenizer) {
	clear(&t.tag_name)
	clear(&t.attr_buf)
	clear(&t.attr_parts)
	clear(&t.attrs)
	t.cur_name = {}
	t.cur_value = {}
	t.self_closing = false
	t.is_end_tag = false
}

// finalize_attribute flushes the current attribute name/value buffers
// into the tag's attribute list. Duplicate names are dropped (first
// occurrence wins, per the HTML5 spec). A no-op when no attribute name
// has been accumulated.
@(private = "file")
finalize_attribute :: proc(t: ^Tokenizer) {
	if part_is_empty(t.cur_name) do return
	name := part_string(t, t.cur_name)
	// Duplicate-attribute check: first wins. Anything the loser wrote into
	// attr_buf is rolled back off the end.
	for parts in t.attr_parts {
		if part_string(t, parts.name) != name do continue
		rollback := len(t.attr_buf)
		if t.cur_name.buffered {
			rollback = min(rollback, int(t.cur_name.off))
		}
		if t.cur_value.buffered {
			rollback = min(rollback, int(t.cur_value.off))
		}
		resize(&t.attr_buf, rollback)
		t.cur_name = {}
		t.cur_value = {}
		return
	}
	append(&t.attr_parts, Attr_Parts{name = t.cur_name, value = t.cur_value})
	t.cur_name = {}
	t.cur_value = {}
}

// tag_eof: spec eof-in-tag — the unfinished tag is dropped and an
// end-of-file token is emitted.
@(private = "file")
tag_eof :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	perr_eof(t, .Eof_In_Tag)
	reset_tag_buffers(t)
	t.state = .Data
	t.char_start = t.cursor
	return {}, false, false
}

// check_duplicate_attribute: spec 13.2.5.33 — on leaving the attribute name
// state, a name already on the token is a duplicate-attribute parse error
// (the attribute itself is dropped later, in finalize_attribute).
@(private = "file")
check_duplicate_attribute :: proc(t: ^Tokenizer) {
	if !t.record_errors || part_is_empty(t.cur_name) {
		return
	}
	name := part_string(t, t.cur_name)
	for parts in t.attr_parts {
		if part_string(t, parts.name) == name {
			perr(t, .Duplicate_Attribute)
			return
		}
	}
}

// emit_tag finalizes the current tag token, copies out its attributes,
// resets the tag buffers, and returns the Token. The machine transitions
// back to Data; char_start is re-anchored to the cursor so the next
// literal run begins after the consumed '>'.
@(private = "file")
emit_tag :: proc(t: ^Tokenizer) -> Token {
	finalize_attribute(t)
	// Borrowed view into tag_name, valid until the next call to next(); the
	// parser interns the name immediately.
	name := string(t.tag_name[:])
	is_end := t.is_end_tag
	tok: Token
	if is_end {
		tok = Token {
				kind = .End_Tag,
				name = name,
			}
		// spec: 13.2.5 — end tags carry no attributes and no self-closing flag.
		if len(t.attr_parts) > 0 {
			perr(t, .End_Tag_With_Attributes)
		}
		if t.self_closing {
			perr(t, .End_Tag_With_Trailing_Solidus)
		}
	} else {
		tok = Token {
				kind         = .Start_Tag,
				name         = name,
				self_closing = t.self_closing,
			}
		if len(t.attr_parts) > 0 {
			// attr_buf is final for this tag, so parts can now be resolved to
			// stable views. Every tag-building path calls reset_tag_buffers
			// before it accumulates, so the views stay valid until the next
			// tag begins.
			clear(&t.attrs)
			for parts in t.attr_parts {
				append(
					&t.attrs,
					Attribute {
						name = part_string(t, parts.name),
						value = part_string(t, parts.value),
						name_is_source = !parts.name.buffered,
						value_is_source = !parts.value.buffered,
					},
				)
			}
			tok.attrs = t.attrs[:]
			if t.coerce_to_xml {
				coerce_attr_values(t)
			}
		}
	}
	tok.pos = t.token_start
	tok.end = t.cursor
	t.state = .Data
	t.char_start = t.cursor
	if !is_end {
		// spec: 13.2.5 — the "appropriate end tag token" is the end tag whose
		// name matches the last start tag emitted; record it for every start
		// tag so a later RCDATA/RAWTEXT end tag can be checked against it.
		clear(&t.last_start_tag)
		append(&t.last_start_tag, ..t.tag_name[:])
		if !t.tree_builder_sets_state {
			set_content_model(t, name)
		}
	}
	return tok
}

// coerce_attr_values applies the spec 13.2.9 character rules to attribute
// values. Rewritten values are appended to attr_buf, which is stable until
// the next tag begins, so the views in t.attrs stay valid.
@(private = "file")
coerce_attr_values :: proc(t: ^Tokenizer) {
	for &attr in t.attrs {
		if coerced, changed := coerce_xml_chars(&t.xml_buf, attr.value); changed {
			start := len(t.attr_buf)
			append(&t.attr_buf, coerced)
			attr.value = string(t.attr_buf[start:])
			attr.value_is_source = false
		}
	}
}

// set_content_model selects the raw-text state to enter after emitting a
// start tag, standing in for the tree builder when the tokenizer runs alone
// (tokenizer unit tests, the conformance harness, the profbench harness).
// The lists mirror the elements for which the tree builder switches state
// in 13.2.6.4.4 ("in head") and 13.2.6.4.7 ("in body"); `noscript` assumes
// the scripting flag is enabled, as a browser would.
@(private = "file")
set_content_model :: proc(t: ^Tokenizer, tag_name: string) {
	switch tag_name {
	case "script":
		t.state = .Script_Data
	case "style", "xmp", "iframe", "noembed", "noframes", "noscript":
		t.state = .Raw_Text
	case "textarea", "title":
		t.state = .RCDATA
	case "plaintext":
		t.state = .PLAINTEXT
	case:
		t.state = .Data
	}
}

// ---------------------------------------------------------------------------
// Tag states
// ---------------------------------------------------------------------------

// state_tag_open implements the "Tag open" state, entered from Data on '<'.
state_tag_open :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		// spec: eof-before-tag-name — emit '<' as a Character, then EOF.
		perr_eof(t, .Eof_Before_Tag_Name)
		t.state = .Data
		t.char_start = t.cursor
		return Token{kind = .Character, text = "<"}, true, true
	}
	if is_ascii_letter(b) {
		// Start tag: begin accumulating a lowercased tag name.
		reset_tag_buffers(t)
		t.is_end_tag = false
		append(&t.tag_name, to_lower(b))
		t.state = .Tag_Name
		return {}, false, true
	}
	switch b {
	case '/':
		t.state = .End_Tag_Open
		return {}, false, true
	case '!':
		// Markup declaration open (comments, DOCTYPE, CDATA).
		t.state = .Markup_Declaration_Open
		return {}, false, true
	case '?':
		// spec: 13.2.5.6 — set the temporary buffer to the empty string and
		// switch to the processing instruction open state.
		clear(&t.pending_end_tag)
		t.state = .Processing_Instruction_Open
		return {}, false, true
	case:
		// spec: invalid-first-character-of-tag-name — emit '<' and reconsume
		// in Data. The '<' is still in the source, so the literal run just
		// restarts one byte back and stays zero-copy.
		perr(t, .Invalid_First_Character_Of_Tag_Name)
		reconsume(t)
		t.char_start = t.cursor - 1
		t.state = .Data
		return {}, false, true
	}
}

// state_end_tag_open implements the "End tag open" state, entered from
// Tag_Open on '/'.
state_end_tag_open :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		// spec: eof-before-tag-name — emit "</" (still in the source) and
		// an end-of-file token; Data flushes the run at EOF.
		perr_eof(t, .Eof_Before_Tag_Name)
		t.char_start = t.cursor - 2
		t.state = .Data
		return {}, false, true
	}
	if is_ascii_letter(b) {
		// End tag: begin accumulating a lowercased tag name.
		reset_tag_buffers(t)
		t.is_end_tag = true
		append(&t.tag_name, to_lower(b))
		t.state = .Tag_Name
		return {}, false, true
	}
	switch b {
	case '>':
		// spec: missing-end-tag-name — emit nothing, return to Data.
		perr(t, .Missing_End_Tag_Name)
		t.state = .Data
		t.char_start = t.cursor
		return {}, false, true
	case:
		// spec: invalid-first-character-of-tag-name — bogus comment.
		perr(t, .Invalid_First_Character_Of_Tag_Name)
		reconsume(t)
		clear(&t.comment_data)
		t.state = .Bogus_Comment
		return {}, false, true
	}
}

// state_tag_name implements the "Tag name" state, entered from Tag_Open
// or End_Tag_Open after the first tag-name byte.
state_tag_name :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	if run := scan_run(t, &STOP_TAG_NAME); run > 0 {
		append(&t.tag_name, t.source[t.cursor:t.cursor + run])
		t.cursor += run
	}
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag, then end-of-input.
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		t.state = .Before_Attribute_Name
		return {}, false, true
	}
	switch b {
	case '/':
		// Self-closing start tag — Phase 1b.
		t.state = .Self_Closing_Start_Tag
		return {}, false, true
	case '>':
		return emit_tag(t), true, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		append(&t.tag_name, "\xEF\xBF\xBD")
		return {}, false, true
	case:
		append(&t.tag_name, to_lower(b))
		return {}, false, true
	}
}

// state_before_attribute_name implements the "Before attribute name" state.
state_before_attribute_name :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '/':
		// Self-closing start tag — Phase 1b.
		t.state = .Self_Closing_Start_Tag
		return {}, false, true
	case '>':
		return emit_tag(t), true, true
	case '=':
		// spec: unexpected-equals-sign-before-attribute-name — start a new
		// attribute whose name begins with '='.
		perr(t, .Unexpected_Equals_Sign_Before_Attribute_Name)
		finalize_attribute(t)
		part_push(t, &t.cur_name, to_lower(b))
		t.state = .Attribute_Name
		return {}, false, true
	case:
		// spec: start a new attribute and reconsume in Attribute_Name.
		finalize_attribute(t)
		reconsume(t)
		t.state = .Attribute_Name
		return {}, false, true
	}
}

// state_attribute_name implements the "Attribute name" state.
state_attribute_name :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	part_push_run(t, &t.cur_name, scan_run(t, &STOP_ATTR_NAME))
	b, has := consume(t)
	if !has {
		check_duplicate_attribute(t)
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		check_duplicate_attribute(t)
		t.state = .After_Attribute_Name
		return {}, false, true
	}
	switch b {
	case '/':
		check_duplicate_attribute(t)
		// Self-closing start tag — Phase 1b.
		t.state = .Self_Closing_Start_Tag
		return {}, false, true
	case '=':
		check_duplicate_attribute(t)
		t.state = .Before_Attribute_Value
		return {}, false, true
	case '>':
		check_duplicate_attribute(t)
		return emit_tag(t), true, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		part_push(t, &t.cur_name, 0xEF)
		part_push(t, &t.cur_name, 0xBF)
		part_push(t, &t.cur_name, 0xBD)
		return {}, false, true
	case '"', '\'', '<':
		// spec: unexpected-character-in-attribute-name — kept as-is.
		perr(t, .Unexpected_Character_In_Attribute_Name)
		part_push(t, &t.cur_name, b)
		return {}, false, true
	case:
		part_push(t, &t.cur_name, to_lower(b))
		return {}, false, true
	}
}

// state_after_attribute_name implements the "After attribute name" state.
state_after_attribute_name :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '/':
		// Self-closing start tag — Phase 1b.
		t.state = .Self_Closing_Start_Tag
		return {}, false, true
	case '=':
		// Attribute value parsing — Phase 1b.
		t.state = .Before_Attribute_Value
		return {}, false, true
	case '>':
		return emit_tag(t), true, true
	case:
		// Finalize the current (boolean) attribute and start a new one,
		// reconsuming this byte in Attribute_Name.
		finalize_attribute(t)
		reconsume(t)
		t.state = .Attribute_Name
		return {}, false, true
	}
}

// state_before_attribute_value implements the "Before attribute value"
// state, entered from Attribute_Name (or After_Attribute_Name) on '='.
state_before_attribute_value :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag (best effort), then end-of-input.
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '"':
		t.state = .Attribute_Value_Double_Quoted
		return {}, false, true
	case '\'':
		t.state = .Attribute_Value_Single_Quoted
		return {}, false, true
	case '>':
		// spec: missing-attribute-value — emit the tag.
		perr(t, .Missing_Attribute_Value)
		return emit_tag(t), true, true
	case:
		// Anything else: reconsume in Attribute_Value_Unquoted.
		reconsume(t)
		t.state = .Attribute_Value_Unquoted
		return {}, false, true
	}
}

// state_attribute_value_double_quoted implements the
// "Attribute value (double-quoted)" state.
state_attribute_value_double_quoted :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	part_push_run(t, &t.cur_value, scan_run(t, &STOP_ATTR_VALUE_DOUBLE))
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag (best effort), then end-of-input.
		return tag_eof(t)
	}
	switch b {
	case '"':
		t.state = .After_Attribute_Value_Quoted
		return {}, false, true
	case '&':
		// Character reference: decode in the Character_Reference
		// sub-machine, then return to this attribute-value state. The
		// '&' was already consumed above; unconsume it so
		// enter_character_reference can consume it uniformly.
		reconsume(t)
		enter_character_reference(t, .Attribute_Value_Double_Quoted)
		return {}, false, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		part_push(t, &t.cur_value, 0xEF)
		part_push(t, &t.cur_value, 0xBF)
		part_push(t, &t.cur_value, 0xBD)
		return {}, false, true
	case:
		part_push(t, &t.cur_value, b)
		return {}, false, true
	}
}

// state_attribute_value_single_quoted implements the
// "Attribute value (single-quoted)" state.
state_attribute_value_single_quoted :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	part_push_run(t, &t.cur_value, scan_run(t, &STOP_ATTR_VALUE_SINGLE))
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag (best effort), then end-of-input.
		return tag_eof(t)
	}
	switch b {
	case '\'':
		t.state = .After_Attribute_Value_Quoted
		return {}, false, true
	case '&':
		// Character reference: decode in the Character_Reference
		// sub-machine, then return to this attribute-value state. The
		// '&' was already consumed above; unconsume it so
		// enter_character_reference can consume it uniformly.
		reconsume(t)
		enter_character_reference(t, .Attribute_Value_Single_Quoted)
		return {}, false, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		part_push(t, &t.cur_value, 0xEF)
		part_push(t, &t.cur_value, 0xBF)
		part_push(t, &t.cur_value, 0xBD)
		return {}, false, true
	case:
		part_push(t, &t.cur_value, b)
		return {}, false, true
	}
}

// state_attribute_value_unquoted implements the
// "Attribute value (unquoted)" state.
state_attribute_value_unquoted :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	part_push_run(t, &t.cur_value, scan_run(t, &STOP_ATTR_VALUE_UNQUOTED))
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag (best effort), then end-of-input.
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		// Finalize the current attribute and look for the next one.
		finalize_attribute(t)
		t.state = .Before_Attribute_Name
		return {}, false, true
	}
	switch b {
	case '&':
		// Character reference: decode in the Character_Reference
		// sub-machine, then return to this attribute-value state. The
		// '&' was already consumed above; unconsume it so
		// enter_character_reference can consume it uniformly.
		reconsume(t)
		enter_character_reference(t, .Attribute_Value_Unquoted)
		return {}, false, true
	case '>':
		// Finalize attribute and emit the tag.
		return emit_tag(t), true, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		part_push(t, &t.cur_value, 0xEF)
		part_push(t, &t.cur_value, 0xBF)
		part_push(t, &t.cur_value, 0xBD)
		return {}, false, true
	case '"', '\'', '<', '=', '`':
		// spec: unexpected-character-in-unquoted-attribute-value — kept as-is.
		perr(t, .Unexpected_Character_In_Unquoted_Attribute_Value)
		part_push(t, &t.cur_value, b)
		return {}, false, true
	case:
		part_push(t, &t.cur_value, b)
		return {}, false, true
	}
}

// state_after_attribute_value_quoted implements the
// "After attribute value (quoted)" state, entered after the closing
// quote of a quoted attribute value.
state_after_attribute_value_quoted :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag (best effort), then end-of-input.
		return tag_eof(t)
	}
	if is_html_whitespace(b) {
		// Finalize the just-completed attribute and look for the next.
		finalize_attribute(t)
		t.state = .Before_Attribute_Name
		return {}, false, true
	}
	switch b {
	case '/':
		t.state = .Self_Closing_Start_Tag
		return {}, false, true
	case '>':
		// Emit the tag (self_closing is false here).
		return emit_tag(t), true, true
	case:
		// spec: missing-whitespace-between-attributes — reconsume in
		// Before_Attribute_Name, which starts the next attribute.
		perr(t, .Missing_Whitespace_Between_Attributes)
		finalize_attribute(t)
		reconsume(t)
		t.state = .Before_Attribute_Name
		return {}, false, true
	}
}

// state_self_closing_start_tag implements the "Self-closing start tag"
// state, entered on '/' within a start tag.
state_self_closing_start_tag :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// EOF: emit the current tag (best effort), then end-of-input.
		return tag_eof(t)
	}
	switch b {
	case '>':
		t.self_closing = true
		return emit_tag(t), true, true
	case:
		// spec: unexpected-solidus-in-tag — reconsume in Before_Attribute_Name.
		perr(t, .Unexpected_Solidus_In_Tag)
		reconsume(t)
		t.state = .Before_Attribute_Name
		return {}, false, true
	}
}

// ---------------------------------------------------------------------------
// Comment-state helpers
// ---------------------------------------------------------------------------

// emit_comment finalizes the accumulated comment data into a Comment
// token, clears the buffer, and transitions back to Data. The caller
// decides whether to continue the loop (after '>') or stop (EOF).
@(private = "file")
emit_comment :: proc(t: ^Tokenizer) -> Token {
	if t.coerce_to_xml {
		coerce_comment(t)
	}
	tok := Token {
			kind       = .Comment,
			text = string(t.comment_data[:]),
		}
	t.state = .Data
	t.char_start = t.cursor
	return tok
}

// coerce_comment rewrites comment_data per spec 13.2.9: the character
// rules, a space between consecutive hyphens, and a space after a trailing
// hyphen.
@(private = "file")
coerce_comment :: proc(t: ^Tokenizer) {
	// Work from a copy: comment_data is rebuilt in place below.
	if _, changed := coerce_xml_chars(&t.xml_buf, string(t.comment_data[:])); !changed {
		clear(&t.xml_buf)
		append(&t.xml_buf, ..t.comment_data[:])
	}
	src := string(t.xml_buf[:])
	clear(&t.comment_data)
	for i in 0 ..< len(src) {
		if i > 0 && src[i] == '-' && src[i - 1] == '-' {
			append(&t.comment_data, ' ')
		}
		append(&t.comment_data, src[i])
	}
	if len(t.comment_data) > 0 && t.comment_data[len(t.comment_data) - 1] == '-' {
		append(&t.comment_data, ' ')
	}
}

// emit_doctype finalizes the accumulated doctype name into a
// Doctype token, clears the doctype buffers, and transitions back to
// Data. The caller decides whether to continue the loop (after '>') or
// stop (EOF).
@(private = "file")
emit_doctype :: proc(t: ^Tokenizer) -> Token {
	tok := Token {
			kind          = .Doctype,
			name          = string(t.doctype_name[:]),
			public_id     = string(t.public_id[:]),
			system_id     = string(t.system_id[:]),
			has_public_id = t.has_public_id,
			has_system_id = t.has_system_id,
			force_quirks  = t.force_quirks,
		}
	t.force_quirks = false
	t.state = .Data
	t.char_start = t.cursor
	return tok
}

// peek_equals_ci reports whether the upcoming bytes (without consuming)
// match `s` case-insensitively. Used by Markup_Declaration_Open to spot
// the DOCTYPE keyword.
@(private = "file")
peek_equals_ci :: proc(t: ^Tokenizer, s: string) -> bool {
	got := peek(t, u32(len(s)))
	if len(got) != len(s) do return false
	for i in 0 ..< len(s) {
		if to_lower(got[i]) != to_lower(s[i]) do return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Comment states
// ---------------------------------------------------------------------------

// state_markup_declaration_open implements the "Markup declaration open"
// state, entered from Tag_Open on '!'. The '!' has already been consumed.
state_markup_declaration_open :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	// `!--` opens a comment.
	if peek(t, 2) == "--" {
		t.cursor += 2
		clear(&t.comment_data)
		t.state = .Comment_Start
		return {}, false, true
	}
	// `DOCTYPE` (case-insensitive) opens a doctype — Phase 3a.
	if peek_equals_ci(t, "DOCTYPE") {
		t.cursor += u32(len("DOCTYPE"))
		clear(&t.doctype_name)
		clear(&t.public_id)
		clear(&t.system_id)
		t.has_public_id = false
		t.has_system_id = false
		t.state = .DOCTYPE
		return {}, false, true
	}
	// spec: 13.2.5.42 — `[CDATA[` is a CDATA section only in foreign
	// content; otherwise it is a bogus comment starting with "[CDATA[".
	if peek(t, 7) == "[CDATA[" {
		t.cursor += 7
		if t.cdata_allowed {
			// The section accumulates in char_buf (owned mode) so the `]]>`
			// bracket backtracking can rewrite the run; the run starts after
			// the `<![CDATA[` marker.
			t.char_start = t.cursor
			char_owned_begin(t)
			t.state = .CDATA_Section
			return {}, false, true
		}
		perr_at(t, .Cdata_In_Html_Content, t.cursor - 1)
		clear(&t.comment_data)
		append(&t.comment_data, "[CDATA[")
		t.state = .Bogus_Comment
		return {}, false, true
	}
	// spec: incorrectly-opened-comment — bogus comment; the cursor is just
	// past '!', so the comment data begins with the byte following it.
	perr_at(t, .Incorrectly_Opened_Comment, t.cursor)
	clear(&t.comment_data)
	t.state = .Bogus_Comment
	return {}, false, true
}

// state_bogus_comment implements the "Bogus comment" state. It
// accumulates every byte up to (but not including) '>' into the comment
// data, then emits a Comment token. On EOF it emits the comment and
// signals end-of-input on the next call.
state_bogus_comment :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := consume(t)
		if !has {
			// EOF: emit the comment, then end-of-input.
			return emit_comment(t), true, true
		}
		switch b {
		case '>':
			return emit_comment(t), true, true
		case 0:
			perr(t, .Unexpected_Null_Character)
			append(&t.comment_data, "\xEF\xBF\xBD")
		case:
			append(&t.comment_data, b)
		}
	}
}

// state_comment_start implements the "Comment start" state, entered
// after `<!--` has been consumed.
state_comment_start :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		// EOF: reconsume in the comment state, which reports eof-in-comment.
		t.state = .Comment
		return {}, false, true
	}
	switch b {
	case '-':
		t.state = .Comment_Start_Dash
		return {}, false, true
	case '>':
		perr(t, .Abrupt_Closing_Of_Empty_Comment)
		return emit_comment(t), true, true
	case:
		// Anything else: reconsume in Comment.
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// state_comment_start_dash implements the "Comment start dash" state.
state_comment_start_dash :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Comment)
		return emit_comment(t), true, true
	}
	switch b {
	case '-':
		t.state = .Comment_End
		return {}, false, true
	case '>':
		perr(t, .Abrupt_Closing_Of_Empty_Comment)
		return emit_comment(t), true, true
	case:
		// Append a '-' and reconsume in Comment.
		append(&t.comment_data, '-')
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// state_comment implements the "Comment" state, accumulating comment data.
state_comment :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Comment)
		return emit_comment(t), true, true
	}
	switch b {
	case '<':
		append(&t.comment_data, '<')
		t.state = .Comment_Less_Than_Sign
		return {}, false, true
	case '-':
		t.state = .Comment_End_Dash
		return {}, false, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		append(&t.comment_data, "\xEF\xBF\xBD")
		return {}, false, true
	case:
		append(&t.comment_data, b)
		return {}, false, true
	}
}

// state_comment_less_than_sign implements the "Comment less-than sign"
// state. A '<' was already appended to the comment data on entry.
state_comment_less_than_sign :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// spec: anything else (EOF) — reconsume in the comment state.
		t.state = .Comment
		return {}, false, true
	}
	switch b {
	case '!':
		// spec: 13.2.5.46 — append the '!' to the comment data.
		append(&t.comment_data, '!')
		t.state = .Comment_Less_Than_Sign_Bang
		return {}, false, true
	case '<':
		append(&t.comment_data, '<')
		return {}, false, true
	case:
		// Reconsume in Comment (the '<' was already appended).
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// state_comment_less_than_sign_bang implements the
// "Comment less-than sign bang" state.
state_comment_less_than_sign_bang :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		t.state = .Comment
		return {}, false, true
	}
	switch b {
	case '-':
		t.state = .Comment_Less_Than_Sign_Bang_Dash
		return {}, false, true
	case:
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// state_comment_less_than_sign_bang_dash implements the
// "Comment less-than sign bang dash" state.
state_comment_less_than_sign_bang_dash :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// spec: anything else (EOF) — reconsume in the comment end dash state.
		t.state = .Comment_End_Dash
		return {}, false, true
	}
	switch b {
	case '-':
		t.state = .Comment_Less_Than_Sign_Bang_Dash_Dash
		return {}, false, true
	case:
		reconsume(t)
		t.state = .Comment_End_Dash
		return {}, false, true
	}
}

// state_comment_less_than_sign_bang_dash_dash implements the
// "Comment less-than sign bang dash dash" state.
state_comment_less_than_sign_bang_dash_dash :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// spec: reconsume EOF in the comment end state.
		t.state = .Comment_End
		return {}, false, true
	}
	if b != '>' {
		// spec: nested-comment
		perr(t, .Nested_Comment)
	}
	reconsume(t)
	t.state = .Comment_End
	return {}, false, true
}

// state_comment_end_dash implements the "Comment end dash" state.
state_comment_end_dash :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Comment)
		return emit_comment(t), true, true
	}
	switch b {
	case '-':
		t.state = .Comment_End
		return {}, false, true
	case:
		// Append a '-' and reconsume in Comment.
		append(&t.comment_data, '-')
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// state_comment_end implements the "Comment end" state, entered after
// `--` has been seen.
state_comment_end :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Comment)
		return emit_comment(t), true, true
	}
	switch b {
	case '>':
		return emit_comment(t), true, true
	case '!':
		t.state = .Comment_End_Bang
		return {}, false, true
	case '-':
		// Append another '-' and stay in Comment_End.
		append(&t.comment_data, '-')
		return {}, false, true
	case:
		// Append `--` and reconsume in Comment.
		append(&t.comment_data, '-')
		append(&t.comment_data, '-')
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// state_comment_end_bang implements the "Comment end bang" state,
// entered after `--!` has been seen.
state_comment_end_bang :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Comment)
		return emit_comment(t), true, true
	}
	switch b {
	case '-':
		// Append `--!` and switch to Comment_End_Dash.
		append(&t.comment_data, '-')
		append(&t.comment_data, '-')
		append(&t.comment_data, '!')
		t.state = .Comment_End_Dash
		return {}, false, true
	case '>':
		perr(t, .Incorrectly_Closed_Comment)
		return emit_comment(t), true, true
	case:
		// Append `--!` and reconsume in Comment.
		append(&t.comment_data, '-')
		append(&t.comment_data, '-')
		append(&t.comment_data, '!')
		reconsume(t)
		t.state = .Comment
		return {}, false, true
	}
}

// ---------------------------------------------------------------------------
// Doctype states (spec 13.2.5.53 – 13.2.5.68)
// ---------------------------------------------------------------------------
//
// Every EOF branch below sets force-quirks, emits the DOCTYPE, and stops the
// loop; the following next() call finds the cursor at the end and reports
// EOF, which is the spec's "emit the current token, emit an end-of-file
// token". A missing public/system identifier is distinguished from an empty
// one by has_public_id / has_system_id, set when the opening quote is seen
// ("set to the empty string (not missing)").

@(private = "file")
doctype_eof :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	perr_eof(t, .Eof_In_Doctype)
	t.force_quirks = true
	return emit_doctype(t), true, false
}

@(private = "file")
doctype_bogus :: proc(t: ^Tokenizer, force_quirks: bool) -> (tok: Token, has_token: bool, continue_loop: bool) {
	if force_quirks {
		t.force_quirks = true
	}
	reconsume(t)
	t.state = .Bogus_DOCTYPE
	return {}, false, true
}

// state_doctype: spec 13.2.5.53, entered after the DOCTYPE keyword.
state_doctype :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		t.state = .Before_DOCTYPE_Name
		return {}, false, true
	}
	// '>' and anything else (missing-whitespace-before-doctype-name) both
	// reconsume in the before DOCTYPE name state.
	if b != '>' {
		perr(t, .Missing_Whitespace_Before_Doctype_Name)
	}
	reconsume(t)
	t.state = .Before_DOCTYPE_Name
	return {}, false, true
}

// state_before_doctype_name: spec 13.2.5.54.
state_before_doctype_name :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '>':
		// missing-doctype-name: force-quirks on, emit.
		perr(t, .Missing_Doctype_Name)
		t.force_quirks = true
		return emit_doctype(t), true, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		append(&t.doctype_name, "\xEF\xBF\xBD")
		t.state = .DOCTYPE_Name
		return {}, false, true
	case:
		append(&t.doctype_name, to_lower(b))
		t.state = .DOCTYPE_Name
		return {}, false, true
	}
}

// state_doctype_name: spec 13.2.5.55.
state_doctype_name :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		t.state = .After_DOCTYPE_Name
		return {}, false, true
	}
	switch b {
	case '>':
		return emit_doctype(t), true, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		append(&t.doctype_name, "\xEF\xBF\xBD")
		return {}, false, true
	case:
		append(&t.doctype_name, to_lower(b))
		return {}, false, true
	}
}

// state_after_doctype_name: spec 13.2.5.56.
state_after_doctype_name :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	if b == '>' {
		return emit_doctype(t), true, true
	}
	reconsume(t)
	if peek_equals_ci(t, "PUBLIC") {
		t.cursor += u32(len("PUBLIC"))
		t.state = .After_DOCTYPE_Public_Keyword
		return {}, false, true
	}
	if peek_equals_ci(t, "SYSTEM") {
		t.cursor += u32(len("SYSTEM"))
		t.state = .After_DOCTYPE_System_Keyword
		return {}, false, true
	}
	// invalid-character-sequence-after-doctype-name
	t.cursor += 1
	perr(t, .Invalid_Character_Sequence_After_Doctype_Name)
	return doctype_bogus(t, true)
}

// state_after_doctype_public_keyword: spec 13.2.5.57.
state_after_doctype_public_keyword :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		t.state = .Before_DOCTYPE_Public_Identifier
		return {}, false, true
	}
	switch b {
	case '"':
		perr(t, .Missing_Whitespace_After_Doctype_Public_Keyword)
		t.has_public_id = true
		t.state = .DOCTYPE_Public_Identifier_Double_Quoted
		return {}, false, true
	case '\'':
		perr(t, .Missing_Whitespace_After_Doctype_Public_Keyword)
		t.has_public_id = true
		t.state = .DOCTYPE_Public_Identifier_Single_Quoted
		return {}, false, true
	case '>':
		perr(t, .Missing_Doctype_Public_Identifier)
		t.force_quirks = true
		return emit_doctype(t), true, true
	case:
		perr(t, .Missing_Quote_Before_Doctype_Public_Identifier)
		return doctype_bogus(t, true)
	}
}

// state_before_doctype_public_identifier: spec 13.2.5.58.
state_before_doctype_public_identifier :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '"':
		t.has_public_id = true
		t.state = .DOCTYPE_Public_Identifier_Double_Quoted
		return {}, false, true
	case '\'':
		t.has_public_id = true
		t.state = .DOCTYPE_Public_Identifier_Single_Quoted
		return {}, false, true
	case '>':
		perr(t, .Missing_Doctype_Public_Identifier)
		t.force_quirks = true
		return emit_doctype(t), true, true
	case:
		perr(t, .Missing_Quote_Before_Doctype_Public_Identifier)
		return doctype_bogus(t, true)
	}
}

// doctype_identifier: spec 13.2.5.59/60/65/66, the four quoted identifier
// states, which differ only in the closing quote, the buffer, and the state
// that follows.
@(private = "file")
doctype_identifier :: proc(
	t: ^Tokenizer,
	quote: byte,
	buf: ^[dynamic]byte,
	after: State,
	abrupt: Error_Code,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	switch b {
	case quote:
		t.state = after
		return {}, false, true
	case 0:
		perr(t, .Unexpected_Null_Character)
		append(buf, "\xEF\xBF\xBD")
		return {}, false, true
	case '>':
		perr(t, abrupt)
		t.force_quirks = true
		return emit_doctype(t), true, true
	case:
		append(buf, b)
		return {}, false, true
	}
}

state_doctype_public_identifier_double_quoted :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return doctype_identifier(t, '"', &t.public_id, .After_DOCTYPE_Public_Identifier, .Abrupt_Doctype_Public_Identifier)
}

state_doctype_public_identifier_single_quoted :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return doctype_identifier(t, '\'', &t.public_id, .After_DOCTYPE_Public_Identifier, .Abrupt_Doctype_Public_Identifier)
}

// state_after_doctype_public_identifier: spec 13.2.5.61.
state_after_doctype_public_identifier :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		t.state = .Between_DOCTYPE_Public_And_System_Identifiers
		return {}, false, true
	}
	switch b {
	case '>':
		return emit_doctype(t), true, true
	case '"':
		perr(t, .Missing_Whitespace_Between_Doctype_Public_And_System_Identifiers)
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Double_Quoted
		return {}, false, true
	case '\'':
		perr(t, .Missing_Whitespace_Between_Doctype_Public_And_System_Identifiers)
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Single_Quoted
		return {}, false, true
	case:
		perr(t, .Missing_Quote_Before_Doctype_System_Identifier)
		return doctype_bogus(t, true)
	}
}

// state_between_doctype_public_and_system_identifiers: spec 13.2.5.62.
state_between_doctype_public_and_system_identifiers :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '>':
		return emit_doctype(t), true, true
	case '"':
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Double_Quoted
		return {}, false, true
	case '\'':
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Single_Quoted
		return {}, false, true
	case:
		perr(t, .Missing_Quote_Before_Doctype_System_Identifier)
		return doctype_bogus(t, true)
	}
}

// state_after_doctype_system_keyword: spec 13.2.5.63.
state_after_doctype_system_keyword :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		t.state = .Before_DOCTYPE_System_Identifier
		return {}, false, true
	}
	switch b {
	case '"':
		perr(t, .Missing_Whitespace_After_Doctype_System_Keyword)
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Double_Quoted
		return {}, false, true
	case '\'':
		perr(t, .Missing_Whitespace_After_Doctype_System_Keyword)
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Single_Quoted
		return {}, false, true
	case '>':
		perr(t, .Missing_Doctype_System_Identifier)
		t.force_quirks = true
		return emit_doctype(t), true, true
	case:
		perr(t, .Missing_Quote_Before_Doctype_System_Identifier)
		return doctype_bogus(t, true)
	}
}

// state_before_doctype_system_identifier: spec 13.2.5.64.
state_before_doctype_system_identifier :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	switch b {
	case '"':
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Double_Quoted
		return {}, false, true
	case '\'':
		t.has_system_id = true
		t.state = .DOCTYPE_System_Identifier_Single_Quoted
		return {}, false, true
	case '>':
		perr(t, .Missing_Doctype_System_Identifier)
		t.force_quirks = true
		return emit_doctype(t), true, true
	case:
		perr(t, .Missing_Quote_Before_Doctype_System_Identifier)
		return doctype_bogus(t, true)
	}
}

state_doctype_system_identifier_double_quoted :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return doctype_identifier(t, '"', &t.system_id, .After_DOCTYPE_System_Identifier, .Abrupt_Doctype_System_Identifier)
}

state_doctype_system_identifier_single_quoted :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return doctype_identifier(t, '\'', &t.system_id, .After_DOCTYPE_System_Identifier, .Abrupt_Doctype_System_Identifier)
}

// state_after_doctype_system_identifier: spec 13.2.5.67. The anything-else
// branch does not set force-quirks.
state_after_doctype_system_identifier :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return doctype_eof(t)
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	if b == '>' {
		return emit_doctype(t), true, true
	}
	perr(t, .Unexpected_Character_After_Doctype_System_Identifier)
	return doctype_bogus(t, false)
}

// state_bogus_doctype: spec 13.2.5.68.
state_bogus_doctype :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := consume(t)
		if !has {
			return emit_doctype(t), true, false
		}
		if b == '>' {
			return emit_doctype(t), true, true
		}
		if b == 0 {
			perr(t, .Unexpected_Null_Character)
		}
	}
}

// ---------------------------------------------------------------------------
// Raw-text states: RCDATA, RAWTEXT, PLAINTEXT
// ---------------------------------------------------------------------------
//
// RCDATA (textarea, title) and RAWTEXT (style, xmp, iframe, noembed,
// noframes, noscript) accumulate character data until a `</` sequence that
// matches the opening tag name. RCDATA would normally decode entities
// (Phase 5b); for now `&` is treated literally, making the two identical
// except for the states they transition to. PLAINTEXT consumes everything
// verbatim until EOF.
//
// Character accumulation uses the same char_start/char_buf mechanism as the
// Data state. When a `<` is seen, the pending literal run is copied into
// char_buf (switching to "owned" mode) WITHOUT emitting a token — the run
// is only emitted later, either as part of the end-tag text (on a failed
// match) or flushed just before an End_Tag (on a successful match). This
// keeps the raw-text content a single Character token even when it contains
// `<` characters that don't begin a matching end tag.

// rawtext_on_lt is shared by the RCDATA and RAWTEXT data states when a `<`
// is peeked. It copies any pending literal run into char_buf (without
// emitting), consumes the `<`, and transitions to the given less-than-sign
// state.
@(private = "file")
rawtext_on_lt :: proc(t: ^Tokenizer, lt_state: State) {
	char_owned_begin(t)
	t.token_start = t.cursor
	t.cursor += 1
	t.state = lt_state
}

// rawtext_consume_null handles a NUL byte in raw text: it switches to owned
// mode (copying the pending literal run, excluding the NUL), consumes the
// NUL, and appends U+FFFD (the replacement character) to char_buf.
@(private = "file")
rawtext_consume_null :: proc(t: ^Tokenizer) {
	perr_at(t, .Unexpected_Null_Character, t.cursor)
	char_owned_begin(t)
	t.cursor += 1 // consume the NUL
	append(&t.char_buf, 0xEF)
	append(&t.char_buf, 0xBF)
	append(&t.char_buf, 0xBD)
}

// append_literal appends a single byte to the character buffer, switching
// to owned mode first (copying any pending literal run) if necessary.
@(private = "file")
append_literal :: proc(t: ^Tokenizer, b: byte) {
	char_owned_begin(t)
	append(&t.char_buf, b)
}

// append_end_tag_text appends the literal "</" plus the accumulated
// pending_end_tag name to the character buffer. Used when an end-tag match
// fails and the consumed `</name` text must be emitted as character data.
@(private = "file")
append_end_tag_text :: proc(t: ^Tokenizer) {
	append_literal(t, '<')
	append_literal(t, '/')
	append(&t.char_buf, ..t.pending_end_tag[:])
}

// end_tag_matches reports whether the end tag name accumulated in
// pending_end_tag (original case) is the appropriate end tag, i.e. matches
// the last start tag emitted (spec 13.2.5).
@(private = "file")
end_tag_matches :: proc(t: ^Tokenizer) -> bool {
	if len(t.pending_end_tag) != len(t.last_start_tag) {
		return false
	}
	for i in 0 ..< len(t.pending_end_tag) {
		if to_lower(t.pending_end_tag[i]) != t.last_start_tag[i] {
			return false
		}
	}
	return true
}

// append_pending_as_tag_name copies the accumulated end tag name into the
// tag token's name, lowercased.
@(private = "file")
append_pending_as_tag_name :: proc(t: ^Tokenizer) {
	for c in t.pending_end_tag {
		append(&t.tag_name, to_lower(c))
	}
	clear(&t.pending_end_tag)
}

// pending_equals reports whether the accumulated pending_end_tag bytes
// exactly match the given literal string. Used by the double-escape
// states to detect the "script" keyword.
@(private = "file")
pending_equals :: proc(t: ^Tokenizer, s: string) -> bool {
	if len(t.pending_end_tag) != len(s) do return false
	for i in 0 ..< len(s) {
		if t.pending_end_tag[i] != s[i] do return false
	}
	return true
}

// rawtext_data is the shared body of the RCDATA and RAWTEXT data states.
// It accumulates character data, switching to the given less-than-sign
// state on `<`. NUL is replaced with U+FFFD. When `decode_entities` is
// true (RCDATA), `&` begins a character reference; otherwise (RAWTEXT,
// script data) `&` is treated literally.
@(private = "file")
rawtext_data :: proc(
	t: ^Tokenizer,
	lt_state: State,
	decode_entities: bool,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	for {
		b, has := peek_byte(t)
		if !has {
			// EOF: flush any accumulated character data, then end-of-input.
			if flushed, ok := flush_character(t); ok {
				return flushed, true, true
			}
			return {}, false, false
		}
		if b == '<' {
			rawtext_on_lt(t, lt_state)
			return {}, false, true
		}
		if decode_entities && b == '&' {
			// Character reference: decode in the Character_Reference
			// sub-machine, then return to RCDATA.
			enter_character_reference(t, .RCDATA)
			return {}, false, true
		}
		if b == 0 {
			rawtext_consume_null(t)
			continue
		}
		// spec: 13.2.3.5 — CR and CRLF normalize to LF; a zero-copy run
		// cannot represent the rewritten byte, so switch to owned mode.
		if b == '\r' {
			char_owned_begin(t)
		}
		consumed, _ := consume(t)
		if t.char_owned {
			append(&t.char_buf, consumed)
		}
	}
}

// state_rcdata implements the "RCDATA" state (textarea, title). Unlike
// RAWTEXT/script data, RCDATA decodes character references.
state_rcdata :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return rawtext_data(t, .RCDATA_Less_Than_Sign, true)
}

// state_raw_text implements the "RAWTEXT" state (style, xmp, etc.).
state_raw_text :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return rawtext_data(t, .Raw_Text_Less_Than_Sign, false)
}

// state_plaintext implements the "PLAINTEXT" state: everything until EOF
// is character data (no `<` or `&` processing).
state_plaintext :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := peek_byte(t)
		if !has {
			if flushed, ok := flush_character(t); ok {
				return flushed, true, true
			}
			return {}, false, false
		}
		if b == 0 {
			rawtext_consume_null(t)
			continue
		}
		if b == '\r' {
			char_owned_begin(t)
		}
		consumed, _ := consume(t)
		if t.char_owned {
			append(&t.char_buf, consumed)
		}
	}
}

// rawtext_less_than_sign is the shared body of the RCDATA/RAWTEXT
// "less-than sign" states, entered after a `<` in raw text.
@(private = "file")
rawtext_less_than_sign :: proc(
	t: ^Tokenizer,
	end_tag_open_state: State,
	rawtext_state: State,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// EOF: append '<' as character data, reconsume(EOF) in rawtext.
		append_literal(t, '<')
		t.state = rawtext_state
		return {}, false, true
	}
	if b == '/' {
		clear(&t.pending_end_tag)
		t.state = end_tag_open_state
		return {}, false, true
	}
	// Anything else: append '<', reconsume in rawtext.
	append_literal(t, '<')
	reconsume(t)
	t.state = rawtext_state
	return {}, false, true
}

// rawtext_end_tag_open is the shared body of the RCDATA/RAWTEXT
// "end tag open" states, entered after `</` in raw text.
@(private = "file")
rawtext_end_tag_open :: proc(
	t: ^Tokenizer,
	end_tag_name_state: State,
	rawtext_state: State,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// EOF: append "</", reconsume(EOF) in rawtext.
		append_literal(t, '<')
		append_literal(t, '/')
		t.state = rawtext_state
		return {}, false, true
	}
	if is_ascii_letter(b) {
		clear(&t.pending_end_tag)
		append(&t.pending_end_tag, b)
		t.state = end_tag_name_state
		return {}, false, true
	}
	// Anything else: append "</", reconsume in rawtext.
	append_literal(t, '<')
	append_literal(t, '/')
	reconsume(t)
	t.state = rawtext_state
	return {}, false, true
}

// rawtext_end_tag_name is the shared body of the RCDATA/RAWTEXT
// "end tag name" states. It accumulates the closing tag name and, on a
// whitespace/`/`/`>` terminator, checks whether it matches the opening
// tag. On a match it flushes any pending character data and emits an
// End_Tag (or sets up attribute parsing). On a mismatch (or any other
// byte) it appends the literal `</name` text to the character buffer and
// returns to the raw-text data state.
@(private = "file")
rawtext_end_tag_name :: proc(
	t: ^Tokenizer,
	rawtext_state: State,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := peek_byte(t)
	if !has {
		// EOF: append "</name", reconsume(EOF) in rawtext.
		append_end_tag_text(t)
		t.state = rawtext_state
		return {}, false, true
	}
	if is_ascii_letter(b) {
		t.cursor += 1
		append(&t.pending_end_tag, b)
		return {}, false, true
	}

	// Determine whether this is an appropriate end tag.
	matched := false
	transition: State = .Data
	if is_html_whitespace(b) {
		if end_tag_matches(t) {
			matched = true
			transition = .Before_Attribute_Name
		}
	} else if b == '/' {
		if end_tag_matches(t) {
			matched = true
			transition = .Self_Closing_Start_Tag
		}
	} else if b == '>' {
		if end_tag_matches(t) {
			matched = true
			transition = .Data
		}
	}

	if matched {
		// Flush any accumulated character data before emitting the end tag.
		// The byte has not been consumed yet, so on the next call we re-enter
		// this state, re-evaluate the match (pending_end_tag is unchanged),
		// find no pending character data, and emit the end tag.
		if flushed, ok := flush_character(t); ok {
			return flushed, true, true
		}
		// No character data: consume the terminator byte and finalize.
		t.cursor += 1
		if transition == .Data {
			// `>`: emit the End_Tag and return to Data.
			reset_tag_buffers(t)
			t.is_end_tag = true
			append_pending_as_tag_name(t)
			return emit_tag(t), true, true
		}
		// whitespace or `/`: set up the end tag and continue parsing its
		// attributes (the tag is emitted later at `>`).
		reset_tag_buffers(t)
		t.is_end_tag = true
		append_pending_as_tag_name(t)
		t.state = transition
		t.char_start = t.cursor
		return {}, false, true
	}

	// No match: append "</name" as character data, reconsume in rawtext.
	append_end_tag_text(t)
	t.state = rawtext_state
	return {}, false, true
}

state_rcdata_less_than_sign :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	return rawtext_less_than_sign(t, .RCDATA_End_Tag_Open, .RCDATA)
}

state_rcdata_end_tag_open :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	return rawtext_end_tag_open(t, .RCDATA_End_Tag_Name, .RCDATA)
}

state_rcdata_end_tag_name :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	return rawtext_end_tag_name(t, .RCDATA)
}

state_raw_text_less_than_sign :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	return rawtext_less_than_sign(t, .Raw_Text_End_Tag_Open, .Raw_Text)
}

state_raw_text_end_tag_open :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	return rawtext_end_tag_open(t, .Raw_Text_End_Tag_Name, .Raw_Text)
}

state_raw_text_end_tag_name :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	return rawtext_end_tag_name(t, .Raw_Text)
}

// ---------------------------------------------------------------------------
// Script-data states
// ---------------------------------------------------------------------------
//
// Script data is a variant of RAWTEXT used for <script> elements. Like
// RAWTEXT it accumulates character data until a matching `</script>` end
// tag, but it additionally recognises the `<!--` ... `-->` escape
// mechanism: inside an escaped region a `</script>` is NOT treated as the
// closing tag until a matching `-->` exits escaped mode. This handles the
// common pattern of wrapping script contents in an HTML comment.
//
// The end-tag matching reuses the shared rawtext_end_tag_* helpers; only
// the less-than-sign state differs (it also handles `!` to enter the
// escape states). The double-escape states (Phase 4c, which handle
// `<script>` inside an escaped region) are not yet implemented: a `<`
// seen in escaped mode is treated as literal text.

// state_script_data implements the "Script data" state. It is identical
// to the RAWTEXT data state except that `<` transitions to
// Script_Data_Less_Than_Sign (which may begin an escape region).
state_script_data :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	return rawtext_data(t, .Script_Data_Less_Than_Sign, false)
}

// state_script_data_less_than_sign implements the "Script data less-than
// sign" state. Unlike the RCDATA/RAWTEXT variant, it handles both `/`
// (end-tag matching) and `!` (the start of a `<!--` escape region).
state_script_data_less_than_sign :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// EOF: append '<' as character data, reconsume(EOF) in Script_Data.
		append_literal(t, '<')
		t.state = .Script_Data
		return {}, false, true
	}
	if b == '/' {
		clear(&t.pending_end_tag)
		t.escaped_end_tag = false
		t.state = .Script_Data_End_Tag_Open
		return {}, false, true
	}
	if b == '!' {
		// Begin a potential `<!--` escape region.
		append_literal(t, '<')
		append_literal(t, '!')
		t.state = .Script_Data_Escape_Start
		return {}, false, true
	}
	// Anything else: append '<', reconsume in Script_Data.
	append_literal(t, '<')
	reconsume(t)
	t.state = .Script_Data
	return {}, false, true
}

// state_script_data_end_tag_open reuses the shared rawtext end-tag-open
// helper, returning to Script_Data on a mismatch.
state_script_data_end_tag_open :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	rs: State = .Script_Data
	if t.escaped_end_tag do rs = .Script_Data_Escaped
	return rawtext_end_tag_open(t, .Script_Data_End_Tag_Name, rs)
}

// state_script_data_end_tag_name reuses the shared rawtext end-tag-name
// helper, returning to Script_Data on a mismatch (or Script_Data_Escaped
// when entered from the escaped less-than-sign state).
state_script_data_end_tag_name :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	rs: State = .Script_Data
	if t.escaped_end_tag do rs = .Script_Data_Escaped
	return rawtext_end_tag_name(t, rs)
}

// state_script_data_escape_start: spec 13.2.5.18, entered after `<!` (both
// already emitted).
state_script_data_escape_start :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		t.state = .Script_Data
		return {}, false, true
	}
	if b == '-' {
		append_literal(t, '-')
		t.state = .Script_Data_Escape_Start_Dash
		return {}, false, true
	}
	reconsume(t)
	t.state = .Script_Data
	return {}, false, true
}

// state_script_data_escape_start_dash: spec 13.2.5.19.
state_script_data_escape_start_dash :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		t.state = .Script_Data
		return {}, false, true
	}
	if b == '-' {
		append_literal(t, '-')
		t.state = .Script_Data_Escaped_Dash_Dash
		return {}, false, true
	}
	reconsume(t)
	t.state = .Script_Data
	return {}, false, true
}

// script_eof flushes any pending character data at end of input
// (eof-in-script-html-comment-like-text: emit an end-of-file token).
@(private = "file")
script_eof :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	if flushed, ok := flush_character(t); ok {
		return flushed, true, true
	}
	perr_eof(t, .Eof_In_Script_Html_Comment_Like_Text)
	return {}, false, false
}

// state_script_data_escaped: spec 13.2.5.20. Every character is emitted as
// it is consumed; the dash states only decide what `-->` and `<` mean.
state_script_data_escaped :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := peek_byte(t)
		if !has {
			return script_eof(t)
		}
		switch b {
		case '-':
			t.cursor += 1
			append_literal(t, '-')
			t.state = .Script_Data_Escaped_Dash
			return {}, false, true
		case '<':
			t.cursor += 1
			t.state = .Script_Data_Escaped_Less_Than_Sign
			return {}, false, true
		case 0:
			rawtext_consume_null(t)
		case '\r':
			char_owned_begin(t)
			consumed, _ := consume(t)
			append(&t.char_buf, consumed)
		case:
			consumed, _ := consume(t)
			if t.char_owned {
				append(&t.char_buf, consumed)
			}
		}
	}
}

// state_script_data_escaped_dash: spec 13.2.5.21.
state_script_data_escaped_dash :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return script_eof(t)
	}
	switch b {
	case '-':
		append_literal(t, '-')
		t.state = .Script_Data_Escaped_Dash_Dash
	case '<':
		t.state = .Script_Data_Escaped_Less_Than_Sign
	case 0:
		reconsume(t)
		rawtext_consume_null(t)
		t.state = .Script_Data_Escaped
	case:
		append_literal(t, b)
		t.state = .Script_Data_Escaped
	}
	return {}, false, true
}

// state_script_data_escaped_dash_dash: spec 13.2.5.22.
state_script_data_escaped_dash_dash :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return script_eof(t)
	}
	switch b {
	case '-':
		append_literal(t, '-')
	case '<':
		t.state = .Script_Data_Escaped_Less_Than_Sign
	case '>':
		append_literal(t, '>')
		t.state = .Script_Data
	case 0:
		reconsume(t)
		rawtext_consume_null(t)
		t.state = .Script_Data_Escaped
	case:
		append_literal(t, b)
		t.state = .Script_Data_Escaped
	}
	return {}, false, true
}

// state_script_data_escaped_less_than_sign: spec 13.2.5.23.
state_script_data_escaped_less_than_sign :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		append_literal(t, '<')
		t.state = .Script_Data_Escaped
		return {}, false, true
	}
	if b == '/' {
		clear(&t.pending_end_tag)
		t.escaped_end_tag = true
		t.state = .Script_Data_End_Tag_Open
		return {}, false, true
	}
	if is_ascii_letter(b) {
		clear(&t.pending_end_tag)
		append_literal(t, '<')
		reconsume(t)
		t.state = .Script_Data_Double_Escape_Start
		return {}, false, true
	}
	append_literal(t, '<')
	reconsume(t)
	t.state = .Script_Data_Escaped
	return {}, false, true
}

// double_escape_switch: spec 13.2.5.26/31 — on a terminator, the temporary
// buffer decides between the escaped and double-escaped states; the
// terminator itself is emitted either way.
@(private = "file")
double_escape_switch :: proc(t: ^Tokenizer, b: byte, on_script: State, otherwise: State) {
	if pending_equals(t, "script") {
		t.state = on_script
	} else {
		t.state = otherwise
	}
	append_literal(t, b)
}

// state_script_data_double_escape_start: spec 13.2.5.26. Letters are
// emitted in their original case and lowercased into the temporary buffer.
state_script_data_double_escape_start :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		t.state = .Script_Data_Escaped
		return {}, false, true
	}
	switch {
	case is_html_whitespace(b), b == '/', b == '>':
		double_escape_switch(t, b, .Script_Data_Double_Escaped, .Script_Data_Escaped)
	case is_ascii_letter(b):
		append(&t.pending_end_tag, to_lower(b))
		append_literal(t, b)
	case:
		reconsume(t)
		t.state = .Script_Data_Escaped
	}
	return {}, false, true
}

// state_script_data_double_escaped: spec 13.2.5.27.
state_script_data_double_escaped :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := peek_byte(t)
		if !has {
			return script_eof(t)
		}
		switch b {
		case '-':
			t.cursor += 1
			append_literal(t, '-')
			t.state = .Script_Data_Double_Escaped_Dash
			return {}, false, true
		case '<':
			t.cursor += 1
			append_literal(t, '<')
			t.state = .Script_Data_Double_Escaped_Less_Than_Sign
			return {}, false, true
		case 0:
			rawtext_consume_null(t)
		case '\r':
			char_owned_begin(t)
			consumed, _ := consume(t)
			append(&t.char_buf, consumed)
		case:
			consumed, _ := consume(t)
			if t.char_owned {
				append(&t.char_buf, consumed)
			}
		}
	}
}

// state_script_data_double_escaped_dash: spec 13.2.5.28.
state_script_data_double_escaped_dash :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return script_eof(t)
	}
	switch b {
	case '-':
		append_literal(t, '-')
		t.state = .Script_Data_Double_Escaped_Dash_Dash
	case '<':
		append_literal(t, '<')
		t.state = .Script_Data_Double_Escaped_Less_Than_Sign
	case 0:
		reconsume(t)
		rawtext_consume_null(t)
		t.state = .Script_Data_Double_Escaped
	case:
		append_literal(t, b)
		t.state = .Script_Data_Double_Escaped
	}
	return {}, false, true
}

// state_script_data_double_escaped_dash_dash: spec 13.2.5.29.
state_script_data_double_escaped_dash_dash :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		return script_eof(t)
	}
	switch b {
	case '-':
		append_literal(t, '-')
	case '<':
		append_literal(t, '<')
		t.state = .Script_Data_Double_Escaped_Less_Than_Sign
	case '>':
		append_literal(t, '>')
		t.state = .Script_Data
	case 0:
		reconsume(t)
		rawtext_consume_null(t)
		t.state = .Script_Data_Double_Escaped
	case:
		append_literal(t, b)
		t.state = .Script_Data_Double_Escaped
	}
	return {}, false, true
}

// state_script_data_double_escaped_less_than_sign: spec 13.2.5.30.
state_script_data_double_escaped_less_than_sign :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		t.state = .Script_Data_Double_Escaped
		return {}, false, true
	}
	if b == '/' {
		clear(&t.pending_end_tag)
		append_literal(t, '/')
		t.state = .Script_Data_Double_Escape_End
		return {}, false, true
	}
	reconsume(t)
	t.state = .Script_Data_Double_Escaped
	return {}, false, true
}

// state_script_data_double_escape_end: spec 13.2.5.31.
state_script_data_double_escape_end :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		t.state = .Script_Data_Double_Escaped
		return {}, false, true
	}
	switch {
	case is_html_whitespace(b), b == '/', b == '>':
		double_escape_switch(t, b, .Script_Data_Escaped, .Script_Data_Double_Escaped)
	case is_ascii_letter(b):
		append(&t.pending_end_tag, to_lower(b))
		append_literal(t, b)
	case:
		reconsume(t)
		t.state = .Script_Data_Double_Escaped
	}
	return {}, false, true
}

// ---------------------------------------------------------------------------
// Character-reference (entity) states
// ---------------------------------------------------------------------------
//
// Entered from Data, RCDATA, or an attribute-value state on `&`. The
// `return_state` field records which state to resume in after decoding.
// Decoded text is routed to `char_buf` (Data/RCDATA, coalescing with the
// surrounding literal run) or `attr_value` (attribute-value states) by the
// append_char_ref / append_char_ref_codepoint helpers.

// state_character_reference implements the "Character reference" state,
// entered after `&` has been consumed. It dispatches to the numeric or
// named reference sub-machines, or treats `&` as a literal character.
state_character_reference :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := peek_byte(t)
	if !has {
		// EOF: '&' is literal, reconsume (EOF) in the return state.
		append_char_ref(t, "&")
		t.state = t.return_state
		return {}, false, true
	}
	if b == '#' {
		t.cursor += 1
		t.state = .Numeric_Character_Reference
		return {}, false, true
	}
	if is_ascii_letter(b) {
		// Reconsume the letter in the named-reference state.
		t.state = .Named_Character_Reference
		return {}, false, true
	}
	// Anything else: '&' is literal. Reconsume this byte in the return
	// state (it is processed as ordinary character data).
	append_char_ref(t, "&")
	t.state = t.return_state
	return {}, false, true
}

// state_named_character_reference: spec 13.2.5.78. Consumes the longest
// run of alphanumerics, then finds the longest table identifier that is a
// prefix of it. An identifier that requires a semicolon only matches when
// the ';' follows it; a legacy identifier matches without one, except in
// an attribute value when the next character is '=' or alphanumeric.
state_named_character_reference :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	name_start := t.cursor
	for {
		b, has := peek_byte(t)
		if !has || !is_ascii_alphanumeric(b) {
			break
		}
		t.cursor += 1
	}
	name := t.source[name_start:t.cursor]
	term, has_term := peek_byte(t)
	in_attribute := is_attr_return_state(t.return_state)

	for l := len(name); l > 0; l -= 1 {
		prefix := name[:l]
		replacement, found := NAMED_ENTITIES[prefix]
		if !found {
			continue
		}
		if l == len(name) && has_term && term == ';' {
			t.cursor = name_start + u32(l) + 1
			append_char_ref(t, replacement)
			t.state = t.return_state
			return {}, false, true
		}
		if prefix not_in LEGACY_ENTITIES {
			continue
		}
		// missing-semicolon-after-character-reference. For historical
		// reasons an attribute keeps the text verbatim when the reference
		// runs straight into '=' or an alphanumeric.
		next: byte
		if l < len(name) {
			next = name[l]
		} else if has_term {
			next = term
		}
		if in_attribute && (next == '=' || is_ascii_alphanumeric(next)) {
			// Flush "&" and let the return state consume the name verbatim.
			t.cursor = name_start
			append_char_ref(t, "&")
			t.state = t.return_state
			return {}, false, true
		}
		perr_at(t, .Missing_Semicolon_After_Character_Reference, name_start + u32(l))
		t.cursor = name_start + u32(l)
		append_char_ref(t, replacement)
		t.state = t.return_state
		return {}, false, true
	}
	// No match: flush the '&' and let the return state consume the name.
	t.cursor = name_start
	append_char_ref(t, "&")
	t.state = .Ambiguous_Ampersand
	return {}, false, true
}

// state_ambiguous_ampersand: spec 13.2.5.79. The '&' has been flushed; the
// alphanumerics are ordinary text for the return state, and a ';' is a
// parse error that is likewise reconsumed there.
state_ambiguous_ampersand :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	// The alphanumerics are ordinary text; a ';' right after them is an
	// unknown-named-character-reference parse error.
	for {
		b, has := peek_byte(t)
		if !has {
			break
		}
		if b == ';' {
			perr_at(t, .Unknown_Named_Character_Reference, t.cursor)
			break
		}
		if !is_ascii_alphanumeric(b) {
			break
		}
		t.cursor += 1
		if is_attr_return_state(t.return_state) {
			part_push(t, &t.cur_value, b)
		} else {
			append(&t.char_buf, b)
		}
	}
	t.state = t.return_state
	return {}, false, true
}

// flush_temp_char_ref flushes the "&#" / "&#x" temporary buffer verbatim
// (absence-of-digits-in-numeric-character-reference).
@(private = "file")
flush_temp_char_ref :: proc(t: ^Tokenizer) {
	perr_at(t, .Absence_Of_Digits_In_Numeric_Character_Reference, t.cursor)
	append_char_ref(t, string(t.pending_end_tag[:]))
	t.state = t.return_state
}

// state_numeric_character_reference: spec 13.2.5.80, entered after `&#`.
state_numeric_character_reference :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	clear(&t.pending_end_tag)
	append(&t.pending_end_tag, "&#")
	t.entity_codepoint = 0
	b, has := peek_byte(t)
	if has && (b == 'x' || b == 'X') {
		t.cursor += 1
		append(&t.pending_end_tag, b)
		t.state = .Hexadecimal_Character_Reference_Start
		return {}, false, true
	}
	if has && b >= '0' && b <= '9' {
		t.state = .Decimal_Character_Reference
		return {}, false, true
	}
	flush_temp_char_ref(t)
	return {}, false, true
}

// state_hexadecimal_character_reference_start: spec 13.2.5.81.
state_hexadecimal_character_reference_start :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := peek_byte(t)
	if has && hex_value(b) >= 0 {
		t.state = .Hexadecimal_Character_Reference
		return {}, false, true
	}
	flush_temp_char_ref(t)
	return {}, false, true
}

// state_hexadecimal_character_reference: spec 13.2.5.82.
state_hexadecimal_character_reference :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := peek_byte(t)
		if !has {
			perr_eof(t, .Missing_Semicolon_After_Character_Reference)
			break
		}
		v := hex_value(b)
		if v < 0 {
			if b == ';' {
				t.cursor += 1
			} else {
				perr_at(t, .Missing_Semicolon_After_Character_Reference, t.cursor)
			}
			break
		}
		t.cursor += 1
		if t.entity_codepoint < 0x110000 {
			t.entity_codepoint = t.entity_codepoint * 16 + u32(v)
		}
	}
	// A missing ';' is a parse error; the reference still decodes.
	t.state = .Numeric_Character_Reference_End
	return {}, false, true
}

// state_decimal_character_reference: spec 13.2.5.83.
state_decimal_character_reference :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	for {
		b, has := peek_byte(t)
		if !has {
			perr_eof(t, .Missing_Semicolon_After_Character_Reference)
			break
		}
		if b < '0' || b > '9' {
			if b == ';' {
				t.cursor += 1
			} else {
				perr_at(t, .Missing_Semicolon_After_Character_Reference, t.cursor)
			}
			break
		}
		t.cursor += 1
		if t.entity_codepoint < 0x110000 {
			t.entity_codepoint = t.entity_codepoint * 10 + u32(b - '0')
		}
	}
	t.state = .Numeric_Character_Reference_End
	return {}, false, true
}

// state_numeric_character_reference_end: spec 13.2.5.84.
state_numeric_character_reference_end :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	numeric_reference_errors(t, t.entity_codepoint)
	append_char_ref_codepoint(t, t.entity_codepoint)
	t.state = t.return_state
	return {}, false, true
}

// ---------------------------------------------------------------------------
// CDATA section states
// ---------------------------------------------------------------------------
//
// CDATA sections (`<![CDATA[...]]>`) are only valid in foreign content
// (SVG/MathML), but the tokenizer emits them regardless — the tree builder
// decides validity. The section text is accumulated in `char_buf` (owned
// mode, established on entry from Markup_Declaration_Open) so that NUL
// replacement and the `]]>` bracket backtracking can rewrite the run.
//
// The `]`s that may form the `]]>` terminator are consumed but NOT appended
// until it is clear they are not part of the terminator: CDATA_Section holds
// one pending `]`, CDATA_Section_Bracket holds two, and CDATA_Section_End
// discards them on `>` (terminator) or appends them on any other byte.

// numeric_reference_errors: spec 13.2.5.84 — the parse errors a numeric
// character reference's value can raise, at the position after it.
@(private = "file")
numeric_reference_errors :: proc(t: ^Tokenizer, cp: u32) {
	if !t.record_errors {
		return
	}
	switch {
	case cp == 0:
		perr_at(t, .Null_Character_Reference, t.cursor)
	case cp > 0x10FFFF:
		perr_at(t, .Character_Reference_Outside_Unicode_Range, t.cursor)
	case cp >= 0xD800 && cp <= 0xDFFF:
		perr_at(t, .Surrogate_Character_Reference, t.cursor)
	case is_noncharacter(cp):
		perr_at(t, .Noncharacter_Character_Reference, t.cursor)
	case cp == 0x0D || (is_control(cp) && !is_ascii_whitespace_cp(cp)):
		perr_at(t, .Control_Character_Reference, t.cursor)
	}
}

// is_noncharacter: Infra "noncharacter".
is_noncharacter :: proc(cp: u32) -> bool {
	if cp >= 0xFDD0 && cp <= 0xFDEF {
		return true
	}
	return cp <= 0x10FFFF && (cp & 0xFFFE) == 0xFFFE
}

// is_control: Infra "control" (C0 and C1 controls).
is_control :: proc(cp: u32) -> bool {
	return cp <= 0x1F || (cp >= 0x7F && cp <= 0x9F)
}

is_ascii_whitespace_cp :: proc(cp: u32) -> bool {
	return cp == 0x09 || cp == 0x0A || cp == 0x0C || cp == 0x0D || cp == 0x20
}

// state_cdata_section implements the "CDATA section" state, accumulating
// raw character data until `]` (potential terminator), NUL (replacement),
// or EOF.
state_cdata_section :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	// Entered directly (a tokenizer test's initial state) the run is not yet
	// owned; the bracket states rewrite it, so it must be.
	char_owned_begin(t)
	for {
		b, has := peek_byte(t)
		if !has {
			// spec: eof-in-cdata — emit accumulated data, then end-of-input.
			if flushed, ok := flush_character(t); ok {
				return flushed, true, true
			}
			perr_eof(t, .Eof_In_Cdata)
			return {}, false, false
		}
		if b == ']' {
			// Potential terminator: consume the ']' without appending it;
			// CDATA_Section_Bracket decides whether it is part of `]]>`.
			t.cursor += 1
			t.state = .CDATA_Section_Bracket
			return {}, false, true
		}
		// spec: 13.2.5.69 — NUL is left to the tree construction stage.
		consumed, _ := consume(t)
		append(&t.char_buf, consumed)
	}
}

// state_cdata_section_bracket implements the "CDATA section bracket"
// state, entered after a single `]` in CDATA. A second `]` proceeds to
// CDATA_Section_End; any other byte appends the pending `]` and reconsumes
// in CDATA_Section.
state_cdata_section_bracket :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// spec: anything else (EOF included) — emit the pending ']' and
		// reconsume in the CDATA section state, which then reports EOF.
		append(&t.char_buf, ']')
		t.state = .CDATA_Section
		return {}, false, true
	}
	switch b {
	case ']':
		t.state = .CDATA_Section_End
		return {}, false, true
	case:
		// Append the pending ']' and reconsume this byte in CDATA_Section.
		append(&t.char_buf, ']')
		reconsume(t)
		t.state = .CDATA_Section
		return {}, false, true
	}
}

// state_cdata_section_end implements the "CDATA section end" state,
// entered after `]]` in CDATA. A `>` closes the section (discarding the
// pending `]]`); another `]` appends one `]` and stays; any other byte
// appends `]]` and reconsumes in CDATA_Section.
state_cdata_section_end :: proc(
	t: ^Tokenizer,
) -> (
	tok: Token,
	has_token: bool,
	continue_loop: bool,
) {
	b, has := consume(t)
	if !has {
		// spec: anything else (EOF included) — emit the pending "]]" and
		// reconsume in the CDATA section state.
		append(&t.char_buf, "]]")
		t.state = .CDATA_Section
		return {}, false, true
	}
	switch b {
	case '>':
		// Close the CDATA section: emit accumulated character data and
		// return to Data.
		if flushed, ok := flush_character(t); ok {
			t.state = .Data
			t.char_start = t.cursor
			return flushed, true, true
		}
		// No accumulated data: transition to Data directly.
		t.state = .Data
		t.char_start = t.cursor
		return {}, false, true
	case ']':
		// Append one ']' and stay in CDATA_Section_End (the just-consumed
		// ']' becomes the new second pending ']').
		append(&t.char_buf, ']')
		return {}, false, true
	case:
		// Append the pending `]]` and reconsume in CDATA_Section.
		append(&t.char_buf, ']')
		append(&t.char_buf, ']')
		reconsume(t)
		t.state = .CDATA_Section
		return {}, false, true
	}
}

// ---------------------------------------------------------------------------
// Processing instruction states (spec 13.2.5.72 – 13.2.5.76)
// ---------------------------------------------------------------------------
//
// `<?target data?>` produces a Processing_Instruction token. The target is
// accumulated in pending_end_tag (the spec's temporary buffer) and the data
// in comment_data. An invalid target turns the whole thing into a bogus
// comment whose data starts with "?".

// emit_pi finalizes the current processing instruction token.
@(private = "file")
emit_pi :: proc(t: ^Tokenizer) -> Token {
	tok := Token {
		kind = .Processing_Instruction,
		name = string(t.pi_target[:]),
		text = string(t.comment_data[:]),
	}
	t.state = .Data
	t.char_start = t.cursor
	return tok
}

// pi_to_bogus_comment: spec "convert the temporary buffer to a comment",
// then reconsume in the bogus comment state.
@(private = "file")
pi_to_bogus_comment :: proc(t: ^Tokenizer) {
	clear(&t.comment_data)
	append(&t.comment_data, '?')
	append(&t.comment_data, ..t.pending_end_tag[:])
	reconsume(t)
	t.state = .Bogus_Comment
}

// state_processing_instruction_open: spec 13.2.5.72.
state_processing_instruction_open :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Processing_Instruction)
		return {}, false, false
	}
	if is_ascii_letter(b) || b == '_' {
		reconsume(t)
		t.state = .Processing_Instruction_Target
		return {}, false, true
	}
	perr(t, .Invalid_First_Character_Of_Processing_Instruction_Target)
	pi_to_bogus_comment(t)
	return {}, false, true
}

// state_processing_instruction_target: spec 13.2.5.73.
state_processing_instruction_target :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Processing_Instruction)
		return {}, false, false
	}
	switch {
	case is_html_whitespace(b), b == '?', b == '>':
		target := string(t.pending_end_tag[:])
		if equal_fold_ascii(target, "xml") || equal_fold_ascii(target, "xml-stylesheet") {
			perr(t, .Disallowed_Processing_Instruction_Target)
			pi_to_bogus_comment(t)
			return {}, false, true
		}
		clear(&t.pi_target)
		append(&t.pi_target, ..t.pending_end_tag[:])
		clear(&t.comment_data)
		reconsume(t)
		t.state = .After_Processing_Instruction_Target
	case is_ascii_alphanumeric(b), b == '-', b == '_':
		append(&t.pending_end_tag, b)
	case:
		perr(t, .Invalid_Processing_Instruction_Target)
		pi_to_bogus_comment(t)
	}
	return {}, false, true
}

// state_after_processing_instruction_target: spec 13.2.5.74.
state_after_processing_instruction_target :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Processing_Instruction)
		return {}, false, false
	}
	if is_html_whitespace(b) {
		return {}, false, true
	}
	reconsume(t)
	t.state = .Processing_Instruction_Data
	return {}, false, true
}

// state_processing_instruction_data: spec 13.2.5.75.
state_processing_instruction_data :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Processing_Instruction)
		return {}, false, false
	}
	switch b {
	case '?':
		t.state = .Processing_Instruction_Questionable
	case '>':
		return emit_pi(t), true, true
	case:
		append(&t.comment_data, b)
	}
	return {}, false, true
}

// state_processing_instruction_questionable: spec 13.2.5.76.
state_processing_instruction_questionable :: proc(t: ^Tokenizer) -> (tok: Token, has_token: bool, continue_loop: bool) {
	b, has := consume(t)
	if !has {
		perr_eof(t, .Eof_In_Processing_Instruction)
		return {}, false, false
	}
	if b == '>' {
		return emit_pi(t), true, true
	}
	append(&t.comment_data, '?')
	reconsume(t)
	t.state = .Processing_Instruction_Data
	return {}, false, true
}

// equal_fold_ascii compares two strings ASCII case-insensitively.
@(private = "file")
equal_fold_ascii :: proc(a: string, b: string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if to_lower(a[i]) != to_lower(b[i]) {
			return false
		}
	}
	return true
}
