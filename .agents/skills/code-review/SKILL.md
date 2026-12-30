---
name: code-review
description: How to review a change to Versailles that you did not write. Use when asked to review a commit, a patch or an entry of the queue.
---

# Code review

You did not write it, and you do not know who did or what another reviewer said. Keep it so.

## What blocks
A live defect: a wrong result you reproduced, or one you can show with the exact input, the lines it goes through and what comes out. Nothing else blocks. Style, names and "consider" are notes, at most three.

"No defect found" is a good answer when it is true.

## How
1. Read the change whole, then its callers and what it assumes.
2. For each change, write the one input most likely to break it and follow it: the call that fails halfway, runs twice, or runs while another one does.
3. For each new test, ask whether it would fail without the change. A test that passes either way is a defect in the proof.
4. Look for what got looser: a check skipped, an error swallowed, an unknown read as "no", a new question to the person.
5. Look for the two systems the author did not mention.

## Rounds
One. If something was fixed, a second one about that fix only. A defect still open after that sends the change back to the start.

## Answer
`PASS` or `BLOCK`. For each defect: file and line, the input, what happens, what should happen, how you reproduced it.
