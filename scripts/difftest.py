#!/usr/bin/env python3
"""difftest.py — differential tester against conformant oracles.

A fixed corpus is finite and therefore memorizable: an implementation can be
tuned until those 1934 cases pass without generalizing. This tester produces
*fresh* signal instead. It parses pages with both this parser (cmd/treedump)
and lexbor (scripts/oracle/lexbor_dump.c), diffs the two html5lib-format
trees, and delta-minimizes every divergence to the smallest input that still
diverges.

lexbor is fast but not infallible, and neither is any single parser, so a
divergence is only queued when two of three independent oracles — lexbor,
Chrome (scripts/oracle/blink_dump.py: headless Chrome + DOMParser) and
golang.org/x/net/html (scripts/oracle/go_dump/) — disagree with odin-html on
the minimized repro. A lone dissenter is that oracle's bug (each has known
ones, listed in tests/divergences/README.md) and is only counted. Confirmed
repros land in tests/divergences/<sha1>.html with the diff alongside: a bug
report with a repro that no amount of corpus-tailoring can fake, because the
input did not exist when the code was written.

Usage:
  scripts/difftest.py corpus/real/                 # whole directory
  scripts/difftest.py corpus/real/ --limit 200     # first 200 pages
  scripts/difftest.py page.html --no-minimize
  scripts/difftest.py corpus/real/ --quiet         # summary only, for CI
  scripts/difftest.py page.html --oracle blink     # diff against Chrome directly
  scripts/difftest.py page.html --no-confirm       # lexbor alone, no vote

Exit status is 1 if any confirmed divergence was found, so this can gate a
build once the divergence set is empty.
"""

