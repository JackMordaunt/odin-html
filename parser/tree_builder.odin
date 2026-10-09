package parser

/*
	Tree construction: the insertion modes (HTML §13.2.6.4), the rules for
	foreign content (§13.2.6.5), the tree construction dispatcher (§13.2.6),
	and the adoption agency algorithm (§13.2.6.4.7).

	One proc per insertion mode, named after it. Section references are to
	https://html.spec.whatwg.org/multipage/parsing.html.

	The tokenizer batches consecutive characters into one token. Rules that
	distinguish whitespace from other characters split the run at the first
	non-whitespace byte and reprocess the remainder; that is equivalent to
	per-character processing because every such rule ignores or inserts the
	whitespace and then switches mode on the first other character.
*/

import "../tokenizer"
import "core:strings"

// run drives the tokenizer to EOF, dispatching every token.
run :: proc(b: ^Builder) {
	for !b.stopped {
		// spec: 13.2.5.42 — the tokenizer needs to know whether a CDATA
		// section may start, i.e. whether the adjusted current node is a
		// foreign element.
		b.tok.cdata_allowed = len(b.open) > 0 && b.nodes[adjusted_current_node(b)].namespace != .HTML
		tok, ok := tokenizer.next(b.tok)
		if !ok {
			tok = tokenizer.Token{kind = .EOF}
		}
		self_closing := tok.kind == .Start_Tag && tok.self_closing
		b.self_closing_acknowledged = false
		process_token(b, &tok)
		if self_closing && !b.self_closing_acknowledged && b.record_errors {
			// spec: 13.2.5 — a self-closing flag on a non-void HTML element's
			// start tag is never acknowledged.
			append(
				&b.errors,
				tokenizer.Parse_Error {
					code = .Non_Void_Html_Element_Start_Tag_With_Trailing_Solidus,
					offset = tok.pos,
					end = tok.end,
				},
			)
		}
		if tok.kind == .EOF {
			break
		}
	}
	flush_pending_text(b)
	if b.fragment {
		finish_fragment(b)
	}
}

// stop_parsing: spec 13.2.7 "stop parsing", as far as a tree builder
// without scripts is concerned.
stop_parsing :: proc(b: ^Builder) {
	b.stopped = true
}

// process_token is the tree construction dispatcher (spec 13.2.6).
process_token :: proc(b: ^Builder, tok: ^tokenizer.Token) {
	// spec: 13.2.6.4.7 <pre>/<listing>/<textarea> — "if the next token is a
	// U+000A LINE FEED character token, ignore that token".
	if b.skip_next_lf {
		b.skip_next_lf = false
		if tok.kind == .Character && len(tok.text) > 0 && tok.text[0] == '\n' {
			tok.text = tok.text[1:]
			if len(tok.text) == 0 {
				return
			}
		}
	}

	tag := NO_NAME_ID
	#partial switch tok.kind {
	case .Start_Tag:
		tag = tag_for_token(b, tok.name)
	case .End_Tag:
		tag = lookup_tag(b, tok.name)
	}

	if len(b.open) == 0 {
		process_html(b, b.mode, tok, tag)
		return
	}
	acn := adjusted_current_node(b)
	html_rules := false
	switch {
	case b.nodes[acn].namespace == .HTML:
		html_rules = true
	case tok.kind == .EOF:
		html_rules = true
	case is_mathml_text_integration_point(b, acn):
		if tok.kind == .Character {
			html_rules = true
		} else if tok.kind == .Start_Tag && tag != u32(Tag.mglyph) && tag != u32(Tag.malignmark) {
			html_rules = true
		}
	case is_ns_in(b, acn, .MathML, Tag_Set{.annotation_xml}) && tok.kind == .Start_Tag && tag == u32(Tag.svg):
		html_rules = true
	}
	if !html_rules && is_html_integration_point(b, acn) && (tok.kind == .Start_Tag || tok.kind == .Character) {
		html_rules = true
	}
	if html_rules {
		process_html(b, b.mode, tok, tag)
	} else {
		foreign_content(b, tok, tag)
	}
}

// process_html applies the rules of `mode` to the token ("using the rules
// for" some other mode calls this directly and leaves b.mode alone).
process_html :: proc(b: ^Builder, mode: Insertion_Mode, tok: ^tokenizer.Token, tag: u32) {
	switch mode {
	case .Initial:
		mode_initial(b, tok, tag)
	case .Before_HTML:
		mode_before_html(b, tok, tag)
	case .Before_Head:
		mode_before_head(b, tok, tag)
	case .In_Head:
		mode_in_head(b, tok, tag)
	case .In_Head_Noscript:
		mode_in_head_noscript(b, tok, tag)
	case .After_Head:
		mode_after_head(b, tok, tag)
	case .In_Body:
		mode_in_body(b, tok, tag)
	case .Text:
		mode_text(b, tok, tag)
	case .In_Table:
		mode_in_table(b, tok, tag)
	case .In_Table_Text:
		mode_in_table_text(b, tok, tag)
	case .In_Caption:
		mode_in_caption(b, tok, tag)
	case .In_Column_Group:
		mode_in_column_group(b, tok, tag)
	case .In_Table_Body:
		mode_in_table_body(b, tok, tag)
	case .In_Row:
		mode_in_row(b, tok, tag)
	case .In_Cell:
		mode_in_cell(b, tok, tag)
	case .In_Template:
		mode_in_template(b, tok, tag)
	case .After_Body:
		mode_after_body(b, tok, tag)
	case .In_Frameset:
		mode_in_frameset(b, tok, tag)
	case .After_Frameset:
		mode_after_frameset(b, tok, tag)
	case .After_After_Body:
		mode_after_after_body(b, tok, tag)
	case .After_After_Frameset:
		mode_after_after_frameset(b, tok, tag)
	}
}

// reprocess re-dispatches the token through the dispatcher (spec:
// "reprocess the token").
reprocess :: #force_inline proc(b: ^Builder, tok: ^tokenizer.Token) {
	process_token(b, tok)
}

// split_leading_space splits a character run into its ASCII-whitespace
// prefix and the remainder.
split_leading_space :: proc(text: string) -> (ws: string, rest: string) {
	i := 0
	for i < len(text) && is_space(text[i]) {
		i += 1
	}
	return text[:i], text[i:]
}

// strip_nul removes U+0000 bytes from a run, returning the run unchanged
// when it has none (spec: "A character token that is U+0000 NULL: ignore").
strip_nul :: proc(b: ^Builder, text: string) -> (out: string, is_source_still: bool) {
	if strings.index_byte(text, 0) < 0 {
		return text, true
	}
	clear(&b.scratch)
	for i in 0 ..< len(text) {
		if text[i] != 0 {
			append(&b.scratch, text[i])
		}
	}
	return string(b.scratch[:]), false
}

// replace_nul replaces U+0000 bytes with U+FFFD (spec 13.2.6.5).
replace_nul :: proc(b: ^Builder, text: string) -> (out: string, is_source_still: bool) {
	if strings.index_byte(text, 0) < 0 {
		return text, true
	}
	clear(&b.scratch)
	for i in 0 ..< len(text) {
		if text[i] != 0 {
			append(&b.scratch, text[i])
		} else {
			append(&b.scratch, "�")
		}
	}
	return string(b.scratch[:]), false
}

