# Conformance baseline log

Every row is a blessed baseline move. Written by scripts/bless_conformance.py;
do not edit by hand. A row whose pass count rises while `corpus sha` changes in
the same commit deserves scrutiny: the corpus should be stable across
implementation work.

| date | suite | pass/runnable | rate | train | holdout | corpus sha | reason |
|---|---|---|---|---|---|---|---|
| 2026-07-27 | tree-construction | 595/1698 | 35.0% | 33.0% | 42.5% | 041c8baed91a | initial baseline on pristine upstream corpus (wpt 37cfee85) |
| 2026-07-27 | tokenizer | 5958/6980 | 85.4% | 84.9% | 87.4% | 041c8baed91a | initial baseline on pristine upstream corpus (html5lib-tests 0b8d24c1) |
| 2026-08-25 | tree-construction | 666/1698 | 39.2% | 37.2% | 46.7% | 041c8baed91a | doctype public/system ids + quirks mode (spec 13.2.6.4.1, table rule 13.2.6.4.7) |
| 2026-08-25 | tree-construction | 1925/1934 | 99.5% | 99.7% | 99.0% | 041c8baed91a | insertion-mode tree builder + quirks/doctype ids; 1259 newly pass scripted/script-flag cases now scored (train 99.7% holdout 99.0%); 4 scripted_* fail where skip:script-flag was dropped |
| 2026-08-25 | tokenizer | 6993/7036 | 99.4% | 99.6% | 98.6% | 041c8baed91a | entities table + last-start-tag + doctype states; 1046 newly pass (train 99.6%, holdout 98.6%); 11 declared regressions: <? PI tokenisation (spec 13.2.5.72-76) vs corpus bogus-comment expectation |
| 2026-08-26 | tree-construction | 1929/1934 | 99.7% | 99.9% | 99.0% | 041c8baed91a | selectedcontent mirroring as post-parse pass (HTML 4.10.10) |
| 2026-08-26 | tokenizer | 6996/7036 | 99.4% | 99.6% | 98.7% | ea60ad389da5 | XML infoset coercion flag (spec 13.2.9) |
| 2026-08-26 | encoding | 82/82 | 100.0% | 100.0% | 100.0% | ea60ad389da5 | initial baseline: encoding sniffing algorithm (spec 13.2.3.2), html5lib-tests 224991ec |
| 2026-08-26 | tree-construction-errors | 287/295 | 97.3% | 97.2% | 97.7% | ea60ad389da5 | initial baseline: #new-errors parse error codes (spec 13.2.2); 8 fail on pre-PI corpus codes |
| 2026-08-26 | tokenizer-errors | 6993/7036 | 99.4% | 99.4% | 99.5% | ea60ad389da5 | initial baseline: JSON errors arrays (spec 13.2.2); 43 fail on pre-PI codes, lone surrogates, one missing errors key |
| 2026-08-26 | tokenizer | 7024/7036 | 99.8% | 99.9% | 99.6% | b6d7af44b5c9 | corpus refresh: convert_tok_tests.py keeps trailing-newline inputs; 46 case ids replaced (18 were -2 duplicates), 28 newly measurable cases pass, 0 real regressions |
| 2026-08-26 | tree-construction | 1930/1934 | 99.8% | 99.7% | 100.0% | b6d7af44b5c9 | corpus reader drops trailing blank lines of #document; every case id changes; 1 newly pass, 0 real regressions |
