package tokenizer

// Token_Kind classifies the high-level token produced by the tokenizer.
Token_Kind :: enum u8 {
	Character, // text run or decoded entity
	Start_Tag, // <div ...>
	End_Tag, // </div>
	Comment, // <!-- ... -->
	Doctype, // <!DOCTYPE ...>
	EOF, // end of input
}

Token :: struct {
	kind:         Token_Kind,
	name:         string, // Start_Tag/End_Tag: lowercased tag name
	text:         string, // Character: text run; Comment: data
	attrs:        []Attribute, // Start_Tag only (borrows the tokenizer buffer)
	self_closing: bool, // Start_Tag only
	public_id:    string, // Doctype only
	system_id:    string, // Doctype only
	force_quirks: bool, // Doctype only
	// text slices `source` (safe to keep as long as the source outlives the
	// Document); otherwise it borrows a tokenizer buffer.
	text_is_source: bool,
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