// strip_non_space keeps only the ASCII whitespace bytes of a run.
strip_non_space :: proc(b: ^Builder, text: string) -> (out: string, unchanged: bool) {
	if is_all_space(text) {
		return text, true
	}
	clear(&b.scratch)
	for i in 0 ..< len(text) {
		if is_space(text[i]) {
			append(&b.scratch, text[i])
		}
	}
	return string(b.scratch[:]), false
}

// insert_whitespace_only inserts the whitespace characters of a run and
// drops the others (the frameset modes' character rules).
insert_whitespace_only :: proc(b: ^Builder, text: string, is_source: bool) {
	ws, unchanged := strip_non_space(b, text)
	insert_text(b, ws, is_source && unchanged)
}

// is_start :: tok is a start tag named `t`.
is_start :: #force_inline proc(tok: ^tokenizer.Token, tag: u32, t: Tag) -> bool {
	return tok.kind == .Start_Tag && tag == u32(t)
}

is_end :: #force_inline proc(tok: ^tokenizer.Token, tag: u32, t: Tag) -> bool {
	return tok.kind == .End_Tag && tag == u32(t)
}

// generic_raw_text: spec 13.2.6.2, the generic raw text / RCDATA element
// parsing algorithms.
generic_raw_text :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32, state: tokenizer.State) {
	insert_html_element(b, tag, tok.attrs)
	b.tok.state = state
	b.original_mode = b.mode
	b.mode = .Text
}

// reset_insertion_mode: spec 13.2.4.1 "reset the insertion mode
// appropriately".
reset_insertion_mode :: proc(b: ^Builder) {
	last := false
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		node := b.open[i]
		if i == 0 {
			last = true
			if b.fragment {
				node = b.context_element
			}
		}
		if b.nodes[node].namespace != .HTML {
			if last {
				b.mode = .In_Body
				return
			}
			continue
		}
		#partial switch Tag(b.nodes[node].name_id) {
		case .td, .th:
			if !last {
				b.mode = .In_Cell
				return
			}
		case .tr:
			b.mode = .In_Row
			return
		case .tbody, .thead, .tfoot:
			b.mode = .In_Table_Body
			return
		case .caption:
			b.mode = .In_Caption
			return
		case .colgroup:
			b.mode = .In_Column_Group
			return
		case .table:
			b.mode = .In_Table
			return
		case .template:
			b.mode = b.template_modes[len(b.template_modes) - 1]
			return
		case .head:
			if !last {
				b.mode = .In_Head
				return
			}
		case .body:
			b.mode = .In_Body
			return
		case .frameset:
			b.mode = .In_Frameset
			return
		case .html:
			if b.head < 0 {
				b.mode = .Before_Head
			} else {
				b.mode = .After_Head
			}
			return
		case:
		}
		if last {
			b.mode = .In_Body
			return
		}
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.4.1 The "initial" insertion mode
// ---------------------------------------------------------------------------

mode_initial :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		// spec: whitespace — ignore the token.
		_, rest := split_leading_space(tok.text)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		// spec: insert as the last child of the Document.
		insert_comment_or_pi(b, tok, b.document)
		return
	case .Doctype:
		// spec: create a doctype and append it if the Document has neither a
		// DocumentType nor an element child.
		name := strings.clone(tok.name, b.allocator) or_else ""
		ref := new_node(b, Node{kind = .Doctype, text = name})
		if b.nodes[b.document].first_child < 0 {
			append_child(b, b.document, ref)
			b.doctype_idx = ref
			b.doctype_public = keep(b, tok.public_id, false)
			b.doctype_system = keep(b, tok.system_id, false)
		}
		// spec: quirks / limited-quirks conditions.
		b.quirks_mode = compute_quirks_mode(tok.name, tok.public_id, tok.system_id, tok.force_quirks)
		b.mode = .Before_HTML
		return
	case .Start_Tag, .End_Tag, .EOF:
	}
	// spec: anything else — parse error; set the Document to quirks mode,
	// switch to "before html", reprocess.
	b.quirks_mode = .Quirks
	b.mode = .Before_HTML
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.2 The "before html" insertion mode
// ---------------------------------------------------------------------------

mode_before_html :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Doctype:
		return
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok, b.document)
		return
	case .Character:
		_, rest := split_leading_space(tok.text)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Start_Tag:
		if tag == u32(Tag.html) {
			// spec: create an element for the token, append it to the
			// Document, put it in the stack of open elements.
			ref := create_element(b, tag, .HTML, tok.attrs, .None)
			append_child(b, b.document, ref)
			push_open(b, ref)
			b.mode = .Before_Head
			return
		}
	case .End_Tag:
		// spec: head/body/html/br act as anything else; other end tags are
		// ignored.
		if !tag_in(tag, Tag_Set{.head, .body, .html, .br}) {
			return
		}
	case .EOF:
	}
	// spec: anything else — create an html element, append it, push it,
	// switch to "before head", reprocess.
	ref := create_element(b, u32(Tag.html), .HTML, nil, .None)
	append_child(b, b.document, ref)
	push_open(b, ref)
	b.mode = .Before_Head
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.3 The "before head" insertion mode
// ---------------------------------------------------------------------------

mode_before_head :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		_, rest := split_leading_space(tok.text)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
		return
	case .Doctype:
		return
	case .Start_Tag:
		if tag == u32(Tag.html) {
			mode_in_body(b, tok, tag)
			return
		}
		if tag == u32(Tag.head) {
			b.head = insert_html_element(b, tag, tok.attrs)
			b.mode = .In_Head
			return
		}
	case .End_Tag:
		if !tag_in(tag, Tag_Set{.head, .body, .html, .br}) {
			return
		}
	case .EOF:
	}
	// spec: anything else — insert a head element with no attributes.
	b.head = insert_html_element(b, u32(Tag.head))
	b.mode = .In_Head
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.4 The "in head" insertion mode
// ---------------------------------------------------------------------------

mode_in_head :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		ws, rest := split_leading_space(tok.text)
		insert_text(b, ws, tok.text_is_source)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
		return
	case .Doctype:
		return
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
			return
		case tag_in(tag, Tag_Set{.base, .basefont, .bgsound, .link}):
			// spec: insert, then immediately pop; acknowledge self-closing.
			insert_html_element(b, tag, tok.attrs)
			pop_open(b)
			acknowledge_self_closing(b)
			return
		case tag == u32(Tag.meta):
			insert_html_element(b, tag, tok.attrs)
			pop_open(b)
			acknowledge_self_closing(b)
			meta_charset(b, tok.attrs)
			return
		case tag == u32(Tag.title):
			generic_raw_text(b, tok, tag, .RCDATA)
			return
		case tag == u32(Tag.noscript) && b.scripting, tag == u32(Tag.noframes), tag == u32(Tag.style):
			generic_raw_text(b, tok, tag, .Raw_Text)
			return
		case tag == u32(Tag.noscript):
			insert_html_element(b, tag, tok.attrs)
			b.mode = .In_Head_Noscript
			return
		case tag == u32(Tag.script):
			// spec: create the element at the appropriate place, push it,
			// switch the tokenizer to script data, switch to "text".
			insert_html_element(b, tag, tok.attrs)
			b.tok.state = .Script_Data
			b.original_mode = b.mode
			b.mode = .Text
			return
		case tag == u32(Tag.template):
			// spec: marker, frameset-ok off, "in template" pushed, insert.
			append(&b.afe, AFE_MARKER)
			b.frameset_ok = false
			b.mode = .In_Template
			append(&b.template_modes, Insertion_Mode.In_Template)
			insert_html_element(b, tag, tok.attrs)
			return
		case tag == u32(Tag.head):
			return
		}
	case .End_Tag:
		switch {
		case tag == u32(Tag.head):
			pop_open(b)
			b.mode = .After_Head
			return
		case tag == u32(Tag.template):
			end_template(b)
			return
		case !tag_in(tag, Tag_Set{.body, .html, .br}):
			return
		}
	case .EOF:
	}
	// spec: anything else — pop the head element, switch to "after head",
	// reprocess.
	pop_open(b)
	b.mode = .After_Head
	reprocess(b, tok)
}

