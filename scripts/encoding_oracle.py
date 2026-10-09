#!/usr/bin/env python3
"""encoding_oracle.py — differential test of the Odin decoders.

An independent Python transcription of the Encoding Standard's decoder
algorithms, driven by the same vendored indexes.json, is compared byte for
byte with `build/decode <label>` over:

  * every pointer of every index (the full table), and
  * `--fuzz N` random byte streams per encoding, seeded, biased towards the
    lead/trail byte ranges so the error paths are exercised.

Two transcriptions of one spec in two languages disagreeing is a bug in one
of them; agreeing on random input over the whole index space is the evidence
that the tables and state machines match.

Usage:
  odin build ./cmd/decode -out:build/decode
  scripts/encoding_oracle.py            # full indexes + 200 fuzz cases each
  scripts/encoding_oracle.py --fuzz 2000 --seed 7
"""

import argparse
import json
import pathlib
import random
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
INDEXES = json.loads((ROOT / "parser" / "encoding-standard" / "indexes.json").read_text())
ENCODINGS = json.loads((ROOT / "parser" / "encoding-standard" / "encodings.json").read_text())
DECODE = ROOT / "build" / "decode"

R = "�"


def idx(name, pointer):
    arr = INDEXES[name]
    if pointer is None or pointer < 0 or pointer >= len(arr):
        return None
    return arr[pointer]


# --- decoders (Encoding Standard) -------------------------------------------

def dec_single(data, name):
    table = INDEXES[name]
    out = []
    for b in data:
        if b < 0x80:
            out.append(chr(b))
        else:
            cp = table[b - 0x80]
            out.append(R if cp is None else chr(cp))
    return "".join(out)


def dec_utf8(data):
    out = []
    cp = needed = seen = 0
    lower, upper = 0x80, 0xBF
    i = 0
    n = len(data)
    while i <= n:
        if i == n:
            if needed:
                out.append(R)
            break
        b = data[i]
        if needed == 0:
            if b <= 0x7F:
                out.append(chr(b))
            elif 0xC2 <= b <= 0xDF:
                needed, cp = 1, b & 0x1F
            elif 0xE0 <= b <= 0xEF:
                if b == 0xE0:
                    lower = 0xA0
                if b == 0xED:
                    upper = 0x9F
                needed, cp = 2, b & 0xF
            elif 0xF0 <= b <= 0xF4:
                if b == 0xF0:
                    lower = 0x90
                if b == 0xF4:
                    upper = 0x8F
                needed, cp = 3, b & 0x7
            else:
                out.append(R)
            i += 1
            continue
        if not (lower <= b <= upper):
            cp = needed = seen = 0
            lower, upper = 0x80, 0xBF
            out.append(R)
            continue
        lower, upper = 0x80, 0xBF
        cp = (cp << 6) | (b & 0x3F)
        seen += 1
        i += 1
        if seen == needed:
            out.append(chr(cp))
            cp = needed = seen = 0
    return "".join(out)


def dec_utf16(data, be):
    out = []
    lead = None
    i = 0
    while i + 1 < len(data):
        unit = (data[i] << 8 | data[i + 1]) if be else (data[i + 1] << 8 | data[i])
        i += 2
        if lead is not None:
            l, lead = lead, None
            if 0xDC00 <= unit <= 0xDFFF:
                out.append(chr(0x10000 + ((l - 0xD800) << 10) + (unit - 0xDC00)))
                continue
            out.append(R)
            i -= 2
            continue
        if 0xD800 <= unit <= 0xDBFF:
            lead = unit
        elif 0xDC00 <= unit <= 0xDFFF:
            out.append(R)
        else:
            out.append(chr(unit))
    if lead is not None or i < len(data):
        out.append(R)
    return "".join(out)


def gb18030_ranges_cp(pointer):
    if (39419 < pointer < 189000) or pointer > 1237575:
        return None
    if pointer == 7457:
        return 0xE7C7
    off = cp = None
    for p, c in INDEXES["gb18030-ranges"]:
        if p > pointer:
            break
        off, cp = p, c
    if off is None:
        return None
    return cp + pointer - off


