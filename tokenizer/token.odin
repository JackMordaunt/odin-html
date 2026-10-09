package tokenizer

// Token_Kind classifies the high-level token produced by the tokenizer.
Token_Kind :: enum u8 {
	Character, // text run or decoded entity
	Start_Tag, // <div ...>
	End_Tag, // </div>
	Comment, // <!-- ... -->
	Doctype, // <!DOCTYPE ...>
	Processing_Instruction, // <?target data?>
	EOF, // end of input
}

// Token is a flat descriptor of a single token emitted by the
// tokenizer. Fields are only meaningful for the kind in question:
//
//   - Character: `text` holds the run (a source slice or a decoded buffer).
//   - Start_Tag/End_Tag: `name` is the (lowercased) tag name; `attrs`
//     and `self_closing` apply to Start_Tag only.
//   - Comment: `text` is the comment data.
//   - Doctype: `name`, `public_id`, `system_id`, `force_quirks`.
//
// A Token owns nothing. Every string either slices `source` (Character runs
// with `text_is_source` set) or borrows a tokenizer buffer that the next
// token reuses, so a consumer must copy whatever it keeps before calling
// next() again.
Token :: struct {
	kind:           Token_Kind,
	name:           string, // Start_Tag/End_Tag: lowercased tag name; Processing_Instruction: target
	text:           string, // Character: text run; Comment / Processing_Instruction: data
	attrs:          []Attribute, // Start_Tag only (borrows the tokenizer buffer)
	self_closing:   bool, // Start_Tag only
	public_id:      string, // Doctype only; "" when missing or empty
	system_id:      string, // Doctype only; "" when missing or empty
	has_public_id:  bool, // Doctype only: the identifier was present (even if empty)
	has_system_id:  bool, // Doctype only
	force_quirks:   bool, // Doctype only
	// text slices `source` (safe to keep as long as the source outlives the
	// Document); otherwise it borrows a tokenizer buffer.
	text_is_source: bool,
	// Start_Tag/End_Tag: byte offsets of the tag's '<' and of the byte after
	// its '>' in `source`, for error positions that span the tag.
	pos:            u32,
	end:            u32,
}

// Error_Code is a parse error of spec 13.2.2, named as the spec names it
// (see ERROR_NAMES). Tokenizer and input-stream errors are reported by the
// tokenizer; non-void-html-element-start-tag-with-trailing-solidus by the
// tree builder.
Error_Code :: enum u8 {
	Abrupt_Closing_Of_Empty_Comment,
	Abrupt_Doctype_Public_Identifier,
	Abrupt_Doctype_System_Identifier,
	Absence_Of_Digits_In_Numeric_Character_Reference,
	Cdata_In_Html_Content,
	Character_Reference_Outside_Unicode_Range,
	Control_Character_In_Input_Stream,
	Control_Character_Reference,
	Disallowed_Processing_Instruction_Target,
	Duplicate_Attribute,
	End_Tag_With_Attributes,
	End_Tag_With_Trailing_Solidus,
	Eof_Before_Tag_Name,
	Eof_In_Cdata,
	Eof_In_Comment,
	Eof_In_Doctype,
	Eof_In_Processing_Instruction,
	Eof_In_Script_Html_Comment_Like_Text,
	Eof_In_Tag,
	Incorrectly_Closed_Comment,
	Incorrectly_Opened_Comment,
	Invalid_Character_Sequence_After_Doctype_Name,
	Invalid_First_Character_Of_Processing_Instruction_Target,
	Invalid_First_Character_Of_Tag_Name,
	Invalid_Processing_Instruction_Target,
	Missing_Attribute_Value,
	Missing_Doctype_Name,
	Missing_Doctype_Public_Identifier,
	Missing_Doctype_System_Identifier,
	Missing_End_Tag_Name,
	Missing_Quote_Before_Doctype_Public_Identifier,
	Missing_Quote_Before_Doctype_System_Identifier,
	Missing_Semicolon_After_Character_Reference,
	Missing_Whitespace_After_Doctype_Public_Keyword,
	Missing_Whitespace_After_Doctype_System_Keyword,
	Missing_Whitespace_Before_Doctype_Name,
	Missing_Whitespace_Between_Attributes,
	Missing_Whitespace_Between_Doctype_Public_And_System_Identifiers,
	Nested_Comment,
	Non_Void_Html_Element_Start_Tag_With_Trailing_Solidus,
	Noncharacter_Character_Reference,
	Noncharacter_In_Input_Stream,
	Null_Character_Reference,
	Surrogate_Character_Reference,
	Surrogate_In_Input_Stream,
	Unexpected_Character_After_Doctype_System_Identifier,
	Unexpected_Character_In_Attribute_Name,
	Unexpected_Character_In_Unquoted_Attribute_Value,
	Unexpected_Equals_Sign_Before_Attribute_Name,
	Unexpected_Null_Character,
	Unexpected_Solidus_In_Tag,
	Unknown_Named_Character_Reference,
}

