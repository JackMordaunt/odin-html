#!/usr/bin/env python3
"""convert_tok_tests.py — convert html5lib JSON tokenizer tests to .test format.

The vendored html5lib tokenizer test files (tokenizer/html5lib-tests/tokenizer/*.test)
are JSON documents of the shape:

    {"tests": [
      {"description": "...",
       "input": "...",
       "output": [["Character", "a"], "ParseError", ["EOF"]],
       "initialStates": ["Data state"],
       "lastStartTag": "a",
       "doubleEscaped": false}
    ]}

This script reads one such JSON file and rewrites it as the line-oriented
`.test` format consumed by the Odin conformance harness:

    #data
    <input>
    #errors
    #output
    ["Character", "a"]
    ["ParseError"]
    ["EOF"]
    #initialState
    Data state
    #lastStartTag
    a

Notable behaviors:
  * `doubleEscaped: true` — the input/output strings contain literal
    "\\uHHHH" sequences (a backslash, 'u', and four hex digits) that stand
    for the actual Unicode code point. These are converted to the real
    character in both the input and every string element of the output
    arrays.
  * `initialStates` omitted — defaults to ["Data state"]. The
    #initialState directive is omitted entirely when the state is
    "Data state" (the tokenizer default), and emitted otherwise. When a
    test lists multiple initial states, one .test case is emitted per
    state.
  * `lastStartTag` omitted — the #lastStartTag directive is omitted.
  * Bare "ParseError" strings in the output array are emitted as the line
    ["ParseError"].
  * Array output entries are serialized with json.dumps(ensure_ascii=False)
    so that non-ASCII characters are written as raw UTF-8 (matching the
    tokenizer's token_to_string serializer, which only escapes C0
    controls). The default separators (", ", ": ") match the serializer's
    attribute/object formatting.

Usage:
    python3 scripts/convert_tok_tests.py <input.test> <output.test>
"""

import json
import re
import sys

# Matches a literal "\uHHHH" sequence (backslash, u, four hex digits).
_U_ESCAPE = re.compile(r"\\u([0-9a-fA-F]{4})")


def unescape_double(s):
    """Replace literal \\uHHHH sequences with the actual Unicode character."""
    return _U_ESCAPE.sub(lambda m: chr(int(m.group(1), 16)), s)


def unescape_double_in_entry(entry):
    """Apply unescape_double to every string within a JSON output entry.

    Output entries are either the bare string "ParseError" or arrays whose
    elements may be strings (or, for attribute objects, string-keyed dicts).
    Non-string values are left untouched.
    """
    if isinstance(entry, str):
        return unescape_double(entry)
    if isinstance(entry, list):
        return [unescape_double_in_entry(e) for e in entry]
    if isinstance(entry, dict):
        return {unescape_double(k): unescape_double_in_entry(v) for k, v in entry.items()}
    return entry


def serialize_output_entry(entry):
    """Serialize one output entry to a single .test output line.

    The bare string "ParseError" becomes ["ParseError"]; any other entry
    (an array) is JSON-serialized with ensure_ascii=False.
    """
    if entry == "ParseError":
        return '["ParseError"]'
    return json.dumps(entry, ensure_ascii=False)


def emit_case(out, test, state):
    """Write one .test case for `test` starting in `state`."""
    double = bool(test.get("doubleEscaped", False))

    raw_input = test.get("input", "")
    if double:
        raw_input = unescape_double(raw_input)

    # The input is always followed by exactly one terminator, so an input that
    # itself ends in "\n" is written as two newlines and the harness (which
    # joins the body lines with "\n") reads it back exactly. Writing only one
    # made "<!--" and "<!--\n" indistinguishable.
    out.write("#data\n")
    out.write(raw_input)
    out.write("\n")

    out.write("#errors\n")

    out.write("#output\n")
    for entry in test.get("output", []):
        if double:
            entry = unescape_double_in_entry(entry)
        out.write(serialize_output_entry(entry))
        out.write("\n")

    # Only emit #initialState for non-default states. "Data state" is the
    # tokenizer default and is omitted to match the harness convention.
    if state != "Data state":
        out.write("#initialState\n")
        out.write(state)
        out.write("\n")

    last_start_tag = test.get("lastStartTag")
    if last_start_tag:
        out.write("#lastStartTag\n")
        out.write(last_start_tag)
        out.write("\n")


def convert(in_path, out_path):
    with open(in_path, "r", encoding="utf-8") as f:
        data = json.load(f)

    # xmlViolation.test uses the "xmlViolationTests" key instead of "tests".
    tests = data.get("tests") or data.get("xmlViolationTests") or []
    with open(out_path, "w", encoding="utf-8", errors="surrogatepass") as out:
        for test in tests:
            states = test.get("initialStates")
            if not states:
                states = ["Data state"]
            for state in states:
                emit_case(out, test, state)


def main(argv):
    if len(argv) != 3:
        sys.stderr.write(
            "usage: %s <input.test> <output.test>\n" % argv[0]
        )
        return 2
    convert(argv[1], argv[2])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
