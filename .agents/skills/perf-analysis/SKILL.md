---
name: perf-analysis
description: How to measure and improve speed, memory and battery in Versailles. Use before claiming something got faster, slower or lighter, and when hunting a slow path.
---

# Performance analysis

No number, no win.

1. **Name what the person feels**: time from the last word to the first action, a dropped frame, a hot laptop. Then the counter that stands for it.
2. **Measure before you touch anything.** Guesses about the slow line are usually wrong. Take a profile and read it.
3. **Know if it works or waits.** For work, use counters: instructions, allocations, bytes, wakeups. They repeat from run to run. For a wait (another process, the disk, the network, a blocked main thread) only the clock shows it: time each step apart.
4. **Compare interleaved: A B B A, repeated.** The same machine, the same build flags, both versions built beforehand. All of A and then all of B measures the temperature of the room.
5. **Report the spread**: the number of rounds, the median and the worst. If most pairs do not agree on who won, there is no difference.
6. **Look at what you paid.** Speed bought with idle work or a check skipped is not speed. Memory needs a limit, written down.

Remove work before making it faster, and make it lazy before making it parallel. A cache needs the event that empties it, named.

Keep the change only if it wins on what you chose to measure and nothing else a person feels got worse. Otherwise revert it and write down what you learned.