// meta_charset: spec 13.2.6.4.4 <meta> — with a tentative confidence, a
// charset attribute, or an http-equiv=Content-Type content attribute that
// yields an encoding, changes the encoding (spec 13.2.3.4).
meta_charset :: proc(b: ^Builder, attrs: []tokenizer.Attribute) {
	if b.confidence != .Tentative {
		return
	}
	if label, ok := token_attr_value(attrs, "charset"); ok {
		if enc, found := get_encoding(label); found {
			change_encoding(b, enc)
		}
		return
	}
	equiv, has_equiv := token_attr_value(attrs, "http-equiv")
	content, has_content := token_attr_value(attrs, "content")
	if has_equiv && has_content && equal_fold_ascii(equiv, "content-type") {
		if enc, found := extract_meta_encoding(content); found {
			change_encoding(b, enc)
		}
	}
}

// change_encoding: spec 13.2.3.4 "change the encoding".
change_encoding :: proc(b: ^Builder, new_encoding: Encoding) {
	// step 1
	if b.encoding == .UTF_16BE || b.encoding == .UTF_16LE {
		b.confidence = .Certain
		return
	}
	enc := new_encoding
	// steps 2–3
	if enc == .UTF_16BE || enc == .UTF_16LE {
		enc = .UTF_8
	}
	if enc == .X_User_Defined {
		enc = .Windows_1252
	}
	// step 4
	if enc == b.encoding {
		b.confidence = .Certain
		return
	}
	// step 6: re-parse from memory with the new encoding (parse_bytes).
	b.restart_encoding = enc
	stop_parsing(b)
}

// end_template: spec 13.2.6.4.4, "an end tag whose tag name is template".
end_template :: proc(b: ^Builder) {
	if !has_open_tag(b, .template) {
		return
	}
	generate_implied_end_tags_thoroughly(b)
	pop_until_tag(b, .template)
	clear_afe_to_marker(b)
	pop(&b.template_modes)
	reset_insertion_mode(b)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.5 The "in head noscript" insertion mode
// ---------------------------------------------------------------------------

mode_in_head_noscript :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Doctype:
		return
	case .Character:
		ws, rest := split_leading_space(tok.text)
		insert_text(b, ws, tok.text_is_source)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		mode_in_head(b, tok, tag)
		return
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
			return
		case tag_in(tag, Tag_Set{.basefont, .bgsound, .link, .meta, .noframes, .style}):
			mode_in_head(b, tok, tag)
			return
		case tag_in(tag, Tag_Set{.head, .noscript}):
			return
		}
	case .End_Tag:
		switch {
		case tag == u32(Tag.noscript):
			pop_open(b)
			b.mode = .In_Head
			return
		case tag != u32(Tag.br):
			return
		}
	case .EOF:
	}
	// spec: anything else — parse error; pop the noscript element, switch to
	// "in head", reprocess.
	pop_open(b)
	b.mode = .In_Head
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.6 The "after head" insertion mode
// ---------------------------------------------------------------------------

mode_after_head :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		ws, rest := split_leading_space(tok.text)
		insert_text(b, ws, tok.text_is_source)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
		return
	case .Doctype:
		return
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
			return
		case tag == u32(Tag.body):
			insert_html_element(b, tag, tok.attrs)
			b.frameset_ok = false
			b.mode = .In_Body
			return
		case tag == u32(Tag.frameset):
			insert_html_element(b, tag, tok.attrs)
			b.mode = .In_Frameset
			return
		case tag_in(tag, HEAD_START):
			// spec: parse error; push the head element, use the "in head"
			// rules, then remove it from the stack.
			push_open(b, b.head)
			mode_in_head(b, tok, tag)
			remove_from_open(b, b.head)
			return
		case tag == u32(Tag.head):
			return
		}
	case .End_Tag:
		switch {
		case tag == u32(Tag.template):
			mode_in_head(b, tok, tag)
			return
		case !tag_in(tag, Tag_Set{.body, .html, .br}):
			return
		}
	case .EOF:
	}
	// spec: anything else — insert a body element with no attributes.
	insert_html_element(b, u32(Tag.body))
	b.mode = .In_Body
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.7 The "in body" insertion mode
// ---------------------------------------------------------------------------

mode_in_body :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		in_body_characters(b, tok.text, tok.text_is_source)
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
	case .Doctype:
	case .Start_Tag:
		in_body_start_tag(b, tok, tag)
	case .End_Tag:
		in_body_end_tag(b, tok, tag)
	case .EOF:
		// spec: with template insertion modes pending, use "in template".
		if len(b.template_modes) > 0 {
			mode_in_template(b, tok, tag)
			return
		}
		stop_parsing(b)
	}
}

// in_body_characters: the three character rules of "in body".
in_body_characters :: proc(b: ^Builder, raw: string, raw_is_source: bool) {
	// spec: U+0000 — parse error, ignore.
	text, still_source := strip_nul(b, raw)
	if len(text) == 0 {
		return
	}
	// spec: reconstruct the active formatting elements, insert the character.
	reconstruct_afe(b)
	insert_text(b, text, raw_is_source && still_source)
	// spec: any other character — frameset-ok "not ok". Once it is "not ok"
	// nothing sets it back, so the whitespace scan is skipped.
	if b.frameset_ok && !is_all_space(text) {
		b.frameset_ok = false
	}
}

// close_p_element: spec 13.2.6.4.7 "close a p element".
close_p_element :: proc(b: ^Builder) {
	generate_implied_end_tags(b, u32(Tag.p))
	pop_until_tag(b, .p)
}