import argparse
import difflib
import hashlib
import pathlib
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
TREEDUMP = ROOT / "build" / "treedump"
LEXBOR = ROOT / "build" / "lexbor_dump"
LEXBOR_SRC = ROOT / "scripts" / "oracle" / "lexbor_dump.c"
GO_DUMP = ROOT / "build" / "go_dump"
GO_SRC = ROOT / "scripts" / "oracle" / "go_dump"
BLINK_DUMP = ROOT / "scripts" / "oracle" / "blink_dump.py"
CHROME = pathlib.Path("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
OUT_DIR = ROOT / "tests" / "divergences"

ORACLES: dict[str, list[str]] = {
    "lexbor": [str(LEXBOR)],
    "go": [str(GO_DUMP)],
    "blink": [sys.executable, str(BLINK_DUMP)],
}


def build_tools(oracles: set[str]) -> None:
    """Build treedump and the named oracles from their sources."""
    subprocess.run(
        ["odin", "build", "./cmd/treedump", "-o:speed", f"-out:{TREEDUMP}"],
        cwd=ROOT,
        check=True,
    )
    if "lexbor" in oracles:
        subprocess.run(
            [
                "cc", "-O2", "-o", str(LEXBOR), str(LEXBOR_SRC),
                "-I/opt/homebrew/include", "-L/opt/homebrew/lib", "-llexbor",
            ],
            cwd=ROOT,
            check=True,
        )
    if "go" in oracles:
        subprocess.run(
            ["go", "build", "-o", str(GO_DUMP), "."],
            cwd=GO_SRC,
            check=True,
            env={"GOFLAGS": "-mod=mod", "PATH": "/usr/local/go/bin:/usr/bin:/bin",
                 "HOME": str(pathlib.Path.home())},
        )


def dump(cmd: list[str], path: pathlib.Path) -> str | None:
    """Return a tool's tree serialization, or None if it failed to produce one."""
    try:
        out = subprocess.run(
            [*cmd, str(path)], capture_output=True, timeout=60, check=False
        )
    except subprocess.TimeoutExpired:
        return None
    if out.returncode != 0:
        return None
    return out.stdout.decode("utf-8", "replace")


def with_tempfile(data: bytes, fn):
    with tempfile.NamedTemporaryFile(suffix=".html", delete=False) as tmp:
        tmp.write(data)
        tmp_path = pathlib.Path(tmp.name)
    try:
        return fn(tmp_path)
    finally:
        tmp_path.unlink(missing_ok=True)


def both(data: bytes, oracle: str) -> tuple[str | None, str | None]:
    return with_tempfile(
        data, lambda p: (dump([str(TREEDUMP)], p), dump(ORACLES[oracle], p))
    )


def diverges(data: bytes, oracle: str) -> bool:
    """True when odin-html and the oracle disagree on this exact input.

    A crash or timeout on one side is itself a divergence worth keeping, and
    it must not be minimized away into a false negative.
    """
    ours, theirs = both(data, oracle)
    return ours != theirs


def verdict(data: bytes, oracle: str) -> bool | None:
    """Like diverges(), but None when the oracle itself failed to answer.

    Chrome launches can time out under load; an unanswered vote must not be
    read as a divergence.
    """
    ours, theirs = both(data, oracle)
    if theirs is None:
        return None
    return ours != theirs


def confirmed(data: bytes) -> bool:
    """Two of the three oracles disagree with odin-html on this input."""
    votes = [verdict(data, o) for o in ORACLES]
    return sum(1 for v in votes if v) >= 2


def ddmin(units: list[bytes], joiner: bytes, target: int, oracle: str) -> list[bytes]:
    """Drop units while the divergence survives, halving the block size."""
    block = max(len(units) // 2, 1)
    while block >= 1:
        i = 0
        while i < len(units):
            candidate = units[:i] + units[i + block :]
            if candidate and diverges(joiner.join(candidate), oracle):
                units = candidate
                if len(joiner.join(units)) <= target:
                    return units
            else:
                i += block
        if block == 1:
            break
        block = max(block // 2, 1)
    return units


def minimize(data: bytes, oracle: str, target: int = 160) -> bytes:
    """Delta-debug `data` to a small input that still diverges.

    Two granularities, coarse first: lines, then bytes. Byte-level ddmin on a
    megabyte page would cost tens of thousands of subprocess pairs, so the line
    pass does the bulk of the shrinking and the byte pass only polishes what
    survives. Stops early once the repro is under `target` bytes — the goal is
    something a human can read in one line, not a provably minimal input.
    The byte pass is skipped for the Chrome oracle: each probe there costs a
    browser launch (~2 s), and the tag pass already gets under a few hundred
    bytes.
    """
    if not diverges(data, oracle):
        return data

    data = b"\n".join(ddmin(data.split(b"\n"), b"\n", target, oracle))
    if len(data) > target:
        # Tag-ish boundaries: cheaper than bytes, finer than lines.
        chunks = [c + b">" for c in data.split(b">")]
        joined = b"".join(ddmin(chunks, b"", target, oracle))
        if diverges(joined, oracle):
            data = joined
    if len(data) > target and oracle != "blink":
        units = [data[i : i + 1] for i in range(len(data))]
        data = b"".join(ddmin(units, b"", target, oracle))
    return data


def report(path: pathlib.Path, data: bytes, oracle: str, quiet: bool) -> None:
    digest = hashlib.sha1(data).hexdigest()[:12]
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    case_path = OUT_DIR / f"{digest}.html"
    case_path.write_bytes(data)

    ours, theirs = both(data, oracle)
    ours = ours or "<crash or timeout>\n"
    theirs = theirs or "<crash or timeout>\n"
    diff = "".join(
        difflib.unified_diff(
            theirs.splitlines(keepends=True),
            ours.splitlines(keepends=True),
            fromfile=f"{oracle} (oracle)",
            tofile="odin-html",
        )
    )
    (OUT_DIR / f"{digest}.diff").write_text(
        f"# minimized from {path}\n# input: {data!r}\n\n{diff}"
    )
    if quiet:
        print(f"divergence {digest} ({len(data)} bytes) from {path}")
    else:
        print(f"=== divergence {digest} ({len(data)} bytes) from {path}")
        print(f"input: {data!r}")
        print(diff)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("target", type=pathlib.Path, help="page or directory of pages")
    ap.add_argument("--limit", type=int, default=0, help="stop after N pages")
    ap.add_argument("--no-minimize", action="store_true")
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--no-build", action="store_true")
    ap.add_argument(
        "--oracle", choices=sorted(ORACLES), default="lexbor",
        help="implementation to diff against (default: lexbor)",
    )
    ap.add_argument(
        "--no-confirm", action="store_true",
        help="queue every divergence from the primary oracle without a vote",
    )
    args = ap.parse_args()

    confirm = not args.no_confirm
    if confirm and not CHROME.exists():
        print(
            f"difftest: {CHROME} not found; divergences are unconfirmed",
            file=sys.stderr,
        )
        confirm = False

    if not args.no_build:
        build_tools(set(ORACLES) - {"blink"} if confirm else {args.oracle})

    if args.target.is_dir():
        pages = sorted(p for p in args.target.rglob("*.html") if p.is_file())
    else:
        pages = [args.target]
    if args.limit:
        pages = pages[: args.limit]
    if not pages:
        print(f"difftest: no pages found under {args.target}", file=sys.stderr)
        return 2

    found = 0
    oracle_side = 0
    for page in pages:
        data = page.read_bytes()
        if not diverges(data, args.oracle):
            continue
        if confirm and verdict(data, "blink") is False:
            # Chrome builds our tree on the whole page: the primary oracle is
            # alone, and shrinking would only isolate its bug.
            oracle_side += 1
            if not args.quiet:
                print(f"{args.oracle}-side divergence (Chrome agrees with odin-html): {page}")
            continue
        oracle = args.oracle
        minimized = data
        if not args.no_minimize:
            minimized = minimize(data, oracle)
            if confirm and not confirmed(minimized):
                # Shrinking drifted onto one of the primary oracle's own bugs;
                # shrink against another dissenting oracle and vote again. Go
                # answers in milliseconds, Chrome in seconds, so Go goes first.
                oracle = "go" if verdict(data, "go") else "blink"
                minimized = minimize(data, oracle)
        if confirm and not confirmed(minimized):
            oracle_side += 1
            if not args.quiet:
                print(f"unconfirmed divergence (only one oracle dissents): {page}")
            continue
        found += 1
        report(page, minimized, oracle, args.quiet)

    print(
        f"difftest: {len(pages)} page(s), {found} divergence(s)"
        + (f", {oracle_side} oracle-side (no two oracles agree against odin-html)" if confirm else "")
    )
    if found:
        print(f"minimized repros in {OUT_DIR.relative_to(ROOT)}/")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
