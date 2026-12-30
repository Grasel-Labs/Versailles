---
name: project-goals
description: What Versailles is for, in order of priority, and the proof each goal needs. Read before choosing between two designs, cutting scope, or calling something done.
---

# Project goals

When two goals pull apart, the higher one wins.

1. **It never does what was not asked.** No action the person did not mean, none done twice, none on the wrong window, and "stop" stops at once. An ignored "stop" is the worst defect there is.
2. **It does what was asked, the first time.** The words of a real person, in Portuguese and in English, with the speech recognizer's mistakes in them.
3. **It acts at once.** The target is under 100 ms from the last word to the first action for what the machine can decide alone.
4. **It costs almost nothing.** An idle app does no work. A faster path that burns the processor is not a win.
5. **It asks little.** The safety gate decides what is asked: paying, sending, deleting for good, installing, sharing, security settings. Secrets, card and identity numbers are blocked, not asked. A new question on something the gate allows is a defect.
6. **It is the same app on macOS, Windows and Linux.** Same words, same result, same look.

## What counts as proof

| Claim | Bar |
|---|---|
| Fixed | A test that fails before the change for the reason you name, and passes after |
| Safe | You wrote the input most likely to break it, and it held |
| Faster | The `perf-analysis` skill: same machine, interleaved, with the number of runs |
| Works on three systems | It ran on the three. One compiled and two assumed is one |
| Done | What is left out is written down |

A result you did not see is not a result. Say "not tested" and where.