// ERROR_NAMES are the spec's codes for Error_Code.
ERROR_NAMES :: [Error_Code]string {
	.Abrupt_Closing_Of_Empty_Comment                                  = "abrupt-closing-of-empty-comment",
	.Abrupt_Doctype_Public_Identifier                                 = "abrupt-doctype-public-identifier",
	.Abrupt_Doctype_System_Identifier                                 = "abrupt-doctype-system-identifier",
	.Absence_Of_Digits_In_Numeric_Character_Reference                 = "absence-of-digits-in-numeric-character-reference",
	.Cdata_In_Html_Content                                            = "cdata-in-html-content",
	.Character_Reference_Outside_Unicode_Range                        = "character-reference-outside-unicode-range",
	.Control_Character_In_Input_Stream                                = "control-character-in-input-stream",
	.Control_Character_Reference                                      = "control-character-reference",
	.Disallowed_Processing_Instruction_Target                         = "disallowed-processing-instruction-target",
	.Duplicate_Attribute                                              = "duplicate-attribute",
	.End_Tag_With_Attributes                                          = "end-tag-with-attributes",
	.End_Tag_With_Trailing_Solidus                                    = "end-tag-with-trailing-solidus",
	.Eof_Before_Tag_Name                                              = "eof-before-tag-name",
	.Eof_In_Cdata                                                     = "eof-in-cdata",
	.Eof_In_Comment                                                   = "eof-in-comment",
	.Eof_In_Doctype                                                   = "eof-in-doctype",
	.Eof_In_Processing_Instruction                                    = "eof-in-processing-instruction",
	.Eof_In_Script_Html_Comment_Like_Text                             = "eof-in-script-html-comment-like-text",
	.Eof_In_Tag                                                       = "eof-in-tag",
	.Incorrectly_Closed_Comment                                       = "incorrectly-closed-comment",
	.Incorrectly_Opened_Comment                                       = "incorrectly-opened-comment",
	.Invalid_Character_Sequence_After_Doctype_Name                    = "invalid-character-sequence-after-doctype-name",
	.Invalid_First_Character_Of_Processing_Instruction_Target         = "invalid-first-character-of-processing-instruction-target",
	.Invalid_First_Character_Of_Tag_Name                              = "invalid-first-character-of-tag-name",
	.Invalid_Processing_Instruction_Target                            = "invalid-processing-instruction-target",
	.Missing_Attribute_Value                                          = "missing-attribute-value",
	.Missing_Doctype_Name                                             = "missing-doctype-name",
	.Missing_Doctype_Public_Identifier                                = "missing-doctype-public-identifier",
	.Missing_Doctype_System_Identifier                                = "missing-doctype-system-identifier",
	.Missing_End_Tag_Name                                             = "missing-end-tag-name",
	.Missing_Quote_Before_Doctype_Public_Identifier                   = "missing-quote-before-doctype-public-identifier",
	.Missing_Quote_Before_Doctype_System_Identifier                   = "missing-quote-before-doctype-system-identifier",
	.Missing_Semicolon_After_Character_Reference                      = "missing-semicolon-after-character-reference",
	.Missing_Whitespace_After_Doctype_Public_Keyword                  = "missing-whitespace-after-doctype-public-keyword",
	.Missing_Whitespace_After_Doctype_System_Keyword                  = "missing-whitespace-after-doctype-system-keyword",
	.Missing_Whitespace_Before_Doctype_Name                           = "missing-whitespace-before-doctype-name",
	.Missing_Whitespace_Between_Attributes                            = "missing-whitespace-between-attributes",
	.Missing_Whitespace_Between_Doctype_Public_And_System_Identifiers = "missing-whitespace-between-doctype-public-and-system-identifiers",
	.Nested_Comment                                                   = "nested-comment",
	.Non_Void_Html_Element_Start_Tag_With_Trailing_Solidus            = "non-void-html-element-start-tag-with-trailing-solidus",
	.Noncharacter_Character_Reference                                 = "noncharacter-character-reference",
	.Noncharacter_In_Input_Stream                                     = "noncharacter-in-input-stream",
	.Null_Character_Reference                                         = "null-character-reference",
	.Surrogate_Character_Reference                                    = "surrogate-character-reference",
	.Surrogate_In_Input_Stream                                        = "surrogate-in-input-stream",
	.Unexpected_Character_After_Doctype_System_Identifier             = "unexpected-character-after-doctype-system-identifier",
	.Unexpected_Character_In_Attribute_Name                           = "unexpected-character-in-attribute-name",
	.Unexpected_Character_In_Unquoted_Attribute_Value                 = "unexpected-character-in-unquoted-attribute-value",
	.Unexpected_Equals_Sign_Before_Attribute_Name                     = "unexpected-equals-sign-before-attribute-name",
	.Unexpected_Null_Character                                        = "unexpected-null-character",
	.Unexpected_Solidus_In_Tag                                        = "unexpected-solidus-in-tag",
	.Unknown_Named_Character_Reference                                = "unknown-named-character-reference",
}

// Parse_Error is one reported parse error. `offset` is the byte offset in
// the source of the input character being processed when the error was
// detected (len(source) for EOF); `end` is the offset past the offending
// span for range errors, or 0 for a single position.
Parse_Error :: struct {
	code:   Error_Code,
	offset: u32,
	end:    u32,
}

// Attribute is a single name/value pair on a start tag. `value` is ""
// for boolean attributes (e.g. <input disabled>).
//
// The *_is_source flags say whether that half slices `source` (the common
// case: nothing needed rewriting) or borrows the tokenizer's per-tag buffer,
// which the next tag overwrites. A consumer that keeps an attribute must
// copy the halves that are not source-backed.
Attribute :: struct {
	name:            string,
	value:           string, // "" for boolean attributes
	name_is_source:  bool,
	value_is_source: bool,
}