in_body_start_tag :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tag >= u32(len(Tag)) {
		// spec: any other start tag.
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
		return
	}
	#partial switch Tag(tag) {
	case .html:
		// spec: parse error; with a template open ignore it, otherwise add
		// any missing attributes to the top element.
		if has_open_tag(b, .template) {
			return
		}
		merge_attrs(b, b.open[0], tok.attrs)
	case .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title:
		mode_in_head(b, tok, tag)
	case .body:
		// spec: parse error; ignore unless the second element is a body and
		// no template is open; then merge attributes.
		if len(b.open) == 1 || !is_html_tag(b, b.open[1], .body) || has_open_tag(b, .template) {
			return
		}
		b.frameset_ok = false
		merge_attrs(b, b.open[1], tok.attrs)
	case .frameset:
		// spec: parse error; ignore unless the second element is a body and
		// frameset-ok is still "ok"; then replace the body with a frameset.
		if len(b.open) == 1 || !is_html_tag(b, b.open[1], .body) {
			return
		}
		if !b.frameset_ok {
			return
		}
		remove_from_parent(b, b.open[1])
		resize(&b.open, 1)
		insert_html_element(b, tag, tok.attrs)
		b.mode = .In_Frameset
	case .address, .article, .aside, .blockquote, .center, .details, .dialog, .dir, .div, .dl,
	     .fieldset, .figcaption, .figure, .footer, .header, .hgroup, .main, .menu, .nav, .ol, .p,
	     .search, .section, .summary, .ul:
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		insert_html_element(b, tag, tok.attrs)
	case .h1, .h2, .h3, .h4, .h5, .h6:
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		// spec: a heading as current node is a parse error; pop it.
		if is_html_in(b, current_node(b), HEADINGS) {
			pop_open(b)
		}
		insert_html_element(b, tag, tok.attrs)
	case .pre, .listing:
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		insert_html_element(b, tag, tok.attrs)
		b.skip_next_lf = true
		b.frameset_ok = false
	case .form:
		// spec: a second form (outside templates) is a parse error; ignore.
		if b.form >= 0 && !has_open_tag(b, .template) {
			return
		}
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		ref := insert_html_element(b, tag, tok.attrs)
		if !has_open_tag(b, .template) {
			b.form = ref
		}
	case .li:
		b.frameset_ok = false
		// spec: loop — close an open li unless a non-address/div/p special
		// element intervenes.
		for i := len(b.open) - 1; i >= 0; i -= 1 {
			node := b.open[i]
			if is_html_tag(b, node, .li) {
				generate_implied_end_tags(b, u32(Tag.li))
				pop_until_tag(b, .li)
				break
			}
			if is_special(b, node) && !is_html_in(b, node, Tag_Set{.address, .div, .p}) {
				break
			}
		}
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		insert_html_element(b, tag, tok.attrs)
	case .dd, .dt:
		b.frameset_ok = false
		for i := len(b.open) - 1; i >= 0; i -= 1 {
			node := b.open[i]
			if is_html_tag(b, node, .dd) {
				generate_implied_end_tags(b, u32(Tag.dd))
				pop_until_tag(b, .dd)
				break
			}
			if is_html_tag(b, node, .dt) {
				generate_implied_end_tags(b, u32(Tag.dt))
				pop_until_tag(b, .dt)
				break
			}
			if is_special(b, node) && !is_html_in(b, node, Tag_Set{.address, .div, .p}) {
				break
			}
		}
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		insert_html_element(b, tag, tok.attrs)
	case .plaintext:
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		insert_html_element(b, tag, tok.attrs)
		b.tok.state = .PLAINTEXT
	case .button:
		if in_scope(b, .button) {
			// spec: parse error; close the open button.
			generate_implied_end_tags(b)
			pop_until_tag(b, .button)
		}
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
		b.frameset_ok = false
	case .a:
		// spec: an a element after the last marker is a parse error: run the
		// adoption agency for it, then drop it from the list and stack.
		if idx := afe_find_after_marker(b, u32(Tag.a)); idx >= 0 {
			existing := b.afe[idx]
			adoption_agency(b, tok, tag)
			remove_from_afe(b, existing)
			remove_from_open(b, existing)
		}
		reconstruct_afe(b)
		push_afe(b, insert_html_element(b, tag, tok.attrs))
	case .b, .big, .code, .em, .font, .i, .s, .small, .strike, .strong, .tt, .u:
		reconstruct_afe(b)
		push_afe(b, insert_html_element(b, tag, tok.attrs))
	case .nobr:
		reconstruct_afe(b)
		if in_scope(b, .nobr) {
			// spec: parse error; adoption agency, then reconstruct again.
			adoption_agency(b, tok, tag)
			reconstruct_afe(b)
		}
		push_afe(b, insert_html_element(b, tag, tok.attrs))
	case .applet, .marquee, .object:
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
		append(&b.afe, AFE_MARKER)
		b.frameset_ok = false
	case .table:
		// spec: in quirks mode <table> does not close an open <p>.
		if b.quirks_mode != .Quirks && in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		insert_html_element(b, tag, tok.attrs)
		b.frameset_ok = false
		b.mode = .In_Table
	case .area, .br, .embed, .img, .keygen, .wbr:
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
		pop_open(b)
		acknowledge_self_closing(b)
		b.frameset_ok = false
	case .input:
		// spec: ignored in a select fragment; closes an open select.
		if b.fragment && is_html_tag(b, b.context_element, .select) {
			return
		}
		if in_scope(b, .select) {
			pop_until_tag(b, .select)
		}
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
		pop_open(b)
		acknowledge_self_closing(b)
		if kind, ok := token_attr_value(tok.attrs, "type"); !ok || !equal_fold_ascii(kind, "hidden") {
			b.frameset_ok = false
		}
	case .param, .source, .track:
		insert_html_element(b, tag, tok.attrs)
		pop_open(b)
		acknowledge_self_closing(b)
	case .hr:
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		if in_scope(b, .select) {
			generate_implied_end_tags(b)
		}
		insert_html_element(b, tag, tok.attrs)
		pop_open(b)
		acknowledge_self_closing(b)
		b.frameset_ok = false
	case .image:
		// spec: parse error; change the tag name to "img" and reprocess.
		in_body_start_tag(b, tok, u32(Tag.img))
	case .textarea:
		insert_html_element(b, tag, tok.attrs)
		b.skip_next_lf = true
		b.tok.state = .RCDATA
		b.original_mode = b.mode
		b.frameset_ok = false
		b.mode = .Text
	case .xmp:
		if in_scope(b, .p, .Button) {
			close_p_element(b)
		}
		reconstruct_afe(b)
		b.frameset_ok = false
		generic_raw_text(b, tok, tag, .Raw_Text)
	case .iframe:
		b.frameset_ok = false
		generic_raw_text(b, tok, tag, .Raw_Text)
	case .noembed:
		generic_raw_text(b, tok, tag, .Raw_Text)
	case .noscript:
		if b.scripting {
			generic_raw_text(b, tok, tag, .Raw_Text)
			return
		}
		// spec: with scripting disabled noscript is an ordinary element.
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
	case .select:
		if b.fragment && is_html_tag(b, b.context_element, .select) {
			return
		}
		if in_scope(b, .select) {
			// spec: parse error; ignore the token and close the open select.
			pop_until_tag(b, .select)
			return
		}
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
		b.frameset_ok = false
	case .option:
		// spec: 13.2.6.4.12 "in select" — <option> starts a select-list
		// option. An open <selectedcontent> is an unknown element here and is
		// NOT closed by this token (only an open <option> is popped).
		if in_scope(b, .select) {
			generate_implied_end_tags(b, u32(Tag.optgroup))
		} else if is_html_tag(b, current_node(b), .option) {
			pop_open(b)
		}
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
	case .optgroup:
		if in_scope(b, .select) {
			generate_implied_end_tags(b)
		} else if is_html_tag(b, current_node(b), .option) {
			pop_open(b)
		}
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
	case .rb, .rtc:
		if in_scope(b, .ruby) {
			generate_implied_end_tags(b)
		}
		insert_html_element(b, tag, tok.attrs)
	case .rp, .rt:
		if in_scope(b, .ruby) {
			generate_implied_end_tags(b, u32(Tag.rtc))
		}
		insert_html_element(b, tag, tok.attrs)
	case .math:
		reconstruct_afe(b)
		insert_element(b, tag, .MathML, tok.attrs, .MathML)
		if tok.self_closing {
			pop_open(b)
			acknowledge_self_closing(b)
		}
	case .svg:
		reconstruct_afe(b)
		insert_element(b, tag, .SVG, tok.attrs, .SVG)
		if tok.self_closing {
			pop_open(b)
			acknowledge_self_closing(b)
		}
	case .caption, .col, .colgroup, .frame, .head, .tbody, .td, .tfoot, .th, .thead, .tr:
		// spec: parse error; ignore the token.
	case:
		// spec: any other start tag — including names the algorithm only
		// knows from foreign content, which are ordinary HTML elements here.
		reconstruct_afe(b)
		insert_html_element(b, tag, tok.attrs)
	}
}

