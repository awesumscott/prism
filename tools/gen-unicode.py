#!/usr/bin/env python3
"""Generate prism's Unicode tables, src/text/unicode_data.zig, from the Unicode Character Database.

src/text/unicode.zig imports that file; nothing is pasted by hand. To track a Unicode release, download
that version's UCD files into one directory and run:

    python3 tools/gen-unicode.py <ucd-dir> [<out.zig>]       (default out: src/text/unicode_data.zig)

Files read (found directly in <ucd-dir>, or in the auxiliary/ and emoji/ subdirectories of a UCD mirror;
every one is required, a missing file is a hard error):
    EastAsianWidth.txt         Wide (W) + Fullwidth (F)                     -> wide  (width 2)
    emoji-data.txt             Emoji_Presentation                           -> wide  (width 2)
                               Extended_Pictographic                        -> ext_pic
    DerivedCoreProperties.txt  Grapheme_Extend + Default_Ignorable_Code_Point -> zero (width 0)
                               InCB=Consonant/Linker/Extend                 -> incb_*
    GraphemeBreakProperty.txt  Control/Prepend/SpacingMark/Extend/L/V/T     -> the GCB tables
(GraphemeBreakTest.txt of the same version is what src/text/unicode.zig's conformance test checks;
src/text/testdata/ holds its vendored copy.)

`zero` is Grapheme_Extend UNION Default_Ignorable_Code_Point minus U+115F (HANGUL CHOSEONG FILLER, East Asian
Wide: a syllable it starts is 2 columns), which keeps U+200B, U+200D-U+200F,
U+2060-U+2064 and U+FEFF at width 0. All tables are sorted, disjoint, inclusive [lo, hi] ranges.
"""
import os
import re
import sys

RANGE_RE = re.compile(r"^([0-9A-Fa-f]+)(?:\.\.([0-9A-Fa-f]+))?\s*;")


def find(ucd, name):
    for sub in ("", "auxiliary", "emoji", "extracted"):
        p = os.path.join(ucd, sub, name)
        if os.path.exists(p):
            return p
    sys.exit(f"gen-unicode: required UCD file {name} not found under {ucd}")


def parse(path, prop, value=None):
    """Code-point ranges whose property field equals `prop` (and, for `Prop; Value` files like InCB, whose third field is `value`)."""
    pts = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            m = RANGE_RE.match(line)
            if not m:
                continue
            fields = [x.strip() for x in line.split(";")]
            if len(fields) < 2 or fields[1] != prop:
                continue
            if value is not None and (len(fields) < 3 or fields[2] != value):
                continue
            lo = int(m.group(1), 16)
            hi = int(m.group(2), 16) if m.group(2) else lo
            pts.append((lo, hi))
    if not pts:
        sys.exit(f"gen-unicode: no {prop} {value or ''} entries in {path}")
    return pts


def parse_eaw(path, want):
    """EastAsianWidth.txt has the class in field 1 with no property name: `0021..0023;Na`."""
    pts = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            m = RANGE_RE.match(line)
            if not m:
                continue
            fields = [x.strip() for x in line.split(";")]
            if fields[1] not in want:
                continue
            lo = int(m.group(1), 16)
            hi = int(m.group(2), 16) if m.group(2) else lo
            pts.append((lo, hi))
    if not pts:
        sys.exit(f"gen-unicode: no {sorted(want)} entries in {path}")
    return pts


def coalesce(ranges):
    """Sort + merge overlapping/adjacent ranges into a minimal disjoint sorted list."""
    out = []
    for lo, hi in sorted(ranges):
        if out and lo <= out[-1][1] + 1:
            out[-1] = (out[-1][0], max(out[-1][1], hi))
        else:
            out.append((lo, hi))
    return out


def subtract(ranges, lo, hi):
    """`ranges` (coalesced) minus the inclusive range [lo, hi]."""
    out = []
    for a, b in coalesce(ranges):
        if b < lo or a > hi:
            out.append((a, b))
            continue
        if a < lo:
            out.append((a, lo - 1))
        if b > hi:
            out.append((hi + 1, b))
    return out


def version_of(path):
    with open(path, encoding="utf-8") as f:
        m = re.search(r"(\d+\.\d+\.\d+)", f.readline())
    if not m:
        sys.exit(f"gen-unicode: no version in the first line of {path}")
    return m.group(1)


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(f"usage: {sys.argv[0]} <path-to-UCD-dir> [<out.zig>]")
    ucd = sys.argv[1]
    here = os.path.dirname(os.path.abspath(__file__))
    out_path = sys.argv[2] if len(sys.argv) == 3 else os.path.join(here, "..", "src", "text", "unicode_data.zig")

    eaw = find(ucd, "EastAsianWidth.txt")
    dcp = find(ucd, "DerivedCoreProperties.txt")
    emo = find(ucd, "emoji-data.txt")
    gbp = find(ucd, "GraphemeBreakProperty.txt")
    version = version_of(dcp)
    for p in (eaw, gbp):  # emoji-data.txt's header carries no version number
        if version_of(p) != version:
            sys.exit(f"gen-unicode: {p} is not Unicode {version}")

    gcb = lambda v: parse(gbp, v)
    tables = [
        ("zero", "Grapheme_Extend + Default_Ignorable_Code_Point: width 0.",
         # U+115F HANGUL CHOSEONG FILLER is Default_Ignorable but East Asian Wide, and it STARTS a syllable
         # (L filler + V + T): left in `zero` a syllable that begins with it would measure 0 instead of 2.
         # U+1160 (the jungseong filler) stays zero. U+3164 and U+FFA0 (the other fillers, also
         # Default_Ignorable) stay zero too: they stand alone and draw nothing.
         subtract(parse(dcp, "Grapheme_Extend") + parse(dcp, "Default_Ignorable_Code_Point"), 0x115F, 0x115F)),
        ("wide", "East_Asian_Width W/F + Emoji_Presentation: width 2.",
         parse_eaw(eaw, {"W", "F"}) + parse(emo, "Emoji_Presentation")),
        ("control", "GCB=Control (CR and LF are separate).", [r for r in gcb("Control")]),
        ("hangul_l", "GCB=L.", gcb("L")),
        ("hangul_v", "GCB=V.", gcb("V")),
        ("hangul_t", "GCB=T.", gcb("T")),
        ("prepend", "GCB=Prepend.", gcb("Prepend")),
        ("spacing_mark", "GCB=SpacingMark.", gcb("SpacingMark")),
        ("extend", "GCB=Extend.", gcb("Extend")),
        ("ext_pic", "Extended_Pictographic.", parse(emo, "Extended_Pictographic")),
        ("incb_consonant", "InCB=Consonant.", parse(dcp, "InCB", "Consonant")),
        ("incb_linker", "InCB=Linker.", parse(dcp, "InCB", "Linker")),
        ("incb_extend", "InCB=Extend.", parse(dcp, "InCB", "Extend")),
    ]

    out = [
        "//! GENERATED by tools/gen-unicode.py from the Unicode Character Database. Do not edit; regenerate.",
        "//! Sorted, disjoint, inclusive [lo, hi] code-point ranges.",
        "",
        f'pub const unicode_version = "{version}";',
        "",
    ]
    for name, doc, ranges in tables:
        out.append(f"/// {doc}")
        out.append(f"pub const {name} = [_][2]u21{{")
        for lo, hi in coalesce(ranges):
            out.append(f"    .{{ 0x{lo:04X}, 0x{hi:04X} }},")
        out.append("};")
        out.append("")
    with open(out_path, "w", encoding="utf-8") as f:
        f.write("\n".join(out))


if __name__ == "__main__":
    main()
