package parser

/*
	Tag names the tree construction algorithm refers to by name.

	The builder interns every name in TAG_NAMES first, in enum order, so a
	node's name_id equals the Tag ordinal for these elements and every check
	the spec phrases as "an HTML element whose tag name is X" is an integer
	compare. Names the spec never mentions get ids past len(Tag).
*/

Tag :: enum u32 {
	a,
	address,
	annotation_xml,
	applet,
	area,
	article,
	aside,
	b,
	base,
	basefont,
	bgsound,
	big,
	blockquote,
	body,
	br,
	button,
	caption,
	center,
	code,
	col,
	colgroup,
	dd,
	desc,
	details,
	dialog,
	dir,
	div,
	dl,
	dt,
	em,
	embed,
	fieldset,
	figcaption,
	figure,
	font,
	footer,
	foreignObject,
	form,
	frame,
	frameset,
	h1,
	h2,
	h3,
	h4,
	h5,
	h6,
	head,
	header,
	hgroup,
	hr,
	html,
	i,
	iframe,
	image,
	img,
	input,
	keygen,
	li,
	link,
	listing,
	main,
	malignmark,
	marquee,
	math,
	menu,
	meta,
	mglyph,
	mi,
	mn,
	mo,
	ms,
	mtext,
	nav,
	nobr,
	noembed,
	noframes,
	noscript,
	object,
	ol,
	optgroup,
	option,
	p,
	param,
	plaintext,
	pre,
	rb,
	rp,
	rt,
	rtc,
	ruby,
	s,
	script,
	search,
	section,
	select,
	small,
	source,
	span,
	strike,
	strong,
	style,
	sub,
	summary,
	sup,
	svg,
	table,
	tbody,
	td,
	template,
	textarea,
	tfoot,
	th,
	thead,
	title,
	tr,
	track,
	tt,
	u,
	ul,
	var,
	wbr,
	xmp,
}

TAG_NAMES :: [Tag]string {
	.a              = "a",
	.address        = "address",
	.annotation_xml = "annotation-xml",
	.applet         = "applet",
	.area           = "area",
	.article        = "article",
	.aside          = "aside",
	.b              = "b",
	.base           = "base",
	.basefont       = "basefont",
	.bgsound        = "bgsound",
	.big            = "big",
	.blockquote     = "blockquote",
	.body           = "body",
	.br             = "br",
	.button         = "button",
	.caption        = "caption",
	.center         = "center",
	.code           = "code",
	.col            = "col",
	.colgroup       = "colgroup",
	.dd             = "dd",
	.desc           = "desc",
	.details        = "details",
	.dialog         = "dialog",
	.dir            = "dir",
	.div            = "div",
	.dl             = "dl",
	.dt             = "dt",
	.em             = "em",
	.embed          = "embed",
	.fieldset       = "fieldset",
	.figcaption     = "figcaption",
	.figure         = "figure",
	.font           = "font",
	.footer         = "footer",
	.foreignObject  = "foreignObject",
	.form           = "form",
	.frame          = "frame",
	.frameset       = "frameset",
	.h1             = "h1",
	.h2             = "h2",
	.h3             = "h3",
	.h4             = "h4",
	.h5             = "h5",
	.h6             = "h6",
	.head           = "head",
	.header         = "header",
	.hgroup         = "hgroup",
	.hr             = "hr",
	.html           = "html",
	.i              = "i",
	.iframe         = "iframe",
	.image          = "image",
	.img            = "img",
	.input          = "input",
	.keygen         = "keygen",
	.li             = "li",
	.link           = "link",
	.listing        = "listing",
	.main           = "main",
	.malignmark     = "malignmark",
	.marquee        = "marquee",
	.math           = "math",
	.menu           = "menu",
	.meta           = "meta",
	.mglyph         = "mglyph",
	.mi             = "mi",
	.mn             = "mn",
	.mo             = "mo",
	.ms             = "ms",
	.mtext          = "mtext",
	.nav            = "nav",
	.nobr           = "nobr",
	.noembed        = "noembed",
	.noframes       = "noframes",
	.noscript       = "noscript",
	.object         = "object",
	.ol             = "ol",
	.optgroup       = "optgroup",
	.option         = "option",
	.p              = "p",
	.param          = "param",
	.plaintext      = "plaintext",
	.pre            = "pre",
	.rb             = "rb",
	.rp             = "rp",
	.rt             = "rt",
	.rtc            = "rtc",
	.ruby           = "ruby",
	.s              = "s",
	.script         = "script",
	.search         = "search",
	.section        = "section",
	.select         = "select",
	.small          = "small",
	.source         = "source",
	.span           = "span",
	.strike         = "strike",
	.strong         = "strong",
	.style          = "style",
	.sub            = "sub",
	.summary        = "summary",
	.sup            = "sup",
	.svg            = "svg",
	.table          = "table",
	.tbody          = "tbody",
	.td             = "td",
	.template       = "template",
	.textarea       = "textarea",
	.tfoot          = "tfoot",
	.th             = "th",
	.thead          = "thead",
	.title          = "title",
	.tr             = "tr",
	.track          = "track",
	.tt             = "tt",
	.u              = "u",
	.ul             = "ul",
	.var            = "var",
	.wbr            = "wbr",
	.xmp            = "xmp",
}

