#!/usr/bin/env bash
# verify-corpus.sh — prove the conformance corpora are unmodified upstream bytes.
#
# Three independent checks:
#   1. every file listed in MANIFEST.sha256 hashes to the recorded digest
#   2. the corpus directories contain no files the manifest does not list
#      (a case cannot be smuggled in, and a whole file cannot be deleted)
#   3. the generated tokenizer .test files reproduce byte-for-byte from the
#      vendored upstream JSON via scripts/convert_tok_tests.py
#   4. the generated encoding tables reproduce from the vendored Encoding
#      Standard data via scripts/gen_encoding_tables.py
#
# Any failure exits non-zero. This runs before anything is compiled: if the
# ground truth is not trustworthy, no measurement taken against it is either.
#
# Usage:
#   scripts/verify-corpus.sh            # verify
#   scripts/verify-corpus.sh --write    # regenerate MANIFEST.sha256 (human only)
set -euo pipefail

cd "$(dirname "$0")/.."

MANIFEST="tests/conformance/MANIFEST.sha256"
TREE_DIR="parser/html5lib-tests/tree-construction"
TOK_JSON_DIR="tokenizer/html5lib-tests/json"
TOK_TEST_DIR="tokenizer/html5lib-tests/tokenizer"
ENC_DIR="parser/html5lib-tests/encoding"
ENC_STD_DIR="parser/encoding-standard"

corpus_files() {
	{
		find "$TREE_DIR" -type f -name '*.dat'
		find "$TOK_JSON_DIR" -type f -name '*.test'
		find "$TOK_TEST_DIR" -type f -name '*.test'
		find "$ENC_DIR" -type f -name '*.dat'
		find "$ENC_STD_DIR" -type f -name '*.json'
	} | LC_ALL=C sort
}

if [ "${1:-}" = "--write" ]; then
	mkdir -p tests/conformance
	corpus_files | xargs shasum -a 256 > "$MANIFEST"
	echo "wrote $MANIFEST ($(wc -l < "$MANIFEST" | tr -d ' ') files)"
	exit 0
fi

if [ ! -f "$MANIFEST" ]; then
	echo "corpus: FAIL — $MANIFEST missing (run scripts/verify-corpus.sh --write)" >&2
	exit 1
fi

# 1. digests
if ! shasum -a 256 -c "$MANIFEST" --status; then
	echo "corpus: FAIL — digest mismatch; a corpus file was modified:" >&2
	shasum -a 256 -c "$MANIFEST" 2>&1 | grep -v ': OK$' >&2 || true
	echo "" >&2
	echo "Conformance data is upstream ground truth and is never edited to" >&2
	echo "match this implementation. Restore it (git checkout) and record the" >&2
	echo "failing cases in tests/conformance/expectations/ instead." >&2
	exit 1
fi

# 2. no unlisted files
listed=$(mktemp)
actual=$(mktemp)
trap 'rm -f "$listed" "$actual"' EXIT
sed 's/^[0-9a-f]*  //' "$MANIFEST" | LC_ALL=C sort > "$listed"
corpus_files > "$actual"
if ! diff -q "$listed" "$actual" > /dev/null; then
	echo "corpus: FAIL — corpus file set does not match the manifest:" >&2
	diff "$listed" "$actual" >&2 || true
	exit 1
fi

# 3. generated tokenizer tests reproduce from upstream JSON
regen=$(mktemp -d)
regen_enc=$(mktemp -d)
trap 'rm -f "$listed" "$actual"; rm -rf "$regen" "$regen_enc"' EXIT
for json in "$TOK_JSON_DIR"/*.test; do
	base=$(basename "$json")
	python3 scripts/convert_tok_tests.py "$json" "$regen/$base"
	if ! diff -q "$regen/$base" "$TOK_TEST_DIR/$base" > /dev/null; then
		echo "corpus: FAIL — $TOK_TEST_DIR/$base does not reproduce from $json" >&2
		diff "$regen/$base" "$TOK_TEST_DIR/$base" | head -20 >&2 || true
		exit 1
	fi
done

# 4. generated encoding tables reproduce from the Encoding Standard data
python3 scripts/gen_encoding_tables.py --out-dir "$regen_enc" > /dev/null
for gen in encoding_tables.odin encoding_indexes.bin; do
	if ! cmp -s "parser/$gen" "$regen_enc/$gen"; then
		echo "corpus: FAIL — parser/$gen does not reproduce from $ENC_STD_DIR (run scripts/gen_encoding_tables.py)" >&2
		exit 1
	fi
done

count=$(wc -l < "$MANIFEST" | tr -d ' ')
echo "corpus: OK — $count files verified against $MANIFEST"
