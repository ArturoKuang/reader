"""Read-only overlap analysis and guarded GitHub integration."""
import json
import re
from pathlib import Path
import subprocess
import time


def output(*args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).rstrip("\n")


def git(*args):
    return output("git", *args)


def overlaps(paths, base="origin/main"):
    """Compare intended paths with committed, staged, untracked and unstaged edits."""
    if not paths:
        return
    for block in git("worktree", "list", "--porcelain", "-z").split("\0\0"):
        fields = dict(item.split(" ", 1) for item in block.split("\0") if " " in item)
        if not fields.get("worktree") or not fields.get("HEAD"):
            continue
        root = Path(fields["worktree"])
        if not (root / ".git").exists() or root.resolve() == Path.cwd() or "prunable" in fields:
            continue
        other = fields.get("branch", fields["HEAD"][:10]).removeprefix("refs/heads/")
        try:
            ancestor = git("merge-base", base, fields["HEAD"])
            changed = output("git", "--literal-pathspecs", "diff", "--no-renames", "--name-only", "-z", ancestor,
                             "--", *sorted(paths), cwd=root)
            untracked = output("git", "--literal-pathspecs", "ls-files", "--others", "--exclude-standard", "-z",
                               "--", *sorted(paths), cwd=root)
            common = paths.intersection((changed + untracked).split("\0"))
            if common:
                print(f"Overlap with {other}: {', '.join(sorted(common))}")
        except (OSError, subprocess.CalledProcessError):
            print(f"Could not check {other}")


def local_head():
    branch = git("branch", "--show-current")
    if not branch or branch == "main":
        raise RuntimeError("Finish requires a named branch other than main.")
    if git("status", "--porcelain"):
        raise RuntimeError("Commit the intended changes and leave a clean tree before finishing.")
    return branch, git("rev-parse", "HEAD")


def check_base(head, base):
    if head == base or not git("diff", "--name-only", base, head):
        raise RuntimeError("Nothing to merge.")
    if git("merge-base", base, head) != base:
        raise RuntimeError("main advanced. Integrate origin/main and run ./reader finish again.")


def ready(info, head, base):
    if info["state"] != "OPEN" or info["isDraft"] or info["baseRefName"] != "main":
        raise RuntimeError("PR must be open, ready for review and targeting main.")
    if info["headRefOid"] != head or info["baseRefOid"] != base:
        raise RuntimeError("PR head or base changed. Refresh the branch and recheck.")
    if info["reviewDecision"] == "CHANGES_REQUESTED":
        raise RuntimeError("Review changes requested.")
    checks = info["statusCheckRollup"]
    passed = False
    for check in checks:
        if check.get("__typename") == "CheckRun":
            state = check.get("conclusion") if check.get("status") == "COMPLETED" else "PENDING"
            if check["name"] == "checks" and check.get("workflowName") == "Checks":
                if state in ("SKIPPED", "NEUTRAL"):
                    raise RuntimeError(f"Checks did not verify this change: {state}")
                passed = state == "SUCCESS"
        else:
            state = check.get("state")
        if state in ("PENDING", "EXPECTED", None, ""):
            return False
        if state not in ("SUCCESS", "NEUTRAL", "SKIPPED"):
            raise RuntimeError(f"CI {state}: {check.get('detailsUrl') or check.get('context')}")
    return passed and info["reviewDecision"] in ("", None, "APPROVED") and info["mergeStateStatus"] == "CLEAN"


def finish(args):
    branch, head = local_head()
    if not args.dry_run:
        subprocess.run(["git", "fetch", "origin", "main"], check=True)
    base = git("rev-parse", "origin/main")
    check_base(head, base)
    print(f"{branch} {head[:10]} → main {base[:10]}", flush=True)
    if args.dry_run:
        subprocess.run(["Scripts/check.sh", "--plan-pr"], check=True)
        return
    subprocess.run(["Scripts/check.sh", "pr"], check=True)
    if local_head() != (branch, head):
        raise RuntimeError("Branch changed during verification.")
    remote = git("remote", "get-url", "--push", "--all", "origin")
    match = re.fullmatch(r"(?:git@github\.com:|https://github\.com/|ssh://git@github\.com/)([\w.-]+/[\w.-]+)", remote)
    if not match or remote != git("remote", "get-url", "origin"):
        raise RuntimeError("Expected the same GitHub origin for fetching and pushing.")
    repo = match.group(1).removesuffix(".git")
    if not git("ls-remote", "origin", "refs/heads/main").startswith(base + "\t"):
        raise RuntimeError("main advanced during verification. Refresh the branch and recheck.")
    subprocess.run(["git", "push", "origin", f"{head}:refs/heads/{branch}"], check=True)

    def pr(*params):
        return output("gh", "pr", *params, "--repo", repo)

    prs = json.loads(pr("list", "--head", branch, "--base", "main", "--state", "open",
                        "--json", "url,isCrossRepository"))
    urls = [item["url"] for item in prs if not item["isCrossRepository"]]
    if urls:
        url = urls[0]
    else:
        title = args.title or git("log", "-1", "--format=%s")
        body = args.body or git("log", "--format=- %s", f"{base}..{head}")
        url = pr("create", "--head", branch, "--base", "main", "--title", title,
                 "--body", body + "\n\nVerified with `./reader check`.")
    print(url, flush=True)
    deadline = time.monotonic() + 1800
    fields = "state,isDraft,headRefOid,baseRefOid,baseRefName,mergeStateStatus,reviewDecision,statusCheckRollup"
    while time.monotonic() < deadline:
        info = json.loads(pr("view", url, "--json", fields))
        if ready(info, head, base):
            if local_head() != (branch, head):
                raise RuntimeError("Local branch changed while waiting for CI.")
            if not git("ls-remote", "origin", "refs/heads/main").startswith(base + "\t"):
                raise RuntimeError("main changed during CI. Integrate origin/main and verify again.")
            pr("merge", url, "--merge", "--match-head-commit", head)
            merged = json.loads(pr("view", url, "--json", "state,mergeCommit"))
            if merged["state"] != "MERGED":
                raise RuntimeError(f"Merge not confirmed for {url}")
            print("Merged", merged["mergeCommit"]["oid"])
            return
        print("Waiting for checks and reviews:", info["mergeStateStatus"], flush=True)
        time.sleep(10)
    raise RuntimeError(f"Still waiting for checks or review on {url}. No merge attempted.")
