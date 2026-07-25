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

build_release() {
	odin build ./cmd/htmlq -o:speed -extra-linker-flags:"$RPATH"
	odin build ./bench -o:speed -extra-linker-flags:"$RPATH" -out:bench-odin
}

build_tracy() {
	echo "Building with Tracy enabled..."
	TRACY_FLAGS=(-define:TRACY_ENABLE=true -define:TRACY_HAS_CALLSTACK=false)
	odin build ./cmd/htmlq -o:speed -debug "${TRACY_FLAGS[@]}" -extra-linker-flags:"$RPATH"
	odin build ./bench -o:speed -debug "${TRACY_FLAGS[@]}" -extra-linker-flags:"$RPATH" -out:bench-odin
}

run_tests_and_checks() {
	odin test ./lexer
	odin test ./parser
	odin test ./html

	# lexer and tracer have no vendor dependencies and stay fully strict.
	odin check ./lexer -vet -strict-style -no-entry-point
	odin check ./tracer -vet -strict-style -no-entry-point

	# parser and html import ../tracer (not vendor/odin-tracy directly),
	# so -strict-style is now safe on them too. example transitively imports
	# html, cmd/htmlq and bench import html + vendor/back + vendor/odin-tracy
	# (for the profiled allocator), so those keep vet scoped to main.
	for pkg in parser html; do
		odin check "./$pkg" -vet -strict-style -no-entry-point
	done
	odin check ./example -vet -vet-packages:main
	odin check ./cmd/htmlq -vet -vet-packages:main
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
