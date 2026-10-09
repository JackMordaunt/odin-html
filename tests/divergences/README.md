# tests/divergences — the differential bug queue

`scripts/difftest.py` writes a `<sha1>.html` repro and a `<sha1>.diff` here for
every input on which two of the three oracles — lexbor 3.0.0
(`scripts/oracle/lexbor_dump.c`), Chrome (`scripts/oracle/blink_dump.py`) and
`golang.org/x/net/html` v0.57.0 (`scripts/oracle/go_dump/`) — disagree with
odin-html. An empty directory means no confirmed divergence is known. Delete a
pair only when `difftest.py` no longer reproduces it.

The vote exists because every oracle is wrong somewhere. The constructs below
were found by `scripts/difffuzz.sh`, traced against the spec by hand, and
checked against the html5lib corpus where it has a case. They are listed so
nobody re-investigates them.

## lexbor 3.0.0

| input | lexbor 3.0.0 | spec (odin-html, Chrome, x/net/html) |
|---|---|---|
| `<table><image></table>` | drops the element | `<image>` becomes `<img>` (§13.2.6.4.7) and is foster-parented before the table |
| `a<!` | comment text is `a` | bogus comment at EOF is empty; the text stays text (§13.2.5.42) |
| `<h4><svg><object></body></h4><s>` | `<s>` inside `<h4>` | `</h4>` reaches the HTML `h4` through the foreign ancestors and closes it (§13.2.6.5 end tag loop) |
| `<h6><svg><title>x</applet></h2><a/>` | `<a>` in `<body>` | `svg title` is a scope boundary, so `</h2>` is ignored and `<a>` stays inside the title (§13.2.4.2) |
| `<font><table><small/><marquee></table></font>x` | `x` inside a `<font>` | the marquee's marker is still on the AFE, so `</font>` finds no formatting element and `x` is inserted under a reconstructed `<small>` in `<body>` (§13.2.6.4.7 adoption agency step 4) |
| `<menu class="><head alt=application/xhtml+xml src="hidden" name=<><textarea>`↵`&amp;<b>` | `<b>` element inside `<textarea>` | RCDATA never produces tags: `&<b>` is text (§13.2.5.2) |
| `😀<a a=1 a=2 =h><code xmlns="</html" charset><nav disabled="  " id><em selecte /><e><di\x14><<u charset=&#xZZ;><summary xml:lang encoding=text/html>< <a>` | reconstructs a second `<a>` around the new one | the adoption agency removed every `a` from the AFE, so nothing is reconstructed (§13.2.6.4.7 "a" start tag) |

| `<a><code><div><u><r><g><b><noscript><a>` | wraps the second `<a>` in a reconstructed `<a>` | the inner-loop counter removes `u` from the AFE and the last clone is popped with no furthest block, so no `a` is left to reconstruct (§13.2.6.4.7 adoption agency steps 13.4, 4.7) |

The `<textarea>` and `<summary>` rows do not shrink further against lexbor:
the fuzz inputs are the minimal known repros.

Checked against lexbor master `1c9970f` (2026-08-14): the `</h4>`, `</h2>`
and `</font>` rows are fixed there; the `<image>`, `a<!`, `<textarea>`,
`<summary>` and `<noscript>` rows still reproduce. lexbor issue #187 (2023)
discusses the adoption-agency inner-loop step behind the last two but has no
test case; none of the others has an issue on the tracker.

## Chrome (Blink)

| input | Chrome | spec (odin-html, lexbor, x/net/html) |
|---|---|---|
| `<h1>\x00x` | drops NUL in the data state before the tree builder sees it; after `</html>` this changes which insertion mode the next token lands in, and `<\x00` yields `<\uFFFD` | the tokenizer emits U+0000 and the tree builder ignores it (§13.2.5.1, §13.2.6.4.7); `plain-text-unsafe.dat` covers this |
| `<svg><foreignObject><![CDATA[x]]>` | bogus comment | CDATA is allowed whenever the adjusted current node is not in the HTML namespace; HTML integration points do not matter (§13.2.5.42); `html5test-com.dat` expects text `x` |
| `<nobr>x<search><nobr>y` | `search` is not special, so the second `<nobr>` closes the first | `search` is in the special category (§13.2.4.2); the adoption agency uses it as the furthest block |

`x/net/html` v0.57.0 predates the `search` element and shares the last row,
so on `<search>` two of three oracles are wrong together and the vote fails.
`scripts/fuzz.odin --dump` therefore emits neither NUL nor `<search>`.
