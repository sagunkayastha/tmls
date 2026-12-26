#!/usr/bin/env python3
"""What MotionMeter.swift wrote, as a table: `motion.py motion.tsv [more.tsv ...]`.

For each move the frames around it. "work": the main thread's own time in ms for the whole move and
for its worst interval; "late": display-link intervals with more than 16.7 ms of main-thread work;
"8 ms": the same at 8.3 ms; "gaps": intervals longer than 1.5 times the usual callback interval.
The middle of all repeats. These counters do not measure presentation. Separate pan details cover
the actual gesture and the next 700 ms, grouping intervals by their ending callback.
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
    pans = []
    for clock, name in events:
        phase = [p for at, p in phases if at <= clock]
        if not phase or phase[-1].startswith("end"):
            continue
        if name.startswith("pan "):
            _, panel, start, samples, updates = name.split()
            start = float(start)
            drag, settle = [], []
            for (t, cpu), (_, previous) in zip(frames[1:], frames):
                if start <= t <= clock + 700:
                    (drag if t <= clock else settle).append(float(cpu) - float(previous))
            pans.append((phase[-1], panel, clock - start, samples, updates, drag, settle))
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
    if pans:
        print("Each pan             panel      ms  inputs  writes   drag CPU  late  next 700 CPU  late")
        for phase, panel, duration, samples, updates, drag, settle in pans:
            print(f"{phase:21}{panel:7}{duration:6.0f}{samples:>8}{updates:>8}"
                  f"{sum(drag):11.0f}{sum(w > 16.7 for w in drag):6}"
                  f"{sum(settle):14.0f}{sum(w > 16.7 for w in settle):6}")
