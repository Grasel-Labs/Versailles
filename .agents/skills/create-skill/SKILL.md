---
name: create-skill
description: How to add, change or delete a file in .agents/skills. Use when the same correction came up twice, or when a skill is suspected of not helping.
---

# Create a skill

A skill holds judgment: what a careful person weighs when the answer is not obvious. If a machine can check it, it is not a skill. Make it a type, a test, or a check in the queue.

## Write
- Start from real friction: the change that went wrong, the review that missed it. No friction, no skill.
- One page. One subject. The description says when to open it, in the words of someone who needs it.
- Say why, and give one example of getting it wrong. Leave out what any good engineer already does.

## Prove it: blinded A/B
1. Take at least three past tasks where the outcome is known, and hide the outcome.
2. Run each one with the skill as it is and with your edit: same model, same brief, clean context.
3. A judge from another model scores the results without knowing which is which. Shuffle the order.
4. The edit enters only if it wins. A tie loses, because every line costs attention on every task.

## Cut
Take one rule out and run the same comparison. If nothing gets worse, the rule stays out. Do this for every skill from time to time, not only for the new ones.
