#!/usr/bin/env bash
# conformance.sh — verify corpus integrity, run the conformance suites, gate.
#
# Order matters: corpus integrity is checked before anything is compiled, so a
# tampered corpus can never produce a green run. Reports land in build/
# conformance/ and are diffed against tests/conformance/expectations/ by
# scripts/conformance_check.py, which fails closed.
#
# Usage:
#   scripts/conformance.sh          # verify + run + gate (used by build.sh)
#   scripts/conformance.sh --report # run only, leave reports for inspection
set -euo pipefail

cd "$(dirname "$0")/.."

OUT_DIR="build/conformance"
mkdir -p "$OUT_DIR"

scripts/verify-corpus.sh

TREE_REPORT="$OUT_DIR/tree-construction.json"
TOK_REPORT="$OUT_DIR/tokenizer.json"
ENC_REPORT="$OUT_DIR/encoding.json"
TREE_ERRORS_REPORT="$OUT_DIR/tree-construction-errors.json"
TOK_ERRORS_REPORT="$OUT_DIR/tokenizer-errors.json"

rm -f "$TREE_REPORT" "$TOK_REPORT" "$ENC_REPORT" "$TREE_ERRORS_REPORT" "$TOK_ERRORS_REPORT"

odin test ./parser -define:CONFORMANCE=true -define:REPORT_PATH="$PWD/$TREE_REPORT" \
	-define:ENCODING_REPORT_PATH="$PWD/$ENC_REPORT" \
	-define:TREE_ERRORS_REPORT_PATH="$PWD/$TREE_ERRORS_REPORT" > "$OUT_DIR/parser.log" 2>&1 ||
	{
		echo "conformance: FAIL — parser suite did not complete; see $OUT_DIR/parser.log" >&2
		exit 1
	}
odin test ./tokenizer -define:CONFORMANCE=true -define:REPORT_PATH="$PWD/$TOK_REPORT" \
	-define:TOKENIZER_ERRORS_REPORT_PATH="$PWD/$TOK_ERRORS_REPORT" > "$OUT_DIR/tokenizer.log" 2>&1 ||
	{
		echo "conformance: FAIL — tokenizer suite did not complete; see $OUT_DIR/tokenizer.log" >&2
		exit 1
	}

if [ "${1:-}" = "--report" ]; then
	echo "reports written to $OUT_DIR"
	exit 0
fi

status=0
scripts/conformance_check.py --suite tree-construction --report "$TREE_REPORT" || status=1
scripts/conformance_check.py --suite tokenizer --report "$TOK_REPORT" || status=1
scripts/conformance_check.py --suite encoding --report "$ENC_REPORT" || status=1
scripts/conformance_check.py --suite tree-construction-errors --report "$TREE_ERRORS_REPORT" || status=1
scripts/conformance_check.py --suite tokenizer-errors --report "$TOK_ERRORS_REPORT" || status=1
exit "$status"
