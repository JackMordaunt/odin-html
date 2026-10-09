package parser

/*
	Quirks mode determination from a DOCTYPE token.

	Implements the quirks-mode branch of the "initial" insertion mode
	(HTML §13.2.6.4.1). The tokenizer already parses the DOCTYPE name,
	public identifier, system identifier, and force-quirks flag; this module
	decides whether the document is in no-quirks, limited-quirks, or quirks
	mode from those four values.

	The tokenizer represents a *missing* identifier as the empty string
	(""), which is also how an explicitly-empty identifier (e.g. `PUBLIC ""`)
	appears. The spec treats an empty-string system identifier as "not
	missing" only for the conditions that say "the system identifier is
	neither missing nor the empty string"; for those, "" is equivalent to
	missing, so collapsing the two is correct here.
*/

// Quirks_Mode is the document mode determined from the DOCTYPE.
Quirks_Mode :: enum u8 {
	No_Quirks, // the default, standards-mode parsing
	Limited_Quirks,
	Quirks,
}

// compute_quirks_mode implements the DOCTYPE-handling branch of the
// "initial" insertion mode (HTML §13.2.6.4.1): given the DOCTYPE token's
// name, public identifier, system identifier, and force-quirks flag, returns
// the document's quirks mode.
//
// Identifier comparisons are ASCII case-insensitive, per the spec.
compute_quirks_mode :: proc(
	name: string,
	public_id: string,
	system_id: string,
	force_quirks: bool,
) -> Quirks_Mode {
	// spec: 13.2.6.4.1 — "set the Document to quirks mode" conditions.
	if force_quirks {
		// spec: "The force-quirks flag is set to on."
		return .Quirks
	}
	if !equal_fold_ascii(name, "html") {
		// spec: "The name is not 'html'."
		return .Quirks
	}
	// spec: exact-match public identifier conditions.
	switch {
	case equal_fold_ascii(public_id, "-//W3O//DTD W3 HTML Strict 3.0//EN//"):
		return .Quirks
	case equal_fold_ascii(public_id, "-/W3C/DTD HTML 4.0 Transitional/EN"):
		return .Quirks
	case equal_fold_ascii(public_id, "HTML"):
		return .Quirks
	}
	// spec: exact-match system identifier condition.
	if equal_fold_ascii(system_id, "http://www.ibm.com/data/dtd/v11/ibmxhtml1-transitional.dtd") {
		return .Quirks
	}
	// spec: public-identifier "starts with" conditions (quirks).
	if quirks_public_prefix(public_id) {
		return .Quirks
	}
	// spec: system-identifier-missing-or-empty AND public "starts with"
	// HTML 4.01 Frameset/Transitional → quirks. ("missing" is "" here.)
	if system_id == "" {
		if has_prefix_fold(public_id, "-//W3C//DTD HTML 4.01 Frameset//") ||
			has_prefix_fold(public_id, "-//W3C//DTD HTML 4.01 Transitional//") {
			return .Quirks
		}
	}

	// spec: "set the Document to limited-quirks mode" conditions.
	if has_prefix_fold(public_id, "-//W3C//DTD XHTML 1.0 Frameset//") ||
		has_prefix_fold(public_id, "-//W3C//DTD XHTML 1.0 Transitional//") {
		return .Limited_Quirks
	}
	// spec: system-identifier-neither-missing-nor-empty AND public "starts
	// with" HTML 4.01 Frameset/Transitional → limited-quirks.
	if system_id != "" {
		if has_prefix_fold(public_id, "-//W3C//DTD HTML 4.01 Frameset//") ||
			has_prefix_fold(public_id, "-//W3C//DTD HTML 4.01 Transitional//") {
			return .Limited_Quirks
		}
	}

	return .No_Quirks
}

// quirks_public_prefix reports whether `public_id` starts with (ASCII
// case-insensitively) any of the prefixes in the quirks-mode list of
// HTML §13.2.6.4.1.
@(private = "file")
quirks_public_prefix :: proc(public_id: string) -> bool {
	for prefix in QUIRKS_PUBLIC_PREFIXES {
		if has_prefix_fold(public_id, prefix) {
			return true
		}
	}
	return false
}

