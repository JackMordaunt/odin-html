#!/usr/bin/env bash
# difffuzz.sh — differential fuzzing against the lexbor oracle.
#
# The fuzzer's --dump mode writes generated documents (restricted to the
# constructs lexbor 3.0.0 parses by the current spec); difftest.py then parses
# every one with cmd/treedump and scripts/oracle/lexbor_dump.c, diffs the
# trees, puts each divergence to the lexbor/Chrome/x-net-html vote, and
# minimizes the confirmed ones into tests/divergences/. Unlike the
# conformance corpora these inputs did not exist when the code was written,
# so agreement here is evidence of generalization, not memorization.
#
# Usage:
#   scripts/difffuzz.sh                # 2000 inputs, default seed
#   scripts/difffuzz.sh 20000 42       # 20000 inputs, seed 42
#
# Exit status is difftest.py's: 1 if any divergence was found.
set -euo pipefail

cd "$(dirname "$0")/.."

ITERATIONS="${1:-2000}"
SEED="${2:-}"
DIR="build/difffuzz"

trash "$DIR" 2> /dev/null || rm -r "$DIR" 2> /dev/null || true
mkdir -p "$DIR"

if [ -n "$SEED" ]; then
	odin run scripts/fuzz.odin -file -- "$ITERATIONS" "$SEED" --dump "$DIR"
else
	odin run scripts/fuzz.odin -file -- "$ITERATIONS" --dump "$DIR"
fi

scripts/difftest.py "$DIR" --quiet
