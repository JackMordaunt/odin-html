#!/usr/bin/env python3
"""Generate the benchmark corpus used by bench/main.odin.

Usage: gen-bench-corpus.py [--size SIZE] OUTPUT.html

Without --size, emits the standard ~650KB realistic page. With --size
(e.g. 100M, 1G, or a plain byte count), the page body repeats until the
output reaches at least that size — one valid document, not concatenated
documents, so parse and query results stay meaningful.

Note: the lexer cursor is u32, so inputs are capped at 4GB; parsing a 1GB
file peaks around ~5GB RSS.
"""
import argparse
import random
import sys

UNITS = {"K": 1024, "M": 1024**2, "G": 1024**3}


def parse_size(text: str) -> int:
    text = text.strip().upper().removesuffix("B")
    unit = 1
    if text and text[-1] in UNITS:
        unit = UNITS[text[-1]]
        text = text[:-1]
    try:
        return int(float(text) * unit)
    except ValueError:
        raise argparse.ArgumentTypeError(f"invalid size: {text!r} (try 650K, 100M, 1G)")


def build_body() -> str:
    random.seed(42)
    out = ['<nav class="navbar navbar-dark"><ul class="nav-list">']
    for i in range(20):
        out.append(f'<li class="nav-item"><a href="/page/{i}" class="nav-link">Page {i}</a></li>')
    out.append("</ul></nav>")
    for s in range(200):
        featured = "featured" if s % 7 == 0 else "standard"
        out.append(f'<section id="section-{s}" class="content-section {featured}">')
        out.append(f'<h2 class="section-title">Section {s}</h2>')
        for a in range(5):
            out.append(f'<article class="post" data-post-id="{s}-{a}">')
            out.append(
                f'<h3 class="post-title"><a href="/post/{s}/{a}">Post {a} of section {s}</a></h3>'
            )
            padding = "Extended text here for padding. " * random.randint(1, 4)
            out.append(
                f'<p class="post-summary">Lorem ipsum dolor sit amet, '
                f"consectetur adipiscing elit. {padding}</p>"
            )
            out.append('<ul class="tag-list">')
            for t in range(random.randint(1, 5)):
                out.append(
                    f'<li class="tag tag-{t}"><a href="/tag/{t}" class="tag-link">tag{t}</a></li>'
                )
            out.append("</ul>")
            out.append(
                f'<div class="post-meta"><span class="author">author{a}</span>'
                f'<time datetime="2026-0{a % 9 + 1}-01">date</time></div>'
            )
            out.append("</article>")
        out.append("</section>")
    out.append('<footer id="footer" class="site-footer"><p>© 2026</p></footer>')
    return "".join(out)


HEAD = (
    '<!DOCTYPE html><html><head><title>Bench Corpus</title>'
    "<style>body{margin:0}</style></head><body>"
)
TAIL = '<script>console.log("if (a < b) { init(); }")</script></body></html>'
U32_MAX = 2**32


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--size", type=parse_size, default=None, help="minimum size, e.g. 1G")
    parser.add_argument("output", help="output .html path")
    args = parser.parse_args()

    body = build_body()
    reps = 1
    if args.size is not None:
        if args.size >= U32_MAX:
            sys.exit("error: the lexer's u32 cursor caps inputs below 4GB")
        reps = max(1, (args.size - len(HEAD) - len(TAIL)) // len(body) + 1)

    with open(args.output, "w") as f:
        f.write(HEAD)
        f.writelines(body for _ in range(reps))
        f.write(TAIL)


if __name__ == "__main__":
    main()
