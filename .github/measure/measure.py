import collections, glob, json, re, sys

starts, opened = collections.defaultdict(list), {}
body, open_, issues, run = [], [], collections.Counter(), {}
for line in open(sys.argv[1], encoding="utf-8"):
    try:
        record = json.loads(line)
    except ValueError:
        continue
    if record.get("kind") != "event":
        continue
    event = record["payload"]
    kind, test, at = event["kind"], event.get("testID"), event["instant"]["absolute"]
    if kind in ("runStarted", "runEnded"):
        run[kind] = at
    if not test or "(" not in test:
        continue
    if kind == "testStarted":
        opened[test] = at
    elif kind == "testEnded" and test in opened:
        open_.append((at - opened.pop(test), test))
    elif kind == "testCaseStarted":
        starts[test].append(at)
    elif kind == "testCaseEnded" and starts[test]:
        body.append((at - starts[test].pop(0), test))
    elif kind == "issueRecorded" and not event.get("issue", {}).get("isKnown"):
        issues[test] += 1

body.sort(reverse=True)
open_.sort(reverse=True)
print("RESULT total=%.0fs tests=%d cases=%d running_longest=%.1fs running_over60=%d running_over10=%d open_longest=%.0fs open_over60=%d issues=%d unfinished=%d" % (
    run.get("runEnded", 0) - run["runStarted"] if "runEnded" in run else -1, len(open_), len(body),
    body[0][0] if body else 0, sum(d > 60 for d, _ in body), sum(d > 10 for d, _ in body),
    open_[0][0] if open_ else 0, sum(d > 60 for d, _ in open_), sum(issues.values()), len(opened)))
for seconds, test in body[:8]:
    print("SLOW %.1fs %s" % (seconds, test))
for test, count in issues.most_common(20):
    print("ISSUE x%d %s" % (count, test))
