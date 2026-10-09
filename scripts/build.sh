#!/usr/bin/env bash
set -euo pipefail

TRACY_DYLIB="vendor/odin-tracy/tracy.dylib"
if [ ! -f "$TRACY_DYLIB" ]; then
	echo "Building tracy.dylib..."
	c++ -stdlib=libc++ -mmacosx-version-min=10.8 -std=c++11 \
		-DTRACY_ENABLE \
		-DTRACY_NO_EXIT \
		-DTRACY_CALLSTACK=16 \
		-O2 \
		-dynamiclib vendor/odin-tracy/tracy/public/TracyClient.cpp \
		-install_name @rpath/tracy.dylib \
		-o "$TRACY_DYLIB"
fi

RPATH="-rpath @executable_path/vendor/odin-tracy"

# Release binaries drop bounds checks: the tokenizer's per-byte state
# machine is the hot loop and the checks cost ~15% of tokenizer throughput.
# `odin test` (below) still runs with bounds checks enabled.
RELEASE_FLAGS=(-o:aggressive -no-bounds-check)

# Pre-release fuzzing: because RELEASE_FLAGS drops bounds checks, run the
# fuzzer beforehand (with the default bounds-checked build) to shake out
# panics, assertion failures, and out-of-bounds crashes. It is intentionally
# NOT part of run_tests_and_checks below — it is non-deterministic.
#   odin run scripts/fuzz.odin -file -- 200000     # crash-freedom, 4 modes
#   scripts/difffuzz.sh 2000                       # agreement with lexbor, Chrome-confirmed
build_release() {
	odin build ./cmd/htmlq "${RELEASE_FLAGS[@]}" -extra-linker-flags:"$RPATH"
	odin build ./bench "${RELEASE_FLAGS[@]}" -extra-linker-flags:"$RPATH" -out:bench-odin
}

build_tracy() {
	echo "Building with Tracy enabled..."
	TRACY_FLAGS=(-define:TRACY_ENABLE=true)
	odin build ./cmd/htmlq -o:speed -debug "${TRACY_FLAGS[@]}" -extra-linker-flags:"$RPATH"
	odin build ./bench -o:speed -debug "${TRACY_FLAGS[@]}" -extra-linker-flags:"$RPATH" -out:bench-odin
}

run_tests_and_checks() {
	# Corpus integrity first: a measurement against tampered ground truth is
	# worth nothing, so this runs before anything is compiled.
	scripts/verify-corpus.sh

	odin test ./tokenizer
	odin test ./parser
	odin test ./html

	# Conformance gate. Fails on any pass -> fail regression, on any corpus
	# case that appeared or disappeared, and on train/holdout divergence
	# (overfitting). Baselines move only via scripts/bless_conformance.py.
	scripts/conformance.sh

	odin check ./tokenizer -vet -strict-style -no-entry-point
	odin check ./tracer -vet -strict-style -no-entry-point

	# parser and html import ../tracer (not vendor/odin-tracy directly),
	# so -strict-style is now safe on them too. example transitively imports
	# html, cmd/htmlq and bench import html + vendor/odin-tracy
	# (for the profiled allocator), so those keep vet scoped to main.
	for pkg in parser html conformance; do
		odin check "./$pkg" -vet -strict-style -no-entry-point
	done
	odin check ./example -vet -vet-packages:main
	odin check ./cmd/htmlq -vet -vet-packages:main
	odin check ./cmd/treedump -vet -vet-packages:main
	odin check ./cmd/decode -vet -vet-packages:main
	odin check ./cmd/tokdump -vet -vet-packages:main
	odin check ./bench -vet -vet-packages:main
}

MODE="${1:-release}"
case "$MODE" in
release)
	run_tests_and_checks
	build_release
	;;

tracy)
	build_tracy
	;;

-trace | trace)
	# Build with Tracy, run the target, and attach the profiler UI.
	# Usage: build.sh -trace [bench|htmlq] [target args...]
	shift
	TARGET="${1:-bench}"
	if [ $# -gt 0 ]; then shift; fi

	case "$TARGET" in
	bench) BIN=./bench-odin ;;
	htmlq) BIN=./htmlq ;;
	*)
		echo "usage: build.sh -trace [bench|htmlq] [target args...]" >&2
		exit 2
		;;
	esac

	command -v tracy-profiler > /dev/null || {
		echo "tracy-profiler not found — install with: brew install tracy" >&2
		exit 1
	}

	build_tracy

	echo "Running $BIN $* — TRACY_NO_EXIT keeps it alive until the capture completes."
	"$BIN" "$@" &
	APP_PID=$!

	# Attach the viewer to the running client on localhost.
	tracy-profiler -a 127.0.0.1

	wait "$APP_PID" || true
	;;

*)
	echo "usage: build.sh [release|tracy|-trace [bench|htmlq] [args...]]" >&2
	exit 2
	;;
esac
