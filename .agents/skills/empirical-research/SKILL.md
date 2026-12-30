---
name: empirical-research
description: How to settle a question about a system, a library or a cause. Use when you are about to rely on how something "should" behave, or when two explanations fit the same failure.
---

# Empirical research

1. **Write the question so an experiment can answer it.** "Does `fileExists` answer false while another program holds the file?" and not "why is Windows flaky?".
2. **Read the primary source.** The code of the exact version we build with, then the vendor's reference. A blog, a memory or another model is a hint about where to look.
3. **Try to prove yourself wrong.** Write down what you would see if your explanation were false, then build the smallest thing that could show it. A prototype that can only agree with you tests nothing.
4. **Run it where it matters.** Behavior of files, windows, sound and permissions differs per system. What holds on macOS says nothing about Windows.
5. **Keep the number.** Runs, failures, machine, version. One run is an anecdote, and a race needs dozens.

Stop when the evidence picks one explanation. If it does not, say which experiment would, and do not fix anything yet.

Report: the question, what you ran, what came out, what it rules out, what is still open. Throw the prototype away.