in_body_end_tag :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tag < u32(len(Tag)) {
		#partial switch Tag(tag) {
		case .template:
			mode_in_head(b, tok, tag)
			return
		case .body:
			if !in_scope(b, .body) {
				return
			}
			b.mode = .After_Body
			return
		case .html:
			if !in_scope(b, .body) {
				return
			}
			b.mode = .After_Body
			reprocess(b, tok)
			return
		case .address, .article, .aside, .blockquote, .button, .center, .details, .dialog, .dir,
		     .div, .dl, .fieldset, .figcaption, .figure, .footer, .header, .hgroup, .listing, .main,
		     .menu, .nav, .ol, .pre, .search, .section, .select, .summary, .ul:
			if !in_scope_id(b, tag) {
				return
			}
			generate_implied_end_tags(b)
			pop_until_tag(b, Tag(tag))
			return
		case .form:
			if !has_open_tag(b, .template) {
				node := b.form
				b.form = -1
				if node < 0 || !node_in_scope(b, node) {
					return
				}
				generate_implied_end_tags(b)
				remove_from_open(b, node)
				return
			}
			if !in_scope(b, .form) {
				return
			}
			generate_implied_end_tags(b)
			pop_until_tag(b, .form)
			return
		case .p:
			if !in_scope(b, .p, .Button) {
				// spec: parse error; insert a p element, then close it.
				insert_html_element(b, u32(Tag.p))
			}
			close_p_element(b)
			return
		case .li:
			if !in_scope(b, .li, .List_Item) {
				return
			}
			generate_implied_end_tags(b, u32(Tag.li))
			pop_until_tag(b, .li)
			return
		case .dd, .dt:
			if !in_scope_id(b, tag) {
				return
			}
			generate_implied_end_tags(b, tag)
			pop_until_tag(b, Tag(tag))
			return
		case .h1, .h2, .h3, .h4, .h5, .h6:
			if !in_scope_any(b, HEADINGS) {
				return
			}
			generate_implied_end_tags(b)
			pop_until_in(b, HEADINGS)
			return
		case .a, .b, .big, .code, .em, .font, .i, .nobr, .s, .small, .strike, .strong, .tt, .u:
			adoption_agency(b, tok, tag)
			return
		case .applet, .marquee, .object:
			if !in_scope_id(b, tag) {
				return
			}
			generate_implied_end_tags(b)
			pop_until_tag(b, Tag(tag))
			clear_afe_to_marker(b)
			return
		case .br:
			// spec: parse error; act as a br start tag with no attributes.
			reconstruct_afe(b)
			insert_html_element(b, u32(Tag.br))
			pop_open(b)
			b.frameset_ok = false
			return
		case:
		}
	}
	any_other_end_tag(b, tag)
}

// any_other_end_tag: spec 13.2.6.4.7 "any other end tag".
any_other_end_tag :: proc(b: ^Builder, tag: u32) {
	for i := len(b.open) - 1; i >= 0; i -= 1 {
		node := b.open[i]
		if b.nodes[node].namespace == .HTML && b.nodes[node].name_id == tag {
			generate_implied_end_tags(b, tag)
			pop_until_ref(b, node)
			return
		}
		if is_special(b, node) {
			// spec: parse error; ignore the token.
			return
		}
	}
}

