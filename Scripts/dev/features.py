"""Feature routing, source discovery and isolated verification."""
import json
import os
import shlex
import tempfile
from pathlib import Path
import re
import subprocess

FEATURES = json.loads(Path(__file__).with_suffix(".json").read_text())
RV = ".claude/skills/verify/scripts/reader-verify"
PACKAGES = {"core": "ReaderCore", "sync": "ReaderSync"}


def test_file(layer, test):
    name = test.split("/")[0]
    if layer == "host":
        return Path(f"App/ReaderAppTests/{name}.swift")
    package = PACKAGES[layer]
    return Path(f"Packages/{package}/Tests/{package}Tests/{name}.swift")


def validate(features):
    for name, feature in features.items():
        unknown = feature.keys() - {"sources", "core", "sync", "host", "checks", "guide",
                                    "invariant", "journey", "jest"}
        if unknown or not feature.get("sources") or not feature.get("invariant"):
            raise ValueError(f"{name}: incomplete or unknown feature fields {unknown}")
        if not any(feature.get(key) for key in ("core", "sync", "jest")):
            raise ValueError(f"{name}: missing test route")
        if not any(feature.get(key) for key in ("host", "journey", "checks")):
            raise ValueError(f"{name}: missing verification route")
        if set(feature.get("checks", [])) - {"spec", "synce2e", "mobile"}:
            raise ValueError(f"{name}: unknown check")
        if feature.get("journey") not in (None, "marks", "highlights"):
            raise ValueError(f"{name}: unknown driver journey")
        files = [Path(p) for p in feature["sources"]]
        files.extend(Path("apps/mobile") / p for p in feature.get("jest", []))
        if "guide" in feature:
            files.append(Path(".claude/skills/verify/features") / (feature["guide"] + ".md"))
        for file in files:
            if not file.is_file():
                raise ValueError(f"{name}: missing {file}")
        for layer in ("core", "sync", "host"):
            for test in feature.get(layer, []):
                file = test_file(layer, test)
                suite, _, method = test.partition("/")
                source = file.read_text()
                method_pattern = re.escape(method) if method else r"test\w+"
                if not re.search(rf"\bclass {re.escape(suite)}\b", source) or not re.search(
                    rf"\bfunc {method_pattern}\(", source
                ):
                    raise ValueError(f"{name}: stale {test} in {file}")


def describe(name):
    info = FEATURES[name]
    tests = {str(test_file(layer, test)) for layer in ("core", "sync", "host")
             for test in info.get(layer, [])}
    tests.update("apps/mobile/" + path for path in info.get("jest", []))
    guide = (".claude/skills/verify/features/" + info["guide"] + ".md"
             if "guide" in info else "docs/development.md#verification")
    return dict(info, guide=guide, tests=sorted(tests),
                commands=[f"./reader test {name}", f"./reader verify {name}"])


def run_test(command, cwd=".", env=None):
    log_dir = Path(os.environ.get("READER_CHECK_LOG_DIR", "build/reader-check"))
    log_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=log_dir, prefix="focused-", suffix=".log", delete=False) as f:
        result = subprocess.run(command, cwd=cwd, env=env, stdout=f, stderr=subprocess.STDOUT)
    text = Path(f.name).read_text(errors="replace")
    empty = re.search(r"no matching test cases|Executed 0 tests,", text, re.IGNORECASE)
    if result.returncode or empty:
        subprocess.run(["python3", "Scripts/ci/failure-lines.py", f.name, "--root", str(Path.cwd())])
        reason = "No matching tests" if empty else "Test failure"
        raise RuntimeError(f"{reason} in {f.name}. Reproduce in {cwd}: {shlex.join(command)}")
    print(f"Passed {command[0]} ({f.name})", flush=True)


def quick_test(feature):
    for layer, package in PACKAGES.items():
        if layer in feature:
            filters = [part for test in feature[layer]
                       for part in ("--filter", r"\." + re.escape(test) + ("$" if "/" in test else "/"))]
            run_test(["swift", "test", "--parallel", "--package-path", "Packages/" + package, *filters])
    if "jest" in feature:
        run_test(["node_modules/.bin/jest", "--watchman=false", "--runInBand",
                  "--runTestsByPath", *feature["jest"]], cwd="apps/mobile")


def journey(name):
    """Only touch a new driver instance owned by this run, even during cleanup."""
    evidence = Path(".verify-evidence")
    if (evidence / "current-run").exists():
        raise RuntimeError("Active verification session. Run reader-verify doctor before cleanup.")
    ready = subprocess.check_output([RV, "launch", "--book", "pdf-text-10p"], text=True)
    run_id = re.search(r"READY run=([\w-]+)", ready).group(1)
    print(ready.strip(), flush=True)

    def drive(*args):
        return subprocess.check_output([RV, "--run-id", run_id, *args], text=True)

    path = evidence / run_id
    try:
        print(drive("doctor"))
        drive("snapshot", "before")
        drive("sidecar", "before")
        if name == "highlights":
            drive("select-quote", "brown fox", "--prefix", "The quick ", "--suffix", " jumps")
            drive("menu", "Tools", "Highlight Yellow")
            expected = {"quote": "brown fox", "color": 1, "page": 3}
        else:
            drive("key", "m")
            drive("key", "a")
            expected = {"symbol": "a", "scope": "local"}
        drive("key", "s", "command")
        drive("wait-settled")
        state = drive("state")
        (path / "after.json").write_text(state)
        drive("snapshot", "after")
        drive("sidecar", "after")
        doc = json.loads(state)["documents"][0]
        if doc[name] != 1 or doc["isDirty"]:
            raise RuntimeError(f"Unexpected {name} state in {path}/after.json")
        saved = (path / "sidecar-after" / (name + ".md")).read_text()
        records = [json.loads(raw) for raw in re.findall(r"<!-- reader (\{.*?\}) -->", saved)]
        if not any(expected.items() <= record.items() for record in records):
            raise RuntimeError(f"Missing {expected} in {path}/sidecar-after/{name}.md")
        print(drive("verify-books"))
    finally:
        print(drive("cleanup"))
        print(f"Evidence: {path}")


def verify(feature, reuse_host=False):
    if "host" in feature:
        targets = ["-only-testing:ReaderAppTests/" + test for test in feature["host"]]
        env = dict(os.environ, READER_APPTEST_SKIP_BUILD="1" if reuse_host else "0")
        run_test(["Scripts/apptest.sh", *targets], env=env)
    if "journey" in feature:
        if "host" not in feature:
            subprocess.run([RV, "build"], check=True)
        journey(feature["journey"])
    if "checks" in feature:
        subprocess.run(["Scripts/check.sh", *feature["checks"]], check=True)
