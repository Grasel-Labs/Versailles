#!/bin/sh
# Evaluates `runs-on` of the macOS job in .github/workflows/ci.yml for each kind of run (no network).
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
WORKFLOW=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)/.github/workflows/ci.yml
[ -f "$WORKFLOW" ] || { echo "FAIL: ci.yml not found at $WORKFLOW" >&2; exit 1; }

python3 -I - "$WORKFLOW" <<'PY'
import re
import sys

workflow = open(sys.argv[1], encoding="utf-8").read()
job = workflow.split("\n  macos:\n", 1)[1].split("\n  linux-portable:\n", 1)[0]
expression = re.search(r"^    runs-on: \$\{\{ (.+) \}\}$", job, re.M).group(1)
# In GitHub expressions `&&` and `||` give back an operand, with the precedence of `and` and `or` here.
translated = expression.replace("&&", " and ").replace("||", " or ")
translated = re.sub(r"\b(?:github|vars)\.[\w.]+", lambda name: f"context({name.group(0)!r})", translated)

# name, event, repository the pull request comes from, MACOS_RUNNER, expected runner.
# A context property that is not there is null: a push has no pull request, a deleted fork no repository.
CASES = [
    ("the Mac tests need a desktop", "push", None, "offstage-macos", "offstage-macos-gui"),
    ("internal pull request with a desktop", "pull_request", "owner/app", "offstage-macos-gui", "offstage-macos-gui"),
    ("fork with a desktop configured", "pull_request", "someone/app", "offstage-macos-gui", "xcode-27"),
    ("deleted fork with a rented Mac", "pull_request", None, "offstage-macos", "xcode-27"),
    ("hosted Mac configured", "push", None, "xcode-27", "xcode-27"),
    ("push to main", "push", None, "own-mac", "own-mac"),
    ("pull request of this repository", "pull_request", "owner/app", "own-mac", "own-mac"),
    ("pull request from a fork", "pull_request", "someone/app", "own-mac", "xcode-27"),
    ("pull request from a deleted fork", "pull_request", None, "own-mac", "xcode-27"),
    ("push without the variable", "push", None, None, "xcode-27"),
    ("pull request of this repository without the variable", "pull_request", "owner/app", None, "xcode-27"),
    ("pull request from a fork without the variable", "pull_request", "someone/app", None, "xcode-27"),
]

failed = 0
for name, event, head, variable, expected in CASES:
    values = {
        "github.event_name": event,
        "github.repository": "owner/app",
        "github.event.pull_request.head.repo.full_name": head,
        "vars.MACOS_RUNNER": variable,
    }
    got = eval(translated, {"__builtins__": {}, "context": values.__getitem__})
    failed += got != expected
    print(f"  {'PASS' if got == expected else 'FAIL'}: {name}: {got}")

# Use the conditions from the workflow so a change in routing has to pass the same fork and quota cases.
def field(job, key):
    block = re.split(r"\n  [a-z][\w-]*:", workflow.split(f"\n  {job}:\n", 1)[1], 1)[0]
    expression = re.search(rf"^    {key}: (.+)$", block, re.M).group(1).strip()
    expression = expression.removeprefix("${{ ").removesuffix(" }}").replace("!cancelled()", "True")
    expression = expression.replace("&&", " and ").replace("||", " or ").replace("!", " not ")
    return re.sub(r"\b(?:github|vars|needs)\.[\w.-]+", lambda m: f"context({m.group(0)!r})", expression).strip()

eligible = field("windows-blacksmith", "if")
required = field("windows-runtime", "if")
runner = field("windows-runtime", "runs-on")
# event, ref, head, draft, enabled, desktop result, provider started, expected attempt, required job.
WINDOWS = [
    ("push", "refs/heads/main", None, None, "true", "", "yes", True, "ubuntu-latest"),
    ("push", "refs/heads/topic", None, None, "true", "", "", False, "windows-2022"),
    ("pull_request", "", "owner/app", False, "true", "", "yes", True, "ubuntu-latest"),
    ("pull_request", "", "owner/app", False, "true", "", "", True, "windows-2022"),
    ("pull_request", "", "owner/app", True, "true", "", "", False, "windows-2022"),
    ("pull_request", "", "owner/app", False, "", "", "", False, "windows-2022"),
    ("pull_request", "", "other/app", False, "true", "", "", False, "windows-2022"),
    ("pull_request", "", None, False, "true", "", "", False, "windows-2022"),
    ("pull_request", "", "owner/app", False, "true", "failed", "", False, None),
]
for event, ref, head, draft, enabled, verdict, started, attempt, final in WINDOWS:
    values = {
        "github.event_name": event, "github.ref": ref, "github.repository": "owner/app",
        "github.event.pull_request.head.repo.full_name": head, "github.event.pull_request.draft": draft,
        "vars.BLACKSMITH_WINDOWS": enabled, "needs.windows-instabox.outputs.verdict": verdict,
        "needs.windows-blacksmith.outputs.started": started,
    }
    context = {"__builtins__": {}, "context": values.__getitem__}
    got = (bool(eval(eligible, context)), eval(runner, context) if eval(required, context) else None)
    failed += got != (attempt, final)
    print(f"  {'PASS' if got == (attempt, final) else 'FAIL'}: Windows {event} {head} draft={draft} started={started}: {got}")

total = len(CASES) + len(WINDOWS)
print(f"{total - failed} passed, {failed} failed")
sys.exit(1 if failed else 0)
PY