def dec_gb18030(data):
    out = []
    first = second = third = 0
    i = 0
    n = len(data)
    while i <= n:
        if i == n:
            if first or second or third:
                out.append(R)
            break
        b = data[i]
        if third:
            if not (0x30 <= b <= 0x39):
                first = second = third = 0
                out.append(R)
                i -= 2
                continue
            pointer = (first - 0x81) * 12600 + (second - 0x30) * 1260 + (third - 0x81) * 10 + b - 0x30
            first = second = third = 0
            cp = gb18030_ranges_cp(pointer)
            out.append(R if cp is None else chr(cp))
            i += 1
            continue
        if second:
            if 0x81 <= b <= 0xFE:
                third = b
                i += 1
                continue
            first = second = 0
            out.append(R)
            i -= 1
            continue
        if first:
            if 0x30 <= b <= 0x39:
                second = b
                i += 1
                continue
            lead, first = first, 0
            offset = 0x40 if b < 0x7F else 0x41
            cp = None
            if 0x40 <= b <= 0x7E or 0x80 <= b <= 0xFE:
                cp = idx("gb18030", (lead - 0x81) * 190 + b - offset)
            if cp is not None:
                out.append(chr(cp))
                i += 1
                continue
            out.append(R)
            if b > 0x7F:
                i += 1
            continue
        if b <= 0x7F:
            out.append(chr(b))
        elif b == 0x80:
            out.append("€")
        elif 0x81 <= b <= 0xFE:
            first = b
        else:
            out.append(R)
        i += 1
    return "".join(out)


def dec_big5(data):
    out = []
    lead = 0
    i = 0
    n = len(data)
    while i <= n:
        if i == n:
            if lead:
                out.append(R)
            break
        b = data[i]
        if lead:
            l, lead = lead, 0
            offset = 0x40 if b < 0x7F else 0x62
            if 0x40 <= b <= 0x7E or 0xA1 <= b <= 0xFE:
                pointer = (l - 0x81) * 157 + b - offset
                special = {1133: "Ê̄", 1135: "Ê̌", 1164: "ê̄", 1166: "ê̌"}
                if pointer in special:
                    out.append(special[pointer])
                    i += 1
                    continue
                cp = idx("big5", pointer)
                if cp is not None:
                    out.append(chr(cp))
                    i += 1
                    continue
            out.append(R)
            if b > 0x7F:
                i += 1
            continue
        if b <= 0x7F:
            out.append(chr(b))
        elif 0x81 <= b <= 0xFE:
            lead = b
        else:
            out.append(R)
        i += 1
    return "".join(out)


def dec_euc_kr(data):
    out = []
    lead = 0
    i = 0
    n = len(data)
    while i <= n:
        if i == n:
            if lead:
                out.append(R)
            break
        b = data[i]
        if lead:
            l, lead = lead, 0
            cp = idx("euc-kr", (l - 0x81) * 190 + b - 0x41) if 0x41 <= b <= 0xFE else None
            if cp is not None:
                out.append(chr(cp))
                i += 1
                continue
            out.append(R)
            if b > 0x7F:
                i += 1
            continue
        if b <= 0x7F:
            out.append(chr(b))
        elif 0x81 <= b <= 0xFE:
            lead = b
        else:
            out.append(R)
        i += 1
    return "".join(out)


def dec_euc_jp(data):
    out = []
    jis0212 = False
    lead = 0
    i = 0
    n = len(data)
    while i <= n:
        if i == n:
            if lead:
                out.append(R)
            break
        b = data[i]
        if lead == 0x8E and 0xA1 <= b <= 0xDF:
            lead = 0
            out.append(chr(0xFF61 - 0xA1 + b))
            i += 1
            continue
        if lead == 0x8F and 0xA1 <= b <= 0xFE:
            jis0212 = True
            lead = b
            i += 1
            continue
        if lead:
            l, lead = lead, 0
            cp = None
            if 0xA1 <= l <= 0xFE and 0xA1 <= b <= 0xFE:
                cp = idx("jis0212" if jis0212 else "jis0208", (l - 0xA1) * 94 + b - 0xA1)
            jis0212 = False
            if cp is not None:
                out.append(chr(cp))
                i += 1
                continue
            out.append(R)
            if b > 0x7F:
                i += 1
            continue
        if b <= 0x7F:
            out.append(chr(b))
        elif b in (0x8E, 0x8F) or 0xA1 <= b <= 0xFE:
            lead = b
        else:
            out.append(R)
        i += 1
    return "".join(out)


