#!/usr/bin/env python3
"""Generate the benchmark corpus used by bench/main.odin (~650KB realistic page).

Usage: gen-bench-corpus.py OUTPUT.html
"""
import random
import sys

random.seed(42)
out = [
    '<!DOCTYPE html><html><head><title>Bench Corpus</title>'
    "<style>body{margin:0}</style></head><body>"
]
out.append('<nav class="navbar navbar-dark"><ul class="nav-list">')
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
out.append('<script>console.log("if (a < b) { init(); }")</script>')
out.append("</body></html>")
open(sys.argv[1], "w").write("".join(out))
