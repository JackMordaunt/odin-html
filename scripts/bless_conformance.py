#!/usr/bin/env python3
"""bless_conformance.py — record a conformance report as the new baseline.

Blessing is a deliberate human act with a written reason, never a side effect
of a green build. It refuses to bless a report containing regressions, and it
appends a row to docs/conformance-log.md so the history of every baseline move
is reviewable in one file.

Usage:
  scripts/bless_conformance.py --suite tree-construction \\
      --report build/conformance/tree-construction.json \\
      --reason "implement in-table insertion mode (spec 13.2.6.4.9)"
"""

import argparse
import datetime
import json
import pathlib
import subprocess
import sys

EXPECTATIONS_DIR = pathlib.Path("tests/conformance/expectations")
LOG_PATH = pathlib.Path("docs/conformance-log.md")
MANIFEST = pathlib.Path("tests/conformance/MANIFEST.sha256")

LOG_HEADER = """# Conformance baseline log

Every row is a blessed baseline move. Written by scripts/bless_conformance.py;
do not edit by hand. A row whose pass count rises while `corpus sha` changes in
the same commit deserves scrutiny: the corpus should be stable across
implementation work.

| date | suite | pass/runnable | rate | train | holdout | corpus sha | reason |
|---|---|---|---|---|---|---|---|
"""


def rate(cases: dict, group: str | None = None) -> tuple[int, int]:
    passed = runnable = 0
    for case in cases.values():
        if group is not None and case.get("group") != group:
            continue
        if case["status"].startswith("skip:"):
            continue
        runnable += 1
        if case["status"] == "pass":
            passed += 1
    return passed, runnable


def pct(passed: int, total: int) -> float:
    return 100.0 * passed / total if total else 0.0


def corpus_sha() -> str:
    """Digest of the manifest itself: one value identifying the whole corpus."""
    if not MANIFEST.exists():
        return "unknown"
    out = subprocess.run(
        ["shasum", "-a", "256", str(MANIFEST)], capture_output=True, text=True, check=True
    )
    return out.stdout.split()[0][:12]


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", required=True)
    ap.add_argument("--report", required=True, type=pathlib.Path)
    ap.add_argument("--reason", required=True, help="why the baseline moved (spec section, bug)")
    ap.add_argument("--allow-regressions", action="store_true", help="record known-bad on purpose")
    args = ap.parse_args()

    report = json.loads(args.report.read_text())
    if report.get("suite") != args.suite:
        print(f"report is for suite {report.get('suite')!r}", file=sys.stderr)
        return 1
    cases = report["cases"]

    expectations_path = EXPECTATIONS_DIR / f"{args.suite}.json"
    if expectations_path.exists():
        old = json.loads(expectations_path.read_text())["cases"]
        regressions = [
            cid
            for cid, exp in old.items()
            if exp["status"] == "pass" and cases.get(cid, {}).get("status") != "pass"
        ]
        if regressions and not args.allow_regressions:
            print(f"refusing to bless: {len(regressions)} regression(s) from pass:", file=sys.stderr)
            for cid in regressions[:20]:
                print(f"  {cid}", file=sys.stderr)
            print("Fix them, or pass --allow-regressions with a reason.", file=sys.stderr)
            return 1

    passed, runnable = rate(cases)
    train_p, train_t = rate(cases, "train")
    hold_p, hold_t = rate(cases, "holdout")
    today = datetime.date.today().isoformat()
    sha = corpus_sha()

    EXPECTATIONS_DIR.mkdir(parents=True, exist_ok=True)
    expectations_path.write_text(
        json.dumps(
            {
                "suite": args.suite,
                "corpus_dir": report.get("corpus_dir", ""),
                "corpus_sha": sha,
                "blessed": today,
                "reason": args.reason,
                "total_cases": len(cases),
                "passed": passed,
                "runnable": runnable,
                "cases": dict(sorted(cases.items())),
            },
            indent=1,
            sort_keys=False,
        )
        + "\n"
    )

    LOG_PATH.parent.mkdir(parents=True, exist_ok=True)
    if not LOG_PATH.exists():
        LOG_PATH.write_text(LOG_HEADER)
    with LOG_PATH.open("a") as log:
        log.write(
            f"| {today} | {args.suite} | {passed}/{runnable} | {pct(passed, runnable):.1f}% | "
            f"{pct(train_p, train_t):.1f}% | {pct(hold_p, hold_t):.1f}% | {sha} | {args.reason} |\n"
        )

    print(f"blessed {args.suite}: {passed}/{runnable} = {pct(passed, runnable):.1f}% (corpus {sha})")
    print(f"  wrote {expectations_path}")
    print(f"  appended {LOG_PATH}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