def dec_shift_jis(data):
    out = []
    lead = 0
    i = 0
    n = len(data)
    while i <= n:
        if i == n:
            if lead:
                out.append(R)
            break
        b = data[i]
        if lead:
            l, lead = lead, 0
            offset = 0x40 if b < 0x7F else 0x41
            lead_offset = 0x81 if l < 0xA0 else 0xC1
            if 0x40 <= b <= 0x7E or 0x80 <= b <= 0xFC:
                pointer = (l - lead_offset) * 188 + b - offset
                if 8836 <= pointer <= 10715:
                    out.append(chr(0xE000 - 8836 + pointer))
                    i += 1
                    continue
                cp = idx("jis0208", pointer)
                if cp is not None:
                    out.append(chr(cp))
                    i += 1
                    continue
            out.append(R)
            if b > 0x7F:
                i += 1
            continue
        if b <= 0x80:
            out.append(chr(b))
        elif 0xA1 <= b <= 0xDF:
            out.append(chr(0xFF61 - 0xA1 + b))
        elif 0x81 <= b <= 0x9F or 0xE0 <= b <= 0xFC:
            lead = b
        else:
            out.append(R)
        i += 1
    return "".join(out)


def dec_iso_2022_jp(data):
    ASCII, ROMAN, KATAKANA, LEAD, TRAIL, ESC_START, ESC = range(7)
    state = output_state = ASCII
    lead = 0
    output_flag = False
    out = []
    i = 0
    n = len(data)
    while i <= n:
        eof = i == n
        b = data[i] if not eof else None
        if state in (ASCII, ROMAN, KATAKANA, LEAD):
            if eof:
                break
            if b == 0x1B:
                state = ESC_START
            elif state == ASCII:
                output_flag = False
                out.append(chr(b) if b <= 0x7F and b not in (0x0E, 0x0F) else R)
            elif state == ROMAN:
                output_flag = False
                if b == 0x5C:
                    out.append("¥")
                elif b == 0x7E:
                    out.append("‾")
                elif b <= 0x7F and b not in (0x0E, 0x0F):
                    out.append(chr(b))
                else:
                    out.append(R)
            elif state == KATAKANA:
                output_flag = False
                out.append(chr(0xFF61 - 0x21 + b) if 0x21 <= b <= 0x5F else R)
            else:  # LEAD
                output_flag = False
                if 0x21 <= b <= 0x7E:
                    lead = b
                    state = TRAIL
                else:
                    out.append(R)
            i += 1
        elif state == TRAIL:
            if eof:
                state = LEAD
                out.append(R)
                break
            if b == 0x1B:
                state = ESC_START
                out.append(R)
            elif 0x21 <= b <= 0x7E:
                state = LEAD
                cp = idx("jis0208", (lead - 0x21) * 94 + b - 0x21)
                out.append(R if cp is None else chr(cp))
            else:
                state = LEAD
                out.append(R)
            i += 1
        elif state == ESC_START:
            if not eof and b in (0x24, 0x28):
                lead = b
                state = ESC
                i += 1
                continue
            output_flag = False
            state = output_state
            out.append(R)
        else:  # ESC
            l, lead = lead, 0
            new = None
            if not eof:
                if l == 0x28:
                    new = {0x42: ASCII, 0x4A: ROMAN, 0x49: KATAKANA}.get(b)
                elif l == 0x24 and b in (0x40, 0x42):
                    new = LEAD
            if new is not None:
                state = output_state = new
                if output_flag:
                    out.append(R)
                output_flag = True
                i += 1
                continue
            output_flag = False
            state = output_state
            out.append(R)
            i -= 1
    return "".join(out)


SINGLE = {
    "IBM866": "ibm866", "ISO-8859-2": "iso-8859-2", "ISO-8859-3": "iso-8859-3", "ISO-8859-4": "iso-8859-4",
    "ISO-8859-5": "iso-8859-5", "ISO-8859-6": "iso-8859-6", "ISO-8859-7": "iso-8859-7", "ISO-8859-8": "iso-8859-8",
    "ISO-8859-8-I": "iso-8859-8", "ISO-8859-10": "iso-8859-10", "ISO-8859-13": "iso-8859-13",
    "ISO-8859-14": "iso-8859-14", "ISO-8859-15": "iso-8859-15", "ISO-8859-16": "iso-8859-16", "KOI8-R": "koi8-r",
    "KOI8-U": "koi8-u", "macintosh": "macintosh", "windows-874": "windows-874", "windows-1250": "windows-1250",
    "windows-1251": "windows-1251", "windows-1252": "windows-1252", "windows-1253": "windows-1253",
    "windows-1254": "windows-1254", "windows-1255": "windows-1255", "windows-1256": "windows-1256",
    "windows-1257": "windows-1257", "windows-1258": "windows-1258", "x-mac-cyrillic": "x-mac-cyrillic",
}