// adoption_agency: spec 13.2.6.4.7 "the adoption agency algorithm".
adoption_agency :: proc(b: ^Builder, tok: ^tokenizer.Token, subject: u32) {
	// step 2
	cur := current_node(b)
	if b.nodes[cur].namespace == .HTML && b.nodes[cur].name_id == subject && afe_index(b, cur) < 0 {
		pop_open(b)
		return
	}
	// steps 3–4: the outer loop.
	for outer := 0; outer < 8; outer += 1 {
		// step 4.3
		fe_idx := afe_find_after_marker(b, subject)
		if fe_idx < 0 {
			any_other_end_tag(b, subject)
			return
		}
		fe := b.afe[fe_idx]
		// step 4.4
		fe_stack := index_in_open(b, fe)
		if fe_stack < 0 {
			ordered_remove(&b.afe, fe_idx)
			return
		}
		// step 4.5
		if !node_in_scope(b, fe) {
			return
		}
		// step 4.7: furthest block — the topmost special element below fe.
		fb_stack := -1
		for i := fe_stack + 1; i < len(b.open); i += 1 {
			if is_special(b, b.open[i]) {
				fb_stack = i
				break
			}
		}
		// step 4.8
		if fb_stack < 0 {
			resize(&b.open, fe_stack)
			ordered_remove(&b.afe, fe_idx)
			return
		}
		fb := b.open[fb_stack]
		// step 4.9
		common_ancestor := b.open[fe_stack - 1]
		// step 4.10
		bookmark := fe_idx
		// step 4.11
		node := fb
		last_node := fb
		node_stack := fb_stack
		// steps 4.12–4.13: the inner loop.
		inner := 0
		for {
			inner += 1
			node_stack -= 1
			node = b.open[node_stack]
			if node == fe {
				break
			}
			node_afe := afe_index(b, node)
			if inner > 3 && node_afe >= 0 {
				ordered_remove(&b.afe, node_afe)
				if node_afe < bookmark {
					bookmark -= 1
				}
				node_afe = -1
			}
			if node_afe < 0 {
				ordered_remove(&b.open, node_stack)
				continue
			}
			// step 4.13.7: replace node with a fresh element for its token.
			clone := clone_element(b, node)
			b.afe[node_afe] = clone
			b.open[node_stack] = clone
			node = clone
			// step 4.13.8
			if last_node == fb {
				bookmark = node_afe + 1
			}
			// step 4.13.9
			flush_pending_text_for(b, last_node)
			remove_from_parent(b, last_node)
			append_child(b, node, last_node)
			// step 4.13.10
			last_node = node
		}
		// steps 4.14–4.16: insert last_node at the appropriate place for
		// common_ancestor (foster parenting applies).
		flush_pending_text_for(b, last_node)
		remove_from_parent(b, last_node)
		insert_at(b, appropriate_place(b, common_ancestor), last_node)
		// step 4.17
		new_fe := clone_element(b, fe)
		// step 4.18: a template's contents are not its children.
		if !is_html_tag(b, fb, .template) {
			move_children(b, fb, new_fe)
		}
		// step 4.19
		append_child(b, fb, new_fe)
		// step 4.20
		fe_pos := afe_index(b, fe)
		ordered_remove(&b.afe, fe_pos)
		if fe_pos < bookmark {
			bookmark -= 1
		}
		inject_at(&b.afe, bookmark, new_fe)
		// step 4.21
		remove_from_open(b, fe)
		inject_at(&b.open, index_in_open(b, fb) + 1, new_fe)
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.4.8 The "text" insertion mode
// ---------------------------------------------------------------------------

mode_text :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		insert_text(b, tok.text, tok.text_is_source)
	case .EOF:
		// spec: parse error; pop, restore the original mode, reprocess.
		pop_open(b)
		b.mode = b.original_mode
		reprocess(b, tok)
	case .End_Tag:
		// spec: </script> and any other end tag both pop and restore.
		pop_open(b)
		b.mode = b.original_mode
	case .Start_Tag, .Comment, .Processing_Instruction, .Doctype:
		// Unreachable: the tokenizer emits only characters and the matching
		// end tag in RCDATA/RAWTEXT/script data states.
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.4.9 The "in table" insertion mode
// ---------------------------------------------------------------------------

// clear_to_table_context: spec 13.2.6.4.9.
clear_to_table_context :: proc(b: ^Builder) {
	for !is_html_in(b, current_node(b), Tag_Set{.table, .template, .html}) {
		pop_open(b)
	}
}

mode_in_table :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		if is_html_in(b, current_node(b), Tag_Set{.table, .tbody, .template, .tfoot, .thead, .tr}) {
			clear(&b.table_text)
			b.table_text_nonws = false
			b.original_mode = b.mode
			b.mode = .In_Table_Text
			reprocess(b, tok)
			return
		}
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
		return
	case .Doctype:
		return
	case .Start_Tag:
		if tag < u32(len(Tag)) {
			#partial switch Tag(tag) {
			case .caption:
				clear_to_table_context(b)
				append(&b.afe, AFE_MARKER)
				insert_html_element(b, tag, tok.attrs)
				b.mode = .In_Caption
				return
			case .colgroup:
				clear_to_table_context(b)
				insert_html_element(b, tag, tok.attrs)
				b.mode = .In_Column_Group
				return
			case .col:
				clear_to_table_context(b)
				insert_html_element(b, u32(Tag.colgroup))
				b.mode = .In_Column_Group
				reprocess(b, tok)
				return
			case .tbody, .tfoot, .thead:
				clear_to_table_context(b)
				insert_html_element(b, tag, tok.attrs)
				b.mode = .In_Table_Body
				return
			case .td, .th, .tr:
				clear_to_table_context(b)
				insert_html_element(b, u32(Tag.tbody))
				b.mode = .In_Table_Body
				reprocess(b, tok)
				return
			case .table:
				// spec: parse error; close the open table and reprocess.
				if !in_scope(b, .table, .Table) {
					return
				}
				pop_until_tag(b, .table)
				reset_insertion_mode(b)
				reprocess(b, tok)
				return
			case .style, .script, .template:
				mode_in_head(b, tok, tag)
				return
			case .input:
				if kind, ok := token_attr_value(tok.attrs, "type"); ok && equal_fold_ascii(kind, "hidden") {
					// spec: parse error; insert and pop the hidden input.
					insert_html_element(b, tag, tok.attrs)
					pop_open(b)
					acknowledge_self_closing(b)
					return
				}
			case .form:
				// spec: parse error; ignore with a template open or a form
				// pointer set, else insert, point at it, pop it.
				if has_open_tag(b, .template) || b.form >= 0 {
					return
				}
				b.form = insert_html_element(b, tag, tok.attrs)
				pop_open(b)
				return
			}
		}
	case .End_Tag:
		if tag < u32(len(Tag)) {
			#partial switch Tag(tag) {
			case .table:
				if !in_scope(b, .table, .Table) {
					return
				}
				pop_until_tag(b, .table)
				reset_insertion_mode(b)
				return
			case .body, .caption, .col, .colgroup, .html, .tbody, .td, .tfoot, .th, .thead, .tr:
				return
			case .template:
				mode_in_head(b, tok, tag)
				return
			}
		}
	case .EOF:
		mode_in_body(b, tok, tag)
		return
	}
	// spec: anything else — parse error; enable foster parenting, use the
	// "in body" rules, disable foster parenting.
	b.foster_parenting = true
	mode_in_body(b, tok, tag)
	b.foster_parenting = false
}

// ---------------------------------------------------------------------------
// 13.2.6.4.10 The "in table text" insertion mode
// ---------------------------------------------------------------------------

mode_in_table_text :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tok.kind == .Character {
		// spec: U+0000 is a parse error and ignored; other characters are
		// appended to the pending table character tokens.
		for i in 0 ..< len(tok.text) {
			c := tok.text[i]
			if c == 0 {
				continue
			}
			if !is_space(c) {
				b.table_text_nonws = true
			}
			append(&b.table_text, c)
		}
		return
	}
	// spec: anything else — flush the pending characters, then reprocess.
	if len(b.table_text) > 0 {
		pending := tokenizer.Token {
			kind = .Character,
			text = string(b.table_text[:]),
		}
		if b.table_text_nonws {
			// spec: parse error; reprocess using "in table"'s anything-else
			// rule (foster parenting on, "in body" rules).
			b.foster_parenting = true
			mode_in_body(b, &pending, NO_NAME_ID)
			b.foster_parenting = false
		} else {
			insert_text(b, pending.text, false)
		}
	}
	b.mode = b.original_mode
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.11 The "in caption" insertion mode
// ---------------------------------------------------------------------------

mode_in_caption :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tag < u32(len(Tag)) {
		close := false
		again := false
		#partial switch tok.kind {
		case .End_Tag:
			#partial switch Tag(tag) {
			case .caption:
				close = true
			case .table:
				close = true
				again = true
			case .body, .col, .colgroup, .html, .tbody, .td, .tfoot, .th, .thead, .tr:
				return
			}
		case .Start_Tag:
			#partial switch Tag(tag) {
			case .caption, .col, .colgroup, .tbody, .td, .tfoot, .th, .thead, .tr:
				close = true
				again = true
			}
		}
		if close {
			if !in_scope(b, .caption, .Table) {
				return
			}
			generate_implied_end_tags(b)
			pop_until_tag(b, .caption)
			clear_afe_to_marker(b)
			b.mode = .In_Table
			if again {
				reprocess(b, tok)
			}
			return
		}
	}
	mode_in_body(b, tok, tag)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.12 The "in column group" insertion mode
// ---------------------------------------------------------------------------

