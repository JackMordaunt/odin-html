#!/usr/bin/env python3
"""fetch-corpus.py — download real pages for the differential tester.

The synthetic benchmark corpus is regular and entity-free; it exercises none of
the constructs the parser gets wrong. Real pages do, which is what makes
scripts/difftest.py productive. Pages are cached under corpus/real/ (gitignored)
so a fetch happens once.

usage:
  scripts/fetch-corpus.py                    # fetch the built-in URL list
  scripts/fetch-corpus.py --urls urls.txt    # one URL per line
"""

import argparse
import concurrent.futures
import hashlib
import pathlib
import urllib.error
import urllib.request

OUT_DIR = pathlib.Path("corpus/real")

# A spread of hand-written markup, CMS output, docs sites, and framework-rendered
# pages: tables, inline formatting, entities, SVG, templates, legacy encodings.
DEFAULT_URLS = [
    "https://en.wikipedia.org/wiki/HTML",
    "https://en.wikipedia.org/wiki/Comparison_of_web_browsers",
    "https://developer.mozilla.org/en-US/docs/Web/HTML/Element/table",
    "https://html.spec.whatwg.org/multipage/parsing.html",
    "https://news.ycombinator.com/",
    "https://www.w3.org/TR/html52/",
    "https://github.com/odin-lang/Odin",
    "https://pkg.go.dev/golang.org/x/net/html",
    "https://stackoverflow.com/questions/tagged/html",
    "https://www.bbc.co.uk/news",
    "https://arxiv.org/list/cs.PL/recent",
    "https://lexbor.com/docs/lexbor/",
]

UA = "odin-html-difftest/1.0 (+https://github.com/; corpus fetch for parser testing)"


def fetch(url: str) -> str:
    name = hashlib.sha1(url.encode()).hexdigest()[:12] + ".html"
    dest = OUT_DIR / name
    if dest.exists():
        return f"cached  {url} -> {dest}"
    try:
        req = urllib.request.Request(url, headers={"User-Agent": UA})
        with urllib.request.urlopen(req, timeout=30) as resp:
            dest.write_bytes(resp.read())
        return f"fetched {url} -> {dest}"
    except (urllib.error.URLError, urllib.error.HTTPError, TimeoutError) as exc:
        return f"FAILED  {url}: {exc}"


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--urls", type=pathlib.Path, help="file with one URL per line")
    args = ap.parse_args()

    urls = DEFAULT_URLS
    if args.urls:
        urls = [ln.strip() for ln in args.urls.read_text().splitlines() if ln.strip()]

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        for line in pool.map(fetch, urls):
            print(line)

    count = len(list(OUT_DIR.glob("*.html")))
    print(f"{count} page(s) in {OUT_DIR}")
    print("next: scripts/difftest.py corpus/real/")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
