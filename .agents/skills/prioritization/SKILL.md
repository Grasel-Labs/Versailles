---
name: prioritization
description: How to choose what to do next in Versailles from a list of issues, findings and ideas. Use when triaging, planning a version, or deciding whether something you noticed is worth doing now.
---

# Prioritization

Ask in this order, and stop at the first yes.

1. Can it make the app act without being asked, act twice, ignore "stop", or let out a secret or something private? Now, before anything else.
2. Did a person hit it, using the published version? Next. What someone met beats what someone imagined.
3. Does it hold back everybody else: a broken main, a slow or flaky check, a missing tool? Then it is worth more than any single feature.
4. Does it bring one system up to the other two?
5. Everything else, by how many people feel it divided by how long it takes to prove. The cost is the proof, not the typing.

## Judgment
- Reproduce before you rank. Half of a list is already fixed, and some of it never was a defect.
- One cause often hides behind several reports. Rank causes.
- Small and certain goes before large and likely.
- Something you noticed on the way is a line in your report, not part of your change.
- Dropping an idea is a result. Write why, so it does not come back next week.
