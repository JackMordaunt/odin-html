# Conformance corpus provenance

These corpora are **upstream ground truth**. They are never edited, trimmed,
reordered, or regenerated to match this implementation. A failing case is
recorded in `expectations/` as a failure; it is not deleted and its expected
output is not rewritten.

`scripts/verify-corpus.sh` enforces this by digest (`MANIFEST.sha256`) and runs
before anything is compiled.

## Tree construction — `parser/html5lib-tests/tree-construction/*.dat`

| field | value |
|---|---|
| upstream | <https://github.com/web-platform-tests/wpt> |
| path | `html/syntax/parsing/resources/*.dat` |
| commit | `37cfee8549b687f1cb0bc8cf772a81ab86de657d` |
| commit date | 2026-07-22 |
| fetched | 2026-07-27 |
| files | 61 |
| cases | 1934 (1698 runnable, 236 skipped: 196 fragment, 40 scripting-flag) |

The html5lib project moved these tests to web-platform-tests; the
`html5lib/html5lib-tests` repository no longer carries a `tree-construction`
directory. The format is documented in
`html/syntax/parsing/resources/README.md` upstream.

Refresh with:

```sh
curl -s "https://api.github.com/repos/web-platform-tests/wpt/contents/html/syntax/parsing/resources" \
  | python3 -c "import json,sys;[print(f['download_url']) for f in json.load(sys.stdin) if f['name'].endswith('.dat')]" \
  | xargs -P 8 -n 1 curl -sO
```

## Tokenizer — `tokenizer/html5lib-tests/json/*.test`

| field | value |
|---|---|
| upstream | <https://github.com/html5lib/html5lib-tests> |
| path | `tokenizer/*.test` (JSON despite the extension) |
| commit | `0b8d24c160a811555fa16119903e14143b07687a` |
| commit date | 2023-04-26 |
| fetched | 2026-07-27 |
| files | 14 |
| cases | 7036 after expanding `initialStates` (6980 runnable, 56 skipped: `lastStartTag`) |

`tokenizer/html5lib-tests/tokenizer/*.test` is a **derived** artifact: the line
oriented form the Odin harness reads, produced by
`scripts/convert_tok_tests.py` from the JSON above. `verify-corpus.sh`
regenerates it and fails if the checked-in copy differs, so the derived files
cannot drift from upstream either.


## Encoding — `parser/html5lib-tests/encoding/*.dat`

| field | value |
|---|---|
| upstream | <https://github.com/html5lib/html5lib-tests> |
| path | `encoding/*.dat` |
| commit | `224991ec10db04f056a89eed8b0bd8695fd2950e` |
| commit date | 2026-06-26 |
| fetched | 2026-08-26 |
| files | 3 |
| cases | 82 |

Byte-identical to `master` on the fetch date. The `chardet/` and `scripted/`
subdirectories upstream are not vendored (autodetection heuristics and
script-dependent cases are out of scope).

## Encoding Standard data — `parser/encoding-standard/*.json`

| field | value |
|---|---|
| upstream | <https://encoding.spec.whatwg.org/> |
| files | `encodings.json` (names and labels), `indexes.json` (decoder indexes) |
| fetched | 2026-08-26 |
| sha256 | `078212b3697f60b81225b6671bd9da2604497abff0aa8e96e4d46605c02ac9e7`, `b7c8961095f0b4cae8f4a16a5011e7c84047a60c1277e28ee8df9e56074ee509` |