mode_in_column_group :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		ws, rest := split_leading_space(tok.text)
		insert_text(b, ws, tok.text_is_source)
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
		return
	case .Doctype:
		return
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
			return
		case tag == u32(Tag.col):
			insert_html_element(b, tag, tok.attrs)
			pop_open(b)
			acknowledge_self_closing(b)
			return
		case tag == u32(Tag.template):
			mode_in_head(b, tok, tag)
			return
		}
	case .End_Tag:
		switch {
		case tag == u32(Tag.colgroup):
			if !is_html_tag(b, current_node(b), .colgroup) {
				return
			}
			pop_open(b)
			b.mode = .In_Table
			return
		case tag == u32(Tag.col):
			return
		case tag == u32(Tag.template):
			mode_in_head(b, tok, tag)
			return
		}
	case .EOF:
		mode_in_body(b, tok, tag)
		return
	}
	// spec: anything else — pop the colgroup (if that is the current node),
	// switch to "in table", reprocess.
	if !is_html_tag(b, current_node(b), .colgroup) {
		return
	}
	pop_open(b)
	b.mode = .In_Table
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.13 The "in table body" insertion mode
// ---------------------------------------------------------------------------

// clear_to_table_body_context: spec 13.2.6.4.13.
clear_to_table_body_context :: proc(b: ^Builder) {
	for !is_html_in(b, current_node(b), Tag_Set{.tbody, .tfoot, .thead, .template, .html}) {
		pop_open(b)
	}
}

mode_in_table_body :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tag < u32(len(Tag)) {
		#partial switch tok.kind {
		case .Start_Tag:
			#partial switch Tag(tag) {
			case .tr:
				clear_to_table_body_context(b)
				insert_html_element(b, tag, tok.attrs)
				b.mode = .In_Row
				return
			case .th, .td:
				// spec: parse error; imply a tr.
				clear_to_table_body_context(b)
				insert_html_element(b, u32(Tag.tr))
				b.mode = .In_Row
				reprocess(b, tok)
				return
			case .caption, .col, .colgroup, .tbody, .tfoot, .thead:
				if !in_scope_any(b, Tag_Set{.tbody, .thead, .tfoot}, .Table) {
					return
				}
				clear_to_table_body_context(b)
				pop_open(b)
				b.mode = .In_Table
				reprocess(b, tok)
				return
			}
		case .End_Tag:
			#partial switch Tag(tag) {
			case .tbody, .tfoot, .thead:
				if !in_scope_id(b, tag, .Table) {
					return
				}
				clear_to_table_body_context(b)
				pop_open(b)
				b.mode = .In_Table
				return
			case .table:
				if !in_scope_any(b, Tag_Set{.tbody, .thead, .tfoot}, .Table) {
					return
				}
				clear_to_table_body_context(b)
				pop_open(b)
				b.mode = .In_Table
				reprocess(b, tok)
				return
			case .body, .caption, .col, .colgroup, .html, .td, .th, .tr:
				return
			}
		}
	}
	mode_in_table(b, tok, tag)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.14 The "in row" insertion mode
// ---------------------------------------------------------------------------

// clear_to_table_row_context: spec 13.2.6.4.14.
clear_to_table_row_context :: proc(b: ^Builder) {
	for !is_html_in(b, current_node(b), Tag_Set{.tr, .template, .html}) {
		pop_open(b)
	}
}

mode_in_row :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tag < u32(len(Tag)) {
		#partial switch tok.kind {
		case .Start_Tag:
			#partial switch Tag(tag) {
			case .th, .td:
				clear_to_table_row_context(b)
				insert_html_element(b, tag, tok.attrs)
				b.mode = .In_Cell
				append(&b.afe, AFE_MARKER)
				return
			case .caption, .col, .colgroup, .tbody, .tfoot, .thead, .tr:
				if !in_scope(b, .tr, .Table) {
					return
				}
				clear_to_table_row_context(b)
				pop_open(b)
				b.mode = .In_Table_Body
				reprocess(b, tok)
				return
			}
		case .End_Tag:
			#partial switch Tag(tag) {
			case .tr:
				if !in_scope(b, .tr, .Table) {
					return
				}
				clear_to_table_row_context(b)
				pop_open(b)
				b.mode = .In_Table_Body
				return
			case .table:
				if !in_scope(b, .tr, .Table) {
					return
				}
				clear_to_table_row_context(b)
				pop_open(b)
				b.mode = .In_Table_Body
				reprocess(b, tok)
				return
			case .tbody, .tfoot, .thead:
				if !in_scope_id(b, tag, .Table) {
					return
				}
				if !in_scope(b, .tr, .Table) {
					return
				}
				clear_to_table_row_context(b)
				pop_open(b)
				b.mode = .In_Table_Body
				reprocess(b, tok)
				return
			case .body, .caption, .col, .colgroup, .html, .td, .th:
				return
			}
		}
	}
	mode_in_table(b, tok, tag)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.15 The "in cell" insertion mode
// ---------------------------------------------------------------------------

// close_cell: spec 13.2.6.4.15 "close the cell".
close_cell :: proc(b: ^Builder) {
	generate_implied_end_tags(b)
	pop_until_in(b, Tag_Set{.td, .th})
	clear_afe_to_marker(b)
	b.mode = .In_Row
}

mode_in_cell :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	if tag < u32(len(Tag)) {
		#partial switch tok.kind {
		case .End_Tag:
			#partial switch Tag(tag) {
			case .td, .th:
				if !in_scope_id(b, tag, .Table) {
					return
				}
				generate_implied_end_tags(b)
				pop_until_tag(b, Tag(tag))
				clear_afe_to_marker(b)
				b.mode = .In_Row
				return
			case .body, .caption, .col, .colgroup, .html:
				return
			case .table, .tbody, .tfoot, .thead, .tr:
				if !in_scope_id(b, tag, .Table) {
					return
				}
				close_cell(b)
				reprocess(b, tok)
				return
			}
		case .Start_Tag:
			#partial switch Tag(tag) {
			case .caption, .col, .colgroup, .tbody, .td, .tfoot, .th, .thead, .tr:
				close_cell(b)
				reprocess(b, tok)
				return
			}
		}
	}
	mode_in_body(b, tok, tag)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.16 The "in template" insertion mode
// ---------------------------------------------------------------------------

mode_in_template :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character, .Comment, .Processing_Instruction, .Doctype:
		mode_in_body(b, tok, tag)
	case .Start_Tag:
		next: Insertion_Mode
		switch {
		case tag_in(tag, HEAD_START):
			mode_in_head(b, tok, tag)
			return
		case tag_in(tag, Tag_Set{.caption, .colgroup, .tbody, .tfoot, .thead}):
			next = .In_Table
		case tag == u32(Tag.col):
			next = .In_Column_Group
		case tag == u32(Tag.tr):
			next = .In_Table_Body
		case tag_in(tag, Tag_Set{.td, .th}):
			next = .In_Row
		case:
			next = .In_Body
		}
		// spec: replace the current template insertion mode, switch, reprocess.
		pop(&b.template_modes)
		append(&b.template_modes, next)
		b.mode = next
		reprocess(b, tok)
	case .End_Tag:
		if tag == u32(Tag.template) {
			mode_in_head(b, tok, tag)
		}
	case .EOF:
		// spec: no template open — stop parsing (fragment case).
		if !has_open_tag(b, .template) {
			stop_parsing(b)
			return
		}
		pop_until_tag(b, .template)
		clear_afe_to_marker(b)
		pop(&b.template_modes)
		reset_insertion_mode(b)
		reprocess(b, tok)
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.4.17 The "after body" insertion mode
// ---------------------------------------------------------------------------

