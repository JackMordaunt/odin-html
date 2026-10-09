#!/usr/bin/env python3
"""inspect_conformance.py — review the conformance diff before blessing.

The gate (conformance_check.py) tells you the diff is safe: no regressions,
holdout moved with train. This tool tells you what the diff *is*: which cases
changed, what their inputs look like, and (for tree-construction) what the
current parser now produces vs. the corpus expectation.

Report/output keys are content digests (<file>#<fnv64a(case bytes)>, computed
by conformance/report.odin), so a changed key carries no semantic signal on its
own. This tool reverse-looks-up each changed ID by re-parsing the corpus with
the same digest scheme the Odin harnesses use:

  tree-construction: fnv64a(input \x00 expected)        [parser/conformance_test.odin]
  tokenizer:         fnv64a(input \x00 expected_joined \x00 state_name \x00 last_start_tag)
                                                      [tokenizer/conformance_test.odin]

Read-only: it never writes to expectations, the corpus, or the log.

Usage:
  scripts/inspect_conformance.py                       # summarize both suites
  scripts/inspect_conformance.py --suite tree-construction
  scripts/inspect_conformance.py --show-got            # diff want vs fresh parser output
  scripts/inspect_conformance.py --regressions-only    # only pass -> fail (gate would block)
"""

import argparse
import difflib
import glob
import json
import pathlib
import subprocess
import sys

EXPECTATIONS_DIR = pathlib.Path("tests/conformance/expectations")
REPORTS_DIR = pathlib.Path("build/conformance")

CORPUS_DIRS = {
    "tree-construction": ("parser/html5lib-tests/tree-construction", (".dat", ".test")),
    "tokenizer": ("tokenizer/html5lib-tests/tokenizer", (".test",)),
}

# tokenizer/conformance_test.odin: parse_initial_state returns an enum whose
# %v name is folded into the digest. Map the corpus #initialState line to that
# exact %v name.
INITIAL_STATE_NAMES = {
    b"Data": b"Data",
    b"Data state": b"Data",
    b"RCDATA": b"RCDATA",
    b"RCDATA state": b"RCDATA",
    b"RAWTEXT": b"Raw_Text",
    b"RAWTEXT state": b"Raw_Text",
    b"Script_Data": b"Script_Data",
    b"Script data state": b"Script_Data",
    b"PLAINTEXT": b"PLAINTEXT",
    b"PLAINTEXT state": b"PLAINTEXT",
    b"CDATA_Section": b"CDATA_Section",
    b"CDATA section state": b"CDATA_Section",
}


def fnv64a_hex(data: bytes) -> str:
    """Match conformance/report.odin: core:hash.fnv64a over the bytes."""
    h = 0xCBF29CE484222325
    for b in data:
        h = ((h ^ b) * 0x100000001B3) & 0xFFFFFFFFFFFFFFFF
    return f"{h:016x}"


# ---------------------------------------------------------------------------
# Corpus parsers — mirror the Odin harnesses exactly, or digests won't resolve.
# They operate on raw bytes, like the `string(data)` casts in the Odin code,
# because parts of the corpus (`domjs-unsafe.dat`, some .test files) are not
# valid UTF-8 and must hash identically.
# ---------------------------------------------------------------------------


def parse_tree_cases(path: str):
    """Mirror parser/conformance_test.odin:parse_cases.

    Yields (input, expected, fragment_context, scripting); the first two are
    bytes and are all the digest uses.
    """
    lines = open(path, "rb").read().split(b"\n")
    i = 0
    while i < len(lines):
        if not lines[i].startswith(b"#data"):
            i += 1
            continue
        i += 1
        input_lines = []
        while i < len(lines) and not lines[i].startswith(b"#"):
            input_lines.append(lines[i])
            i += 1
        expected = b""
        have_doc = False
        fragment = ""
        scripting = False
        while i < len(lines) and lines[i].startswith(b"#") and lines[i] != b"#data":
            directive = lines[i]
            i += 1
            if directive == b"#errors" or directive == b"#new-errors":
                while i < len(lines) and not lines[i].startswith(b"#"):
                    i += 1
            elif directive == b"#document-fragment":
                if i < len(lines) and not lines[i].startswith(b"#"):
                    fragment = lines[i].strip().decode()
                    i += 1
            elif directive == b"#script-on":
                scripting = True
            elif directive == b"#script-off":
                scripting = False
            elif directive == b"#document":
                doc_lines = []
                while i < len(lines) and not lines[i].startswith(b"#"):
                    doc_lines.append(lines[i])
                    i += 1
                while doc_lines and doc_lines[-1] == b"":
                    doc_lines.pop()
                expected = b"\n".join(doc_lines)
                have_doc = True
            else:
                while i < len(lines) and not lines[i].startswith(b"#"):
                    i += 1
        if have_doc:
            yield b"\n".join(input_lines), expected, fragment, scripting