def reference(name, data):
    """Encoding Standard `decode`: BOM sniff, then the named decoder."""
    if data[:3] == b"\xef\xbb\xbf":
        return dec_utf8(data[3:])
    if data[:2] == b"\xfe\xff":
        return dec_utf16(data[2:], True)
    if data[:2] == b"\xff\xfe":
        return dec_utf16(data[2:], False)
    if name in SINGLE:
        return dec_single(data, SINGLE[name])
    return {
        "UTF-8": dec_utf8,
        "UTF-16BE": lambda d: dec_utf16(d, True),
        "UTF-16LE": lambda d: dec_utf16(d, False),
        "GBK": dec_gb18030,
        "gb18030": dec_gb18030,
        "Big5": dec_big5,
        "EUC-JP": dec_euc_jp,
        "ISO-2022-JP": dec_iso_2022_jp,
        "Shift_JIS": dec_shift_jis,
        "EUC-KR": dec_euc_kr,
        "replacement": lambda d: R if d else "",
        "x-user-defined": lambda d: "".join(chr(b) if b < 0x80 else chr(0xF780 + b - 0x80) for b in d),
    }[name](data)


def odin_decode(name, data):
    return subprocess.run([str(DECODE), name], input=data, capture_output=True, check=True).stdout


# --- inputs -----------------------------------------------------------------

def full_index_inputs(name):
    """One byte stream per encoding that walks every pointer of its index."""
    out = bytearray()
    if name in SINGLE:
        out += bytes(range(256))
    elif name in ("GBK", "gb18030"):
        for lead in range(0x81, 0xFF):
            for trail in list(range(0x40, 0x7F)) + list(range(0x80, 0xFF)):
                out += bytes((lead, trail))
        for lead in range(0x81, 0x85):
            for third in range(0x81, 0xFF):
                for second in range(0x30, 0x3A):
                    for fourth in range(0x30, 0x3A):
                        out += bytes((lead, second, third, fourth))
        out += b"\x80"
    elif name == "Big5":
        for lead in range(0x81, 0xFF):
            for trail in list(range(0x40, 0x7F)) + list(range(0xA1, 0xFF)):
                out += bytes((lead, trail))
    elif name == "EUC-KR":
        for lead in range(0x81, 0xFF):
            for trail in range(0x41, 0xFF):
                out += bytes((lead, trail))
    elif name == "EUC-JP":
        for lead in range(0xA1, 0xFF):
            for trail in range(0xA1, 0xFF):
                out += bytes((lead, trail))
                out += bytes((0x8F, lead, trail))
        for k in range(0xA1, 0xE0):
            out += bytes((0x8E, k))
    elif name == "Shift_JIS":
        for lead in list(range(0x81, 0xA0)) + list(range(0xE0, 0xFD)):
            for trail in list(range(0x40, 0x7F)) + list(range(0x80, 0xFD)):
                out += bytes((lead, trail))
        out += bytes(range(0xA1, 0xE0)) + b"\x80"
    elif name == "ISO-2022-JP":
        out += b"\x1b$B"
        for lead in range(0x21, 0x7F):
            for trail in range(0x21, 0x7F):
                out += bytes((lead, trail))
        out += b"\x1b(I" + bytes(range(0x21, 0x60)) + b"\x1b(J\x5c\x7e" + b"\x1b(B"
    return bytes(out)


def fuzz_input(rng, name):
    n = rng.randint(0, 64)
    pools = [range(0, 128), range(0x80, 0x100), (0x1B, 0x24, 0x28, 0x42, 0x49, 0x4A, 0x40, 0x30, 0x39, 0x8E, 0x8F, 0x80, 0xFF, 0x00)]
    return bytes(rng.choice(rng.choice(pools)) for _ in range(n))


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--fuzz", type=int, default=200)
    ap.add_argument("--seed", type=int, default=1)
    args = ap.parse_args()
    if not DECODE.exists():
        print(f"{DECODE} not found — build it: odin build ./cmd/decode -out:build/decode", file=sys.stderr)
        return 2
    names = [enc["name"] for group in ENCODINGS for enc in group["encodings"]]
    rng = random.Random(args.seed)
    failures = 0
    for name in names:
        inputs = [full_index_inputs(name)] + [fuzz_input(rng, name) for _ in range(args.fuzz)]
        for data in inputs:
            want = reference(name, data).encode("utf-8", "surrogatepass")
            got = odin_decode(name, data)
            if want != got:
                failures += 1
                if failures <= 10:
                    print(f"MISMATCH {name}: input={data[:40]!r}...")
                    print(f"  want {want[:80]!r}\n  got  {got[:80]!r}")
        print(f"{name:16s} ok ({len(inputs)} inputs)" if failures == 0 else f"{name:16s} (failures so far: {failures})")
    print("PASS" if failures == 0 else f"FAIL: {failures} mismatching inputs")
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