Tag_Set :: bit_set[Tag]

// spec: 13.2.4.2 — the "special" category, HTML namespace members.
// The MathML and SVG members are checked with their namespace in is_special.
SPECIAL_HTML :: Tag_Set {
	.address, .applet, .area, .article, .aside, .base, .basefont, .bgsound,
	.blockquote, .body, .br, .button, .caption, .center, .col, .colgroup,
	.dd, .details, .dir, .div, .dl, .dt, .embed, .fieldset, .figcaption,
	.figure, .footer, .form, .frame, .frameset, .h1, .h2, .h3, .h4, .h5, .h6,
	.head, .header, .hgroup, .hr, .html, .iframe, .img, .input, .keygen, .li,
	.link, .listing, .main, .marquee, .menu, .meta, .nav, .noembed, .noframes,
	.noscript, .object, .ol, .p, .param, .plaintext, .pre, .script, .search,
	.section, .select, .source, .style, .summary, .table, .tbody, .td,
	.template, .textarea, .tfoot, .th, .thead, .title, .tr, .track, .ul, .wbr,
	.xmp,
}

// spec: 13.2.4.2 — the "formatting" category.
FORMATTING :: Tag_Set{.a, .b, .big, .code, .em, .font, .i, .nobr, .s, .small, .strike, .strong, .tt, .u}

// spec: 13.2.4.2 — "has an element in scope" boundary list, HTML members.
SCOPE_HTML :: Tag_Set{.applet, .caption, .html, .table, .td, .th, .marquee, .object, .select, .template}
SCOPE_MATHML :: Tag_Set{.mi, .mo, .mn, .ms, .mtext, .annotation_xml}
SCOPE_SVG :: Tag_Set{.foreignObject, .desc, .title}

// spec: 13.2.6.3 — elements popped by "generate implied end tags".
IMPLIED_END :: Tag_Set{.dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt, .rtc}

// spec: 13.2.6.3 — "generate all implied end tags thoroughly".
IMPLIED_END_THOROUGH :: Tag_Set {
	.caption, .colgroup, .dd, .dt, .li, .optgroup, .option, .p, .rb, .rp, .rt,
	.rtc, .tbody, .td, .tfoot, .th, .thead, .tr,
}

// spec: 13.2.6.4.7 — elements that may be open at </body> or EOF without a
// parse error. Parse errors are not reported, so the set is unused; it is
// kept out of the source rather than half-implemented.

// spec: 13.2.6.4.7 — start tags that close a <p> in button scope and insert.
BLOCK_START :: Tag_Set {
	.address, .article, .aside, .blockquote, .center, .details, .dialog, .dir,
	.div, .dl, .fieldset, .figcaption, .figure, .footer, .header, .hgroup,
	.main, .menu, .nav, .ol, .p, .search, .section, .summary, .ul,
}

