"""Replayable historical Reader tasks. Keep agent outcomes separate from command timings."""
import json
from pathlib import Path
import statistics
import subprocess
import time

from .features import quick_test, verify, FEATURES
from .integration import git

# PR, feature and observable acceptance criteria. Use the first parent as the starting revision.
TASKS = {
    "65": ("storage", "Preserve unreadable blocks and merge external sidecar edits on save."),
    "66": ("sync", "Keep edits made while an earlier version is uploading."),
    "77": ("tts", "Skip running PDF headers and page numbers while retaining footnotes."),
    "79": ("ai", "Keep multi-turn focus and surface CLI failures with fake transports."),
    "83": ("audiobooks", "Keep pause during preparation and fall back for unplayable audio."),
    "88": ("navigation", "Restore position on reopen for PDF, EPUB and Markdown."),
    "89": ("highlights", "Restore PDF margin notes after scrolling away and returning."),
    "90": ("markdown", "Reveal a repeated quote at the correct highlighted occurrence."),
    "92": ("mobile", "Render Markdown on the phone and support attached notes."),
    "95": ("lightbox", "Enlarge a figure but leave a full-page PDF scan alone."),
}
HISTORY = Path("build/bench/results.jsonl")
METRICS = ("seconds", "tokens", "tool_calls", "interventions", "regressions", "first_ci_pass")


def configure(commands):
    p = commands.add_parser("bench", help="List, time or report historical task benchmarks")
    action = p.add_mutually_exclusive_group()
    action.add_argument("--run", choices=[*TASKS, "all"], help="Time current focused test routes")
    action.add_argument("--verify", choices=[*TASKS, "all"], help="Time isolated verification routes")
    action.add_argument("--record", type=Path, help="Import measured agent session outcomes (JSON array)")
    action.add_argument("--report", action="store_true")
    p.add_argument("--label", default="local")


def validate_outcome(row):
    if row.get("task") not in TASKS or row.get("first_ci_pass") not in (0, 1):
        raise ValueError("Expected a known task number (string) and first_ci_pass 0 or 1")
    for key in METRICS:
        value = row.get(key)
        if type(value) not in (int, float) or not 0 <= value < float("inf"):
            raise ValueError(f"Invalid {key}")
    if row["seconds"] <= 0:
        raise ValueError("Duration must be positive")


def save(row):
    HISTORY.parent.mkdir(parents=True, exist_ok=True)
    with HISTORY.open("a") as f:
        f.write(json.dumps(row) + "\n")
    print(json.dumps(row), flush=True)


def report():
    groups = {}
    for line in HISTORY.read_text().splitlines():
        row = json.loads(line)
        groups.setdefault((row["label"], row["kind"], row["task"]), []).append(row)
    for (label, kind, task), rows in sorted(groups.items()):
        summary = {key: statistics.median(r[key] for r in rows)
                   for key in METRICS if key in rows[0] and key != "first_ci_pass"}
        if kind == "session":
            summary["first_ci_pass_rate"] = statistics.mean(r["first_ci_pass"] for r in rows)
        else:
            summary["pass_rate"] = statistics.mean(r["passed"] for r in rows)
        print(label, kind, task, len(rows), json.dumps(summary))


def run(args):
    if args.report:
        report()
        return
    revision = git("rev-parse", "HEAD")
    if args.record:
        rows = json.loads(args.record.read_text())
        for row in rows:
            validate_outcome(row)
        for row in rows:
            save(dict({k: row[k] for k in METRICS}, label=args.label, task=row["task"],
                      revision=revision, kind="session"))
        return
    selected = args.run or args.verify
    if not selected:
        print(json.dumps(TASKS, indent=2))
        return
    failures = []
    built = False
    for task in TASKS if selected == "all" else [selected]:
        feature = FEATURES[TASKS[task][0]]
        start = time.monotonic()
        try:
            if args.run:
                quick_test(feature)
            else:
                verify(feature, reuse_host=built)
                built = built or "host" in feature
        except (subprocess.CalledProcessError, RuntimeError, OSError) as exc:
            print(exc)
            failures.append(task)
        save(dict(task=task, revision=revision, label=args.label, passed=task not in failures,
                  kind="test" if args.run else "verify", seconds=round(time.monotonic()-start, 3)))
    if failures:
        raise RuntimeError(f"Failed tasks: {failures}")
