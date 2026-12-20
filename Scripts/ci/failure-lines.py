#!/usr/bin/env python3
"""Pull the lines that say *what* failed out of a check log.

check.sh prints these when a check fails, and stores them next to the log so
render-summary.py can show them in the GitHub job summary.

    failure-lines.py LOG [--root DIR] [--max N]     failure lines, most specific first
    failure-lines.py LOG [--root DIR] --detail      one short line for the summary table

Test failures (XCTest, xcresult, Swift Testing, reader-flow, perf regressions,
jest/node) come first. Generic "error"/"failed" lines come after, with compiler
warnings and macOS unified-log noise (timestamped WebContent/pboard/audiocomp
lines) dropped, because those used to fill every slot and hide the real failure.
"""

import argparse
import json
import pathlib
import re
import shutil
import subprocess
import sys

# Lines that name a specific failing test, flow, or measurement.
SPECIFIC = [
    re.compile(r": error: -\["),                                # XCTest assertion
    re.compile(r"Test Case '.*' failed"),                       # XCTest case
    re.compile(r"^\s*(✘|✗|✖|✕)\s"),                             # Swift Testing / reader-flow / node
    re.compile(r"\b(XCTAssert\w*|XCTUnwrap|XCTFail)\b.*failed"),
    re.compile(r"^\s*FAIL\s+\S+.*(REGRESSION|\[)"),             # perf/bench comparator
    re.compile(r"^\s*●\s"),                                     # jest
    re.compile(r"^not ok\b"),                                   # node --test / tsx --test
    re.compile(r"^\s*Fatal error:|Thread \d+: Fatal error|crashed|signal (SIG\w+)"),
    re.compile(r"(Flow suite|Test Suite '.*') (FAILED|failed)"),
    re.compile(r"^\S+\.(swift|ts|tsx|m|c|py):\d+(:\d+)?: error: "),  # compiler / test errors
    re.compile(r"Traceback \(most recent call last\)|^\w*Error: "),
]

GENERIC = re.compile(r"(error|failed|FAIL|✖|✕|✗|✘|●)[: ]")

NOISE = [
    re.compile(r"^\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d"),          # unified log / xcodebuild [MT] lines
    re.compile(r": warning: "),
    re.compile(r"^Invalidation reason:"),
    re.compile(r"^\["),
    re.compile(r"^\s*-- last lines:"),
    re.compile(r"\bPASSED\b|\b0 failed\b|\(0 unexpected\)"),
]

XCRESULT = re.compile(r"(/\S+\.xcresult)\s*$")


def xcresult_failures(text: str) -> list[str]:
    """Failing tests from the newest .xcresult bundle the log names, if xcresulttool works."""
    paths = [m.group(1) for line in text.splitlines() if (m := XCRESULT.search(line.strip()))]
    if not paths or not shutil.which("xcrun"):
        return []
    path = paths[-1]
    if not pathlib.Path(path).exists():
        return []
    try:
        out = subprocess.run(
            ["xcrun", "xcresulttool", "get", "test-results", "summary", "--path", path],
            capture_output=True, text=True, timeout=60, check=False,
        )
        data = json.loads(out.stdout)
    except (OSError, ValueError, subprocess.SubprocessError):
        return []
    lines = []
    for f in data.get("testFailures", []) or []:
        name = f.get("testIdentifierString") or f.get("testName") or "?"
        target = f.get("targetName")
        if target:
            name = f"{target}/{name}"
        lines.append(f"✗ {name}: {f.get('failureText', '').strip()}")
    return lines


SUITE_TOTAL = re.compile(r"(Flow suite|Test Suite '.*') (FAILED|failed)")


def collect(text: str, root: str, limit: int) -> tuple[list[str], list[str]]:
    """(all failure lines in priority order, the specific ones naming a test/flow/metric)."""
    def clean(line: str) -> str:
        if root:
            line = line.replace(root.rstrip("/") + "/", "")
        return line.rstrip()[:300]

    specific, generic = [], []
    for raw in text.splitlines():
        line = raw.rstrip()
        if not line.strip() or any(p.search(line) for p in NOISE):
            continue
        if any(p.search(line) for p in SPECIFIC):
            specific.append(clean(line))
        elif GENERIC.search(line):
            generic.append(clean(line))

    def dedupe(lines: list[str]) -> list[str]:
        out, seen = [], set()
        for line in lines:
            key = line.strip()
            if key and key not in seen:
                seen.add(key)
                out.append(line)
        return out

    named = dedupe(xcresult_failures(text) + specific)
    return dedupe(named + generic)[:limit], [l for l in named if not SUITE_TOTAL.search(l)]


def detail(lines: list[str]) -> str:
    """At most ~200 chars naming the first failure(s), safe inside a Markdown table cell."""
    if not lines:
        return ""
    picked = [l.strip().lstrip("✗✘✖✕●- ").strip() for l in lines[:2]]
    text = " · ".join(picked)
    if len(text) > 200:
        text = text[:197] + "..."
    return text.replace("|", "\\|").replace("`", "'")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("log")
    ap.add_argument("--root", default="")
    ap.add_argument("--max", type=int, default=20)
    ap.add_argument("--detail", action="store_true")
    args = ap.parse_args()

    try:
        text = pathlib.Path(args.log).read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        print(f"(could not read {args.log}: {exc})")
        return 0
    lines, named = collect(text, args.root, args.max)
    if args.detail:
        print(detail(named or lines))
    else:
        print("\n".join(lines) if lines else "(no failure lines matched; see the end of the log below)")
        for line in named:
            case = re.search(r"ReaderAppTests/(\w+)/(test\w+)", line)
            if case:
                suite, test = case.groups()
                print(f"Reproduce: Scripts/apptest.sh -only-testing:ReaderAppTests/{suite}/{test}")
                source = pathlib.Path(args.root) / "App/ReaderAppTests" / (suite + ".swift")
                if source.is_file():
                    for n, code in enumerate(source.read_text().splitlines(), 1):
                        if f"func {test}(" in code:
                            print(f"Source: {source}:{n}")
                            break
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
