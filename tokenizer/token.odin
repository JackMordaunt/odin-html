package tokenizer

// Token_Kind classifies the high-level token produced by the tokenizer.
Token_Kind :: enum u8 {
	Character, // text run or decoded entity
	Start_Tag, // <div ...>
	End_Tag,   // </div>
	Comment,   // <!-- ... -->
	Doctype,   // <!DOCTYPE ...>
	EOF,       // end of input
}

// Attribute is a single name/value pair on a start tag. `value` is ""
// for boolean attributes (e.g. <input disabled>).
Attribute :: struct {
	name:  string,
	value: string, // "" for boolean attributes
}

// Token is a flat descriptor of a single token emitted by the
// tokenizer. Fields are only meaningful for the kind in question:
//
//   - Character: `text` holds the run (a source slice or decoded buffer).
//   - Start_Tag/End_Tag: `name` is the (lowercased) tag name; `attrs`
//     and `self_closing` apply to Start_Tag only.
//   - Comment: `text` is the comment data.
//   - Doctype: `name`, `public_id`, `system_id`, `force_quirks`.
// token_delete frees the owned strings on a Token. Called by the parser
// after it has copied the fields it needs into the Document, or by test
// harnesses after serializing a token. Fields that were transferred to
// the Document (nullified by the caller) are skipped.
//
// Ownership rules:
//   - name:        always a clone (clone_string). Freed unless empty.
//   - text:        a source slice (text_owned == false, NOT freed) or a
//                  clone (text_owned == true, freed).
//   - attrs:       a []Attribute allocated by emit_tag. The Attribute
//                  name/value strings are clones. Freed unless nil.
//   - public_id:   always a clone. Freed unless empty.
//   - system_id:   always a clone. Freed unless empty.
token_delete :: proc(tok: ^Token) {
	if tok.name != "" {
		delete(tok.name)
		tok.name = ""
	}
	if tok.text_owned && tok.text != "" {
		delete(tok.text)
		tok.text = ""
	}
	if tok.public_id != "" {
		delete(tok.public_id)
		tok.public_id = ""
	}
	if tok.system_id != "" {
		delete(tok.system_id)
		tok.system_id = ""
	}
	if tok.attrs != nil {
		for i in 0 ..< len(tok.attrs) {
			if tok.attrs[i].name != "" {
				delete(tok.attrs[i].name)
			}
			if tok.attrs[i].value != "" {
				delete(tok.attrs[i].value)
			}
		}
		delete(tok.attrs)
		tok.attrs = nil
	}
	tok.text_owned = false
}

Token :: struct {
	kind:         Token_Kind,
	name:         string,      // Start_Tag/End_Tag: lowercased tag name
	text:         string,      // Character: text run; Comment: data
	attrs:        []Attribute, // Start_Tag only (owned by tokenizer arena)
	self_closing: bool,        // Start_Tag only
	public_id:    string,      // Doctype only
	system_id:    string,      // Doctype only
	force_quirks: bool,        // Doctype only
	text_owned:   bool,        // true when text is a clone (not a source slice)
}
