#!/usr/bin/env python3
"""The contrast of each text on each ground in tmls/Model/Theme.swift: at least 4.5 to 1, 7 to 1 for
the plain texts of the theme with high contrast."""
import itertools, pathlib, re, sys

source = pathlib.Path(__file__).with_name("tmls").joinpath("Model/Theme.swift").read_text()
tone = r"Tone\(0x(\w{6}), 0x(\w{6})\)"

def light(colour):
    parts = [int(colour[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    parts = [p / 12.92 if p <= 0.04045 else ((p + 0.055) / 1.055) ** 2.4 for p in parts]
    return 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]

def ratio(a, b):
    a, b = sorted((light(a), light(b)), reverse=True)
    return (a + 0.05) / (b + 0.05)

accents = {n: {"ink": (a, b), "fill": (c, d)} for n, a, b, c, d in
           re.findall(rf"static let (\w+) = Accent\(ink: {tone}, fill: {tone}\)", source)}
extra = {n: (a, b) for n, a, b in re.findall(rf"var (failed|added) = {tone}", source)}
code = re.findall(tone, source[source.index("enum CodeTone"):])
themes = re.findall(r"static let (\w+) = Theme\((.*?)accent: \.(\w+)\)", source, re.S)
assert len(accents) == 8 and len(extra) == 2 and len(code) == 4 and len(themes) == 6
bad = 0
for name, body, own in themes:
    tones = {n: (a, b) for n, a, b in re.findall(rf"(\w+): {tone}", body)}
    assert len(tones) == 7, name
    for way in (1,) if name == "black" else (0, 1):
        found = []
        def check(what, text, ground, least):
            global bad
            value = ratio(text, ground)
            found.append((value, what))
            if value < least:
                bad += 1
                print(f"TOO LOW {name} {'dark' if way else 'light'}: {what} {value:.2f}, needs {least}")
        for ground in ("page", "desk", "card", "bubble", "code"):
            for text in ("text", "dim"):
                check(f"{text} on {ground}", tones[text][way], tones[ground][way], 7 if name == "contrast" else 4.5)
            for text, pair in extra.items(): check(f"{text} on {ground}", pair[way], tones[ground][way], 4.5)
            for accent, pair in accents.items(): check(f"{accent} on {ground}", pair["ink"][way], tones[ground][way], 4.5)
        for at, pair in enumerate(code):
            for ground in ("page", "code"): check(f"code colour {at + 1} on {ground}", pair[way], tones[ground][way], 4.5)
        for accent, pair in accents.items(): check(f"white on {accent}", "FFFFFF", pair["fill"][way], 4.5)
        value, what = min(found)
        print(f"{name:9} {'dark ' if way else 'light'} lowest {value:.2f} ({what}), {len(found)} checked")
sys.exit(1 if bad else 0)
