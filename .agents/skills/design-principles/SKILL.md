---
name: design-principles
description: The tradeoffs, defaults and invariants of Versailles. Read before adding a type, a setting, a retry, a fallback, a cache or a new file.
---

# Design principles

## Invariants
- **The safety gate has the last word.** A faster way around a check is a defect, also when every test passes.
- **Unknown is not "no".** A sensor that failed, a file that was busy and a window that did not answer are a third value. Code that folds them into false has lost settings and answered questions nobody heard.
- **What was done is known.** After a failure in the middle, the code can say which steps happened, so nothing is repeated.
- **Acting before the last word is only for what can be undone**, and it is undone when the final words turn out different. Closing, deleting, sending and paying wait for the end.
- **In a question, what was read from the screen is only drawn**, never spoken. Nothing read from the screen goes to a log or a report.

## Defaults
- Fix the cause at the lowest layer that owns it. A guard in the caller leaves the next caller broken.
- Make the wrong state impossible with a type before you check for it. Check for it before you write it in a document.
- Put shared behavior in Core or Runtime and a thin adapter per system. If two systems need the same `if`, it is in the wrong place.
- Delete before you add. A setting, a flag or a layer needs someone who uses it today.
- Prefer an event to a timer. Prefer nothing running to both.

## Tradeoffs already decided
- Losing a request is better than accepting somebody else's voice. "Stop" and "no" are the exception: they work in any voice, with no proof.
- Failing with a clear sentence is better than a guess that acts.
- Repeating six lines is better than an abstraction with one user.

If you break one of these on purpose, say which one and why in the commit message.