def parse_tokenizer_cases(path: str):
    """Mirror tokenizer/conformance_test.odin:parse_conformance_file.

    Yields (input, expected_joined, state_name, last_start_tag) as bytes.
    """
    lines = open(path, "rb").read().split(b"\n")
    i = 0
    while i < len(lines):
        if lines[i] != b"#data":
            i += 1
            continue
        i += 1
        data_lines = []
        while i < len(lines) and not lines[i].startswith(b"#"):
            data_lines.append(lines[i])
            i += 1
        input_str = b"\n".join(data_lines)
        expected_lines = []
        state_name = b"Data"
        last_start_tag = b""
        while i < len(lines) and lines[i].startswith(b"#") and lines[i] != b"#data":
            directive = lines[i]
            i += 1
            if directive == b"#errors":
                while i < len(lines) and not lines[i].startswith(b"#"):
                    i += 1
            elif directive == b"#output":
                while i < len(lines) and not lines[i].startswith(b"#"):
                    if lines[i] != b"":
                        expected_lines.append(lines[i])
                    i += 1
            elif directive == b"#initialState":
                if i < len(lines) and not lines[i].startswith(b"#"):
                    state_name = INITIAL_STATE_NAMES.get(lines[i].strip(), b"Data")
                    i += 1
            elif directive == b"#lastStartTag":
                if i < len(lines) and not lines[i].startswith(b"#"):
                    last_start_tag = lines[i]
                    i += 1
            else:
                while i < len(lines) and not lines[i].startswith(b"#"):
                    i += 1
        yield input_str, b"\n".join(expected_lines), state_name, last_start_tag


def corpus_index(suite: str) -> dict:
    """Map every corpus case ID (with duplicate suffixing) to its case tuple.

    Reproduces conformance/report.odin:report_add: a byte-identical duplicate
    case inside one file collides on <file>#<digest>, so the 2nd occurrence is
    keyed `...-2`, the 3rd `...-3`, ...
    """
    corpus_dir, suffixes = CORPUS_DIRS[suite]
    index = {}
    seen = {}
    for path in sorted(glob.glob(str(pathlib.Path(corpus_dir) / "*"))):
        if not path.endswith(suffixes):
            continue
        fname = pathlib.Path(path).name
        cases = parse_tree_cases(path) if suite == "tree-construction" else parse_tokenizer_cases(path)
        for case in cases:
            # The tree digest covers (input, expected); the fragment context
            # and scripting flag are for --show-got only.
            digest_parts = case[:2] if suite == "tree-construction" else case
            digest = fnv64a_hex(b"\x00".join(digest_parts))
            base_id = f"{fname}#{digest}"
            count = seen.get(base_id, 0)
            seen[base_id] = count + 1
            case_id = base_id if count == 0 else f"{base_id}-{count + 1}"
            index[case_id] = case
    return index


# ---------------------------------------------------------------------------
# Diff computing
# ---------------------------------------------------------------------------


def load_cases(path: pathlib.Path) -> dict:
    return json.loads(path.read_text())["cases"]


def classify_changes(exp: dict, got: dict) -> dict:
    """Group IDs whose statuses differ. Includes absent-on-either-side."""
    changes = {"newly pass": [], "REGRESSION": [], "skip change": [], "other": []}
    for case_id in sorted(set(exp) | set(got)):
        before = exp.get(case_id, {}).get("status", "<absent>")
        after = got.get(case_id, {}).get("status", "<absent>")
        if before == after:
            continue
        if before == "pass":
            changes["REGRESSION"].append((case_id, before, after))
        elif after == "pass":
            changes["newly pass"].append((case_id, before, after))
        elif before.startswith("skip:") or after.startswith("skip:"):
            changes["skip change"].append((case_id, before, after))
        else:
            changes["other"].append((case_id, before, after))
    return changes


