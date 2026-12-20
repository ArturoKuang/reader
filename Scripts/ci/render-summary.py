#!/usr/bin/env python3
"""Render a concise Markdown CI summary table to stdout (and $GITHUB_STEP_SUMMARY)."""

import json
import os
import pathlib
import sys


PHASE_ORDER = [
    ("core", "Fast (parallel)"),
    ("sync", "Fast (parallel)"),
    ("mobile", "Fast (parallel)"),
    ("spec", "Fast (parallel)"),
    ("corpus", "Fast (parallel)"),
    ("synce2e", "Fast (parallel)"),
    ("app", "macOS Build & Guard"),
    ("apptest", "macOS App Integration"),
]


def load_results(path: pathlib.Path) -> dict[str, dict]:
    by_name: dict[str, dict] = {}
    if not path.is_file():
        return by_name
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            continue
        name = row.get("name")
        if name:
            by_name[name] = row
    return by_name


def main() -> int:
    log_dir = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path(
        os.environ.get("READER_CHECK_LOG_DIR", "/tmp/reader-check")
    )
    title = sys.argv[2] if len(sys.argv) > 2 else "Reader CI Summary"

    results = load_results(log_dir / "results.jsonl")
    plan_path = log_dir / "plan.json"
    plan = json.loads(plan_path.read_text(encoding="utf-8")) if plan_path.is_file() else {}

    lines = [f"## {title}", ""]
    if plan:
        mode = "docs-only PR" if plan.get("docs_only") else "diff-selected PR tier"
        base = plan.get("base", "unknown")
        nfiles = plan.get("changed_count", 0)
        lines.append(f"- **Plan:** `{mode}` ({nfiles} changed files vs `{base}`)")
        if plan.get("suggest_full"):
            lines.append(
                f"- **Full-tier advice:** {plan['suggest_full']} "
                "(add the `full` PR label or run `Scripts/check.sh full`)"
            )
        lines.append("")

    lines += [
        "| Check | Phase | Status | Duration | Notes |",
        "| --- | --- | --- | ---: | --- |",
    ]

    known = set()
    planned = set(plan.get("selected", []))
    total_secs = 0
    for name, phase in PHASE_ORDER:
        known.add(name)
        row = results.get(name)
        if row:
            status = row.get("status", "UNKNOWN")
            secs = row.get("seconds")
            dur = f"{secs}s" if isinstance(secs, (int, float)) else "-"
            if isinstance(secs, (int, float)):
                total_secs += int(secs)
            note = row.get("detail", "")
            badge = {"PASS": "PASS", "FAIL": "**FAIL**", "SKIP": "SKIP"}.get(status, status)
            lines.append(f"| `{name}` | {phase} | {badge} | {dur} | {note} |")
        elif plan and name not in planned:
            lines.append(f"| `{name}` | {phase} | skipped | - | unchanged in PR diff |")

    for name, row in results.items():
        if name in known:
            continue
        secs = row.get("seconds")
        dur = f"{secs}s" if isinstance(secs, (int, float)) else "-"
        lines.append(f"| `{name}` | Other | {row.get('status', '?')} | {dur} | {row.get('detail', '')} |")

    lines += ["", f"_Sum of executed check durations: {total_secs}s (fast checks ran in parallel)._", ""]

    timings = {}
    for file in (log_dir / "apptest").glob("timing-*.json"):
        for operation, seconds in json.loads(file.read_text()).items():
            timings.setdefault(operation, []).append((seconds, file.stem[7:]))
    if timings:
        lines += ["### Corpus timings across workers", "",
                  "| Operation | Total worker seconds | Slowest case |",
                  "| --- | ---: | --- |"]
        for operation, cases in sorted(timings.items()):
            slow, name = max(cases)
            total = sum(t for t, _ in cases)
            lines.append(f"| {operation} | {total:.2f} | {name} ({slow:.2f}s) |")
        lines.append("")

    # What failed, per failed check, so nobody has to download the log artifact to find out.
    for name, row in results.items():
        if row.get("status") != "FAIL":
            continue
        failures = log_dir / f"{name}.failures.txt"
        body = failures.read_text(encoding="utf-8", errors="replace").strip() if failures.is_file() else ""
        if not body:
            body = f"(no failure lines captured; see {name}.log in the check-logs artifact)"
        lines += [f"<details open><summary><code>{name}</code> failures</summary>", "", "```", body, "```", "", "</details>", ""]
    md = "\n".join(lines)
    print(md)

    summary_file = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_file:
        with open(summary_file, "a", encoding="utf-8") as fh:
            fh.write(md + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
