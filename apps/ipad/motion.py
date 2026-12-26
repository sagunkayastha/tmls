#!/usr/bin/env python3
"""What MotionMeter.swift wrote, as a table: `motion.py motion.tsv [more.tsv ...]`.

For each move the frames around it. "work": the main thread's own time in ms for the whole move and
for its worst frame; "late": frames whose work alone is more than 16.7 ms, so that they cannot come
in time on any screen; "8 ms": the same for 120 frames a second; "gaps": frames that came more than
half a frame too late by the clock, which counts only on an iPad. The middle of all repeats.
"""
import collections
import statistics
import sys

for path in sys.argv[1:]:
    frames, events, phases = [], [], []
    for line in open(path):
        kind, clock, rest = line.rstrip("\n").split("\t", 2)
        {"frame": frames, "event": events, "phase": phases}[kind].append((float(clock), rest))
    usual = statistics.median(b[0] - a[0] for a, b in zip(frames, frames[1:]))
    phases = phases or [(0, "iPad")]
    found = collections.defaultdict(list)
    for clock, name in events:
        phase = [p for at, p in phases if at <= clock]
        if not phase or phase[-1].startswith("end"):
            continue
        # The open/close event is at release. Include the drag in recorded trials too.
        first = clock - (900 if phase[-1].startswith(("finger", "film finger", "iPad")) else 60)
        at = [n for n, (t, _) in enumerate(frames) if first <= t <= clock + 700]
        work = [float(frames[n][1]) - float(frames[n - 1][1]) for n in at if n]
        gaps = sum(frames[n][0] - frames[n - 1][0] > usual * 1.5 for n in at if n)
        if work:
            found[phase[-1], name].append((sum(work), max(work), sum(w > 16.7 for w in work), sum(w > 8.3 for w in work), gaps, len(work)))
    print(f"{path}, a frame each {usual:.1f} ms")
    print(f"{'phase':18}{'move':18}{'times':>5}{'work':>8}{'worst':>8}{'late':>6}{'8 ms':>6}{'gaps':>6}{'frames':>8}")
    for (phase, name), all_of in found.items():
        middle = [statistics.median(column) for column in zip(*all_of)]
        print(f"{phase:18}{name:18}{len(all_of):5}{middle[0]:8.0f}{middle[1]:8.1f}{middle[2]:6.0f}{middle[3]:6.0f}{middle[4]:6.0f}{middle[5]:8.0f}")
