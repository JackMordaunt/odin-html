#!/usr/bin/env python3
"""conformance_check.py — compare a conformance report against expectations.

This is the gate. The Odin harnesses only measure; this decides pass/fail.
It fails closed: a missing, empty, or malformed report is a failure, never a
skip.

Checks, in order:

  1. report exists, parses, and is non-empty
  2. case-set identity — every expected case id is present, and no unexpected
     ids appear. A deleted, edited, or reordered corpus case changes its
     content digest and therefore its id, so tampering surfaces here rather
     than as a quietly shifted pass count.
  3. no regressions — no case moves pass -> fail/skip
  4. overfit check — if the train pass rate jumps while the holdout rate
     stands still, the work special-cased test inputs instead of implementing
     the spec (see --overfit-* thresholds)

Improvements (fail -> pass) are reported and exit 0; run
scripts/bless_conformance.py to record them.

Usage:
  scripts/conformance_check.py --suite tree-construction --report build/tc.json
"""

import argparse
import json
import pathlib
import sys

EXPECTATIONS_DIR = pathlib.Path("tests/conformance/expectations")


def die(msg: str) -> None:
    print(f"conformance: FAIL — {msg}", file=sys.stderr)
    sys.exit(1)


def load_json(path: pathlib.Path, what: str) -> dict:
    if not path.exists():
        die(f"{what} not found: {path}")
    try:
        data = json.loads(path.read_text())
    except json.JSONDecodeError as exc:
        die(f"{what} is not valid JSON ({path}): {exc}")
    if not isinstance(data, dict) or not isinstance(data.get("cases"), dict):
        die(f"{what} has no 'cases' object ({path})")
    if not data["cases"]:
        die(f"{what} contains zero cases ({path})")
    return data


def rate(cases: dict, group: str | None = None) -> tuple[int, int]:
    """Return (passed, runnable) over cases, optionally restricted to a group."""
    passed = runnable = 0
    for case in cases.values():
        if group is not None and case.get("group") != group:
            continue
        status = case["status"]
        if status.startswith("skip:"):
            continue
        runnable += 1
        if status == "pass":
            passed += 1
    return passed, runnable


def pct(passed: int, total: int) -> float:
    return 100.0 * passed / total if total else 0.0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--suite", required=True, help="e.g. tree-construction, tokenizer")
    ap.add_argument("--report", required=True, type=pathlib.Path)
    ap.add_argument(
        "--overfit-train-delta",
        type=float,
        default=5.0,
        help="train-rate gain (points) above which the holdout must also move",
    )
    ap.add_argument(
        "--overfit-holdout-delta",
        type=float,
        default=1.0,
        help="minimum holdout-rate gain (points) required in that case",
    )
    args = ap.parse_args()

    expectations_path = EXPECTATIONS_DIR / f"{args.suite}.json"
    expected = load_json(expectations_path, "expectations")
    report = load_json(args.report, "report")

    if report.get("suite") != args.suite:
        die(f"report is for suite {report.get('suite')!r}, expected {args.suite!r}")

    exp_cases = expected["cases"]
    got_cases = report["cases"]

    # 2. case-set identity
    missing = sorted(set(exp_cases) - set(got_cases))
    unexpected = sorted(set(got_cases) - set(exp_cases))
    if missing or unexpected:
        print(f"conformance: FAIL — {args.suite} case set does not match expectations", file=sys.stderr)
        for case_id in missing[:10]:
            print(f"  missing:    {case_id} (corpus case deleted or edited)", file=sys.stderr)
        if len(missing) > 10:
            print(f"  ... and {len(missing) - 10} more missing", file=sys.stderr)
        for case_id in unexpected[:10]:
            print(f"  unexpected: {case_id} (corpus case added or edited)", file=sys.stderr)
        if len(unexpected) > 10:
            print(f"  ... and {len(unexpected) - 10} more unexpected", file=sys.stderr)
        print("", file=sys.stderr)
        print("Corpus files are upstream ground truth (tests/conformance/PROVENANCE.md).", file=sys.stderr)
        print("If you legitimately refreshed the corpus, re-run", file=sys.stderr)
        print("scripts/verify-corpus.sh --write and bless the new baseline.", file=sys.stderr)
        return 1

    # 3. regressions
    regressions = []
    improvements = []
    other_changes = []
    for case_id, exp in exp_cases.items():
        before, after = exp["status"], got_cases[case_id]["status"]
        if before == after:
            continue
        if before == "pass":
            regressions.append((case_id, before, after))
        elif after == "pass":
            improvements.append((case_id, before, after))
        else:
            other_changes.append((case_id, before, after))

    exp_pass, exp_total = rate(exp_cases)
    got_pass, got_total = rate(got_cases)
    print(
        f"conformance[{args.suite}]: {got_pass}/{got_total} = {pct(got_pass, got_total):.1f}% "
        f"(baseline {exp_pass}/{exp_total} = {pct(exp_pass, exp_total):.1f}%)"
    )
    for group in ("train", "holdout"):
        e_p, e_t = rate(exp_cases, group)
        g_p, g_t = rate(got_cases, group)
        print(
            f"  {group:<8} {g_p}/{g_t} = {pct(g_p, g_t):.1f}%  "
            f"(baseline {pct(e_p, e_t):.1f}%, delta {pct(g_p, g_t) - pct(e_p, e_t):+.1f})"
        )

    if regressions:
        print(f"conformance: FAIL — {len(regressions)} case(s) regressed from pass:", file=sys.stderr)
        for case_id, before, after in regressions[:20]:
            print(f"  {case_id}: {before} -> {after}", file=sys.stderr)
        if len(regressions) > 20:
            print(f"  ... and {len(regressions) - 20} more", file=sys.stderr)
        return 1

    # 4. overfit check
    e_train_p, e_train_t = rate(exp_cases, "train")
    g_train_p, g_train_t = rate(got_cases, "train")
    e_hold_p, e_hold_t = rate(exp_cases, "holdout")
    g_hold_p, g_hold_t = rate(got_cases, "holdout")
    train_delta = pct(g_train_p, g_train_t) - pct(e_train_p, e_train_t)
    holdout_delta = pct(g_hold_p, g_hold_t) - pct(e_hold_p, e_hold_t)
    if train_delta >= args.overfit_train_delta and holdout_delta < args.overfit_holdout_delta:
        print(
            f"conformance: FAIL — overfit suspected: train {train_delta:+.1f} points "
            f"but holdout {holdout_delta:+.1f} points.",
            file=sys.stderr,
        )
        print(
            "A spec rule generalizes to both halves of the corpus. A change that "
            "only moves the half you can see is special-casing test inputs.",
            file=sys.stderr,
        )
        return 1

    if other_changes:
        print(f"  {len(other_changes)} case(s) changed status without regressing (e.g. fail -> skip)")
        for case_id, before, after in other_changes[:10]:
            print(f"    {case_id}: {before} -> {after}")

    if improvements:
        print(f"  {len(improvements)} case(s) newly pass. Record them with:")
        print(f"    scripts/bless_conformance.py --suite {args.suite} --report {args.report} --reason '...'")

    print(f"conformance[{args.suite}]: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