def run_got(suite: str, case: tuple) -> str:
    """Produce fresh parser output for a case. Only tree-construction has a CLI."""
    treedump = pathlib.Path("treedump")
    if not treedump.exists():
        return "(./treedump not found — build it: odin build cmd/treedump -out:treedump -o:speed)"
    cmd = ["./treedump"]
    if len(case) >= 3 and case[2]:
        cmd += ["--fragment", case[2]]
    if len(case) >= 4 and case[3]:
        cmd.append("--scripting")
    out = subprocess.run(cmd, input=case[0], capture_output=True).stdout
    return out.decode("utf-8", errors="replace")


def display(b: bytes) -> str:
    """Render corpus bytes for the terminal; non-UTF-8 shown as escapes."""
    return repr(b.decode("utf-8", errors="backslashreplace"))


def show_case(suite: str, case_id: str, before: str, after: str, case, show_got: bool):
    print(f"  {case_id}: {before} -> {after}")
    input_bytes = case[0]
    print(f"    input: {display(input_bytes)}")
    if show_got and suite == "tree-construction":
        want = case[1].decode("utf-8", errors="replace").rstrip("\n")
        got = run_got(suite, case).rstrip("\n")
        if want == got:
            print("    output matches corpus expectation ✓")
        else:
            diff = difflib.unified_diff(
                want.splitlines(), got.splitlines(), "want (corpus)", "got (current parser)", lineterm=""
            )
            for line in diff:
                print(f"    {line}")
    elif suite == "tree-construction":
        if len(case[1]) < 120:
            print(f"    want: {display(case[1])}")
        else:
            print(f"    want: [{len(case[1])} bytes, use --show-got]")
    else:
        if len(case) >= 3 and case[2] and case[2] != b"Data":
            print(f"    #initialState: {display(case[2])}")
        if len(case) >= 4 and case[3]:
            print(f"    #lastStartTag: {display(case[3])}")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", choices=sorted(CORPUS_DIRS), help="inspect one suite (default: both)")
    ap.add_argument("--show-got", action="store_true", help="diff corpus want vs fresh parser output (tree-construction: runs ./treedump)")
    ap.add_argument("--regressions-only", action="store_true", help="show only pass -> fail changes")
    ap.add_argument("--report", type=pathlib.Path, help="override report path (default: build/conformance/<suite>.json)")
    args = ap.parse_args()

    suites = [args.suite] if args.suite else sorted(CORPUS_DIRS)
    rc = 0
    for suite in suites:
        exp_path = EXPECTATIONS_DIR / f"{suite}.json"
        got_path = args.report or (REPORTS_DIR / f"{suite}.json")
        if not exp_path.exists():
            print(f"no expectations file: {exp_path}", file=sys.stderr)
            rc = 1
            continue
        if not got_path.exists():
            print(f"no report at {got_path} — run scripts/conformance.sh --report first", file=sys.stderr)
            rc = 1
            continue
        exp = load_cases(exp_path)
        got = load_cases(got_path)
        changes = classify_changes(exp, got)

        total_changes = sum(len(v) for v in changes.values())
        print(f"=== {suite}: {total_changes} case(s) changed vs expectations ===")
        print(
            f"    newly pass {len(changes['newly pass'])}, "
            f"REGRESSIONS {len(changes['REGRESSION'])}, "
            f"skip changes {len(changes['skip change'])}, "
            f"other {len(changes['other'])}"
        )
        if changes["REGRESSION"]:
            rc = 1

        if total_changes == 0:
            print("    (report matches the blessed baseline)")
            continue

        index = None
        order = ["REGRESSION"] if args.regressions_only else ["REGRESSION", "newly pass", "skip change", "other"]
        for kind in order:
            lst = changes[kind]
            if not lst:
                continue
            print(f"--- {kind} ({len(lst)}) ---")
            if index is None:
                index = corpus_index(suite)
            unresolved = 0
            for case_id, before, after in lst:
                case = index.get(case_id)
                if case is None:
                    unresolved += 1
                    continue
                show_case(suite, case_id, before, after, case, args.show_got)
            if unresolved:
                print(f"    ({unresolved} id(s) not resolved to a corpus case — corpus may have changed)")
        print("")

    return rc


if __name__ == "__main__":
    sys.exit(main())