// spec: 13.2.6.4.7 — end tags handled by "generate implied end tags, pop
// until the same tag name has been popped".
BLOCK_END :: Tag_Set {
	.address, .article, .aside, .blockquote, .button, .center, .details,
	.dialog, .dir, .div, .dl, .fieldset, .figcaption, .figure, .footer,
	.header, .hgroup, .listing, .main, .menu, .nav, .ol, .pre, .search,
	.section, .select, .summary, .ul,
}

HEADINGS :: Tag_Set{.h1, .h2, .h3, .h4, .h5, .h6}

// spec: 13.2.6.4.4 — start tags "in body" and elsewhere defer to "in head".
HEAD_START :: Tag_Set{.base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title}

// spec: 13.2.6.4.9 — table-section start tags that are parse errors in body.
TABLE_PARTS :: Tag_Set{.caption, .col, .colgroup, .frame, .head, .tbody, .td, .tfoot, .th, .thead, .tr}

// spec: 13.2.6.5 — start tags that break out of foreign content.
FOREIGN_BREAKOUT :: Tag_Set {
	.b, .big, .blockquote, .body, .br, .center, .code, .dd, .div, .dl, .dt,
	.em, .embed, .h1, .h2, .h3, .h4, .h5, .h6, .head, .hr, .i, .img, .li,
	.listing, .menu, .meta, .nobr, .ol, .p, .pre, .ruby, .s, .small, .span,
	.strong, .strike, .sub, .sup, .table, .tt, .u, .ul, .var,
}

// spec: 13.2.6.5 — SVG element names whose case the tokenizer lowercased.
SVG_TAG_ADJUST :: [][2]string {
	{"altglyph", "altGlyph"},
	{"altglyphdef", "altGlyphDef"},
	{"altglyphitem", "altGlyphItem"},
	{"animatecolor", "animateColor"},
	{"animatemotion", "animateMotion"},
	{"animatetransform", "animateTransform"},
	{"clippath", "clipPath"},
	{"feblend", "feBlend"},
	{"fecolormatrix", "feColorMatrix"},
	{"fecomponenttransfer", "feComponentTransfer"},
	{"fecomposite", "feComposite"},
	{"feconvolvematrix", "feConvolveMatrix"},
	{"fediffuselighting", "feDiffuseLighting"},
	{"fedisplacementmap", "feDisplacementMap"},
	{"fedistantlight", "feDistantLight"},
	{"fedropshadow", "feDropShadow"},
	{"feflood", "feFlood"},
	{"fefunca", "feFuncA"},
	{"fefuncb", "feFuncB"},
	{"fefuncg", "feFuncG"},
	{"fefuncr", "feFuncR"},
	{"fegaussianblur", "feGaussianBlur"},
	{"feimage", "feImage"},
	{"femerge", "feMerge"},
	{"femergenode", "feMergeNode"},
	{"femorphology", "feMorphology"},
	{"feoffset", "feOffset"},
	{"fepointlight", "fePointLight"},
	{"fespecularlighting", "feSpecularLighting"},
	{"fespotlight", "feSpotLight"},
	{"fetile", "feTile"},
	{"feturbulence", "feTurbulence"},
	{"foreignobject", "foreignObject"},
	{"glyphref", "glyphRef"},
	{"lineargradient", "linearGradient"},
	{"radialgradient", "radialGradient"},
	{"textpath", "textPath"},
}