// QUIRKS_PUBLIC_PREFIXES is the verbatim "starts with" list from
// HTML §13.2.6.4.1 (quirks mode). Order is irrelevant; grouped for review.
@(private = "file")
QUIRKS_PUBLIC_PREFIXES :: []string {
	"+//Silmaril//dtd html Pro v0r11 19970101//",
	"-//AS//DTD HTML 3.0 asWedit + extensions//",
	"-//AdvaSoft Ltd//DTD HTML 3.0 asWedit + extensions//",
	"-//IETF//DTD HTML 2.0 Level 1//",
	"-//IETF//DTD HTML 2.0 Level 2//",
	"-//IETF//DTD HTML 2.0 Strict Level 1//",
	"-//IETF//DTD HTML 2.0 Strict Level 2//",
	"-//IETF//DTD HTML 2.0 Strict//",
	"-//IETF//DTD HTML 2.0//",
	"-//IETF//DTD HTML 2.1E//",
	"-//IETF//DTD HTML 3.0//",
	"-//IETF//DTD HTML 3.2 Final//",
	"-//IETF//DTD HTML 3.2//",
	"-//IETF//DTD HTML 3//",
	"-//IETF//DTD HTML Level 0//",
	"-//IETF//DTD HTML Level 1//",
	"-//IETF//DTD HTML Level 2//",
	"-//IETF//DTD HTML Level 3//",
	"-//IETF//DTD HTML Strict Level 0//",
	"-//IETF//DTD HTML Strict Level 1//",
	"-//IETF//DTD HTML Strict Level 2//",
	"-//IETF//DTD HTML Strict Level 3//",
	"-//IETF//DTD HTML Strict//",
	"-//IETF//DTD HTML//",
	"-//Metrius//DTD Metrius Presentational//",
	"-//Microsoft//DTD Internet Explorer 2.0 HTML Strict//",
	"-//Microsoft//DTD Internet Explorer 2.0 HTML//",
	"-//Microsoft//DTD Internet Explorer 2.0 Tables//",
	"-//Microsoft//DTD Internet Explorer 3.0 HTML Strict//",
	"-//Microsoft//DTD Internet Explorer 3.0 HTML//",
	"-//Microsoft//DTD Internet Explorer 3.0 Tables//",
	"-//Netscape Comm. Corp.//DTD HTML//",
	"-//Netscape Comm. Corp.//DTD Strict HTML//",
	"-//O'Reilly and Associates//DTD HTML 2.0//",
	"-//O'Reilly and Associates//DTD HTML Extended 1.0//",
	"-//O'Reilly and Associates//DTD HTML Extended Relaxed 1.0//",
	"-//SQ//DTD HTML 2.0 HoTMetaL + extensions//",
	"-//SoftQuad Software//DTD HoTMetaL PRO 6.0::19990601::extensions to HTML 4.0//",
	"-//SoftQuad//DTD HoTMetaL PRO 4.0::19971010::extensions to HTML 4.0//",
	"-//Spyglass//DTD HTML 2.0 Extended//",
	"-//Sun Microsystems Corp.//DTD HotJava HTML//",
	"-//Sun Microsystems Corp.//DTD HotJava Strict HTML//",
	"-//W3C//DTD HTML 3 1995-03-24//",
	"-//W3C//DTD HTML 3.2 Draft//",
	"-//W3C//DTD HTML 3.2 Final//",
	"-//W3C//DTD HTML 3.2//",
	"-//W3C//DTD HTML 3.2S Draft//",
	"-//W3C//DTD HTML 4.0 Frameset//",
	"-//W3C//DTD HTML 4.0 Transitional//",
	"-//W3C//DTD HTML Experimental 19960712//",
	"-//W3C//DTD HTML Experimental 970421//",
	"-//W3C//DTD W3 HTML//",
	"-//W3O//DTD W3 HTML 3.0//",
	"-//WebTechs//DTD Mozilla HTML 2.0//",
	"-//WebTechs//DTD Mozilla HTML//",
}

// has_prefix_fold reports whether `s` starts with `prefix`, compared
// ASCII case-insensitively (HTML §13.2.6.4.1 requires case-insensitive
// identifier comparison).
@(private = "file")
has_prefix_fold :: proc(s: string, prefix: string) -> bool {
	if len(s) < len(prefix) {
		return false
	}
	for i in 0 ..< len(prefix) {
		c := s[i]
		p := prefix[i]
		if 'A' <= c && c <= 'Z' {
			c += 32
		}
		if 'A' <= p && p <= 'Z' {
			p += 32
		}
		if c != p {
			return false
		}
	}
	return true
}
