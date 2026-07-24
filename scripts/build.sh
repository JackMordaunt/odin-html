#!/usr/bin/env bash
set -euo pipefail

odin test ./lexer
odin test ./parser
odin test ./html

for pkg in lexer parser html; do
	odin check "./$pkg" -vet -strict-style -no-entry-point
done

for pkg in cmd/htmlq example bench; do
	odin check "./$pkg" -vet -strict-style
done

odin build ./cmd/htmlq -o:speed