// spec: 13.2.6.1 — "adjust SVG attributes".
SVG_ATTR_ADJUST :: [][2]string {
	{"attributename", "attributeName"},
	{"attributetype", "attributeType"},
	{"basefrequency", "baseFrequency"},
	{"baseprofile", "baseProfile"},
	{"calcmode", "calcMode"},
	{"clippathunits", "clipPathUnits"},
	{"diffuseconstant", "diffuseConstant"},
	{"edgemode", "edgeMode"},
	{"filterunits", "filterUnits"},
	{"glyphref", "glyphRef"},
	{"gradienttransform", "gradientTransform"},
	{"gradientunits", "gradientUnits"},
	{"kernelmatrix", "kernelMatrix"},
	{"kernelunitlength", "kernelUnitLength"},
	{"keypoints", "keyPoints"},
	{"keysplines", "keySplines"},
	{"keytimes", "keyTimes"},
	{"lengthadjust", "lengthAdjust"},
	{"limitingconeangle", "limitingConeAngle"},
	{"markerheight", "markerHeight"},
	{"markerunits", "markerUnits"},
	{"markerwidth", "markerWidth"},
	{"maskcontentunits", "maskContentUnits"},
	{"maskunits", "maskUnits"},
	{"numoctaves", "numOctaves"},
	{"pathlength", "pathLength"},
	{"patterncontentunits", "patternContentUnits"},
	{"patterntransform", "patternTransform"},
	{"patternunits", "patternUnits"},
	{"pointsatx", "pointsAtX"},
	{"pointsaty", "pointsAtY"},
	{"pointsatz", "pointsAtZ"},
	{"preservealpha", "preserveAlpha"},
	{"preserveaspectratio", "preserveAspectRatio"},
	{"primitiveunits", "primitiveUnits"},
	{"refx", "refX"},
	{"refy", "refY"},
	{"repeatcount", "repeatCount"},
	{"repeatdur", "repeatDur"},
	{"requiredextensions", "requiredExtensions"},
	{"requiredfeatures", "requiredFeatures"},
	{"specularconstant", "specularConstant"},
	{"specularexponent", "specularExponent"},
	{"spreadmethod", "spreadMethod"},
	{"startoffset", "startOffset"},
	{"stddeviation", "stdDeviation"},
	{"stitchtiles", "stitchTiles"},
	{"surfacescale", "surfaceScale"},
	{"systemlanguage", "systemLanguage"},
	{"tablevalues", "tableValues"},
	{"targetx", "targetX"},
	{"targety", "targetY"},
	{"textlength", "textLength"},
	{"viewbox", "viewBox"},
	{"viewtarget", "viewTarget"},
	{"xchannelselector", "xChannelSelector"},
	{"ychannelselector", "yChannelSelector"},
	{"zoomandpan", "zoomAndPan"},
}

// adjust_svg_tag_name returns the mixed-case SVG element name for a
// lowercased token name (spec 13.2.6.5), or the name unchanged.
adjust_svg_tag_name :: proc(name: string) -> string {
	for pair in SVG_TAG_ADJUST {
		if pair[0] == name {
			return pair[1]
		}
	}
	return name
}

// adjust_svg_attr_name returns the mixed-case SVG attribute name for a
// lowercased token attribute (spec 13.2.6.1), or the name unchanged.
adjust_svg_attr_name :: proc(name: string) -> string {
	for pair in SVG_ATTR_ADJUST {
		if pair[0] == name {
			return pair[1]
		}
	}
	return name
}

// adjust_foreign_attr splits a namespaced attribute name into its local
// name and namespace (spec 13.2.6.1 "adjust foreign attributes"). Names
// that are not in the table come back unchanged in .None.
adjust_foreign_attr :: proc(name: string) -> (local: string, ns: Attr_Namespace) {
	switch name {
	case "xlink:actuate", "xlink:arcrole", "xlink:href", "xlink:role", "xlink:show", "xlink:title", "xlink:type":
		return name[len("xlink:"):], .XLink
	case "xml:lang", "xml:space":
		return name[len("xml:"):], .XML
	case "xmlns":
		return name, .XMLNS
	case "xmlns:xlink":
		return name[len("xmlns:"):], .XMLNS
	}
	return name, .None
}

// is_void_element reports whether `name` is an HTML void element: it never
// has children or an end tag. Used by the html renderer.
is_void_element :: proc(name: string) -> bool {
	switch name {
	case "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr":
		return true
	}
	return false
}