mode_after_body :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		ws, rest := split_leading_space(tok.text)
		if len(ws) > 0 {
			in_body_characters(b, ws, tok.text_is_source)
		}
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Comment, .Processing_Instruction:
		// spec: insert as the last child of the html element.
		insert_comment_or_pi(b, tok, b.open[0])
		return
	case .Doctype:
		return
	case .Start_Tag:
		if tag == u32(Tag.html) {
			mode_in_body(b, tok, tag)
			return
		}
	case .End_Tag:
		if tag == u32(Tag.html) {
			if b.fragment {
				return
			}
			b.mode = .After_After_Body
			return
		}
	case .EOF:
		stop_parsing(b)
		return
	}
	// spec: anything else — parse error; switch to "in body", reprocess.
	b.mode = .In_Body
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.18 The "in frameset" insertion mode
// ---------------------------------------------------------------------------

mode_in_frameset :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		// spec: whitespace characters are inserted; any other is ignored.
		insert_whitespace_only(b, tok.text, tok.text_is_source)
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
	case .Doctype:
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
		case tag == u32(Tag.frameset):
			insert_html_element(b, tag, tok.attrs)
		case tag == u32(Tag.frame):
			insert_html_element(b, tag, tok.attrs)
			pop_open(b)
			acknowledge_self_closing(b)
		case tag == u32(Tag.noframes):
			mode_in_head(b, tok, tag)
		}
	case .End_Tag:
		if tag == u32(Tag.frameset) {
			// spec: the root html as current node is a fragment case; ignore.
			if current_node(b) == b.open[0] {
				return
			}
			pop_open(b)
			if !b.fragment && !is_html_tag(b, current_node(b), .frameset) {
				b.mode = .After_Frameset
			}
		}
	case .EOF:
		stop_parsing(b)
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.4.19 The "after frameset" insertion mode
// ---------------------------------------------------------------------------

mode_after_frameset :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		insert_whitespace_only(b, tok.text, tok.text_is_source)
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
	case .Doctype:
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
		case tag == u32(Tag.noframes):
			mode_in_head(b, tok, tag)
		}
	case .End_Tag:
		if tag == u32(Tag.html) {
			b.mode = .After_After_Frameset
		}
	case .EOF:
		stop_parsing(b)
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.4.20 The "after after body" insertion mode
// ---------------------------------------------------------------------------

mode_after_after_body :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok, b.document)
		return
	case .Doctype:
		mode_in_body(b, tok, tag)
		return
	case .Character:
		ws, rest := split_leading_space(tok.text)
		if len(ws) > 0 {
			in_body_characters(b, ws, tok.text_is_source)
		}
		if len(rest) == 0 {
			return
		}
		tok.text = rest
	case .Start_Tag:
		if tag == u32(Tag.html) {
			mode_in_body(b, tok, tag)
			return
		}
	case .End_Tag:
	case .EOF:
		stop_parsing(b)
		return
	}
	// spec: anything else — parse error; switch to "in body", reprocess.
	b.mode = .In_Body
	reprocess(b, tok)
}

// ---------------------------------------------------------------------------
// 13.2.6.4.21 The "after after frameset" insertion mode
// ---------------------------------------------------------------------------

mode_after_after_frameset :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok, b.document)
	case .Doctype:
		mode_in_body(b, tok, tag)
	case .Character:
		// spec: whitespace goes through the "in body" rules; the rest is
		// ignored.
		ws, _ := strip_non_space(b, tok.text)
		if len(ws) > 0 {
			in_body_characters(b, ws, false)
		}
	case .Start_Tag:
		switch {
		case tag == u32(Tag.html):
			mode_in_body(b, tok, tag)
		case tag == u32(Tag.noframes):
			mode_in_head(b, tok, tag)
		}
	case .End_Tag:
	case .EOF:
		stop_parsing(b)
	}
}

// ---------------------------------------------------------------------------
// 13.2.6.5 The rules for parsing tokens in foreign content
// ---------------------------------------------------------------------------

foreign_content :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	switch tok.kind {
	case .Character:
		// spec: U+0000 becomes U+FFFD; any character other than NUL and
		// whitespace sets frameset-ok to "not ok".
		for i in 0 ..< len(tok.text) {
			if tok.text[i] != 0 && !is_space(tok.text[i]) {
				b.frameset_ok = false
				break
			}
		}
		text, still_source := replace_nul(b, tok.text)
		insert_text(b, text, tok.text_is_source && still_source)
	case .Comment, .Processing_Instruction:
		insert_comment_or_pi(b, tok)
	case .Doctype:
	case .Start_Tag:
		breakout := tag_in(tag, FOREIGN_BREAKOUT)
		if !breakout && tag == u32(Tag.font) {
			_, has_color := token_attr_value(tok.attrs, "color")
			_, has_face := token_attr_value(tok.attrs, "face")
			_, has_size := token_attr_value(tok.attrs, "size")
			breakout = has_color || has_face || has_size
		}
		if breakout {
			foreign_breakout(b, tok, tag)
			return
		}
		// spec: any other start tag — adjust for the adjusted current node's
		// namespace and insert a foreign element in that namespace.
		acn := adjusted_current_node(b)
		ns := b.nodes[acn].namespace
		adjust := Attr_Adjust.None
		new_tag := tag
		switch ns {
		case .MathML:
			adjust = .MathML
		case .SVG:
			adjusted := adjust_svg_tag_name(tok.name)
			if adjusted != tok.name {
				new_tag = tag_for_token(b, adjusted)
			}
			adjust = .SVG
		case .HTML:
		}
		insert_element(b, new_tag, ns, tok.attrs, adjust)
		if tok.self_closing {
			// spec: an SVG script closes via the script end tag steps, which
			// here amount to popping it as well.
			pop_open(b)
			acknowledge_self_closing(b)
		}
	case .End_Tag:
		cur := current_node(b)
		if tag == u32(Tag.script) && b.nodes[cur].namespace == .SVG && b.nodes[cur].name_id == u32(Tag.script) {
			pop_open(b)
			return
		}
		if tag_in(tag, Tag_Set{.br, .p}) {
			foreign_breakout(b, tok, tag)
			return
		}
		// spec: any other end tag — walk up to the first element whose
		// lowercased name matches, popping through it; fall back to HTML
		// rules at the first HTML element.
		for i := len(b.open) - 1; i >= 0; i -= 1 {
			node := b.open[i]
			if i == 0 {
				return
			}
			if equal_fold_ascii(b.names[b.nodes[node].name_id], tok.name) {
				pop_until_ref(b, node)
				return
			}
			if b.nodes[b.open[i - 1]].namespace == .HTML {
				process_html(b, b.mode, tok, tag)
				return
			}
		}
	case .EOF:
	}
}

// foreign_breakout: spec 13.2.6.5, the HTML start tags (and </br>, </p>)
// that close foreign content: pop to an integration point or HTML element,
// then reprocess with the current insertion mode's HTML rules.
foreign_breakout :: proc(b: ^Builder, tok: ^tokenizer.Token, tag: u32) {
	for {
		cur := current_node(b)
		if b.nodes[cur].namespace == .HTML ||
		   is_mathml_text_integration_point(b, cur) ||
		   is_html_integration_point(b, cur) {
			break
		}
		pop_open(b)
	}
	process_html(b, b.mode, tok, tag)
}
