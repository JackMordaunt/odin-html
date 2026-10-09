package main

/*
	decode — decode stdin from a named encoding to UTF-8 on stdout.

	The differential test scripts/encoding_oracle.py drives this against an
	independent Python transcription of the Encoding Standard decoders over
	the full indexes and fuzzed byte streams.

	Usage:
		decode <label> < input > output.utf8
*/

import "../../parser"
import "core:fmt"
import "core:os"

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: decode <encoding-label> < input")
		os.exit(2)
	}
	enc, ok := parser.get_encoding(os.args[1])
	if !ok {
		fmt.eprintfln("decode: unknown encoding label %q", os.args[1])
		os.exit(2)
	}
	// Read stdin to EOF; a pipe delivers it in chunks.
	data: [dynamic]byte
	chunk: [65536]byte
	for {
		n, rerr := os.read(os.stdin, chunk[:])
		if n > 0 {
			append(&data, ..chunk[:n])
		}
		if rerr != nil || n == 0 {
			break
		}
	}
	out, _ := parser.decode(data[:], enc)
	// os.write may write less than asked on a pipe; loop until done.
	for len(out) > 0 {
		n, werr := os.write(os.stdout, out)
		if werr != nil {
			fmt.eprintfln("decode: write failed: %v", werr)
			os.exit(1)
		}
		out = out[n:]
	}
}
