#!/usr/bin/env python3
"""Writes the face's layouts: build/files/layout/face_0 … face_5 (face_N has N status icons), and
art/frames.json, the frame images art/shapes.swift draws.

    python3 art/layouts.py      # from apps/ataglance

Two designs, each built as its own watch app (VARIANTS): pills at 12 o'clock for the date and UTC hour,
then the flight category and best runway with crosswind, either joined in one pill
("joined", the default) or as two pills ("split"); the next event in a two-line card at 6 o'clock and the
status icons under it. The middle stays clear for the hands.

Screen: 240×240, hands pivot at the centre (hub radius ~12). Rules learned on hardware (`hrtool check`
enforces the first two):
- node ids stay small: a layout using id 39 or more drew nothing at all, so `renumber` numbers from 0
- text needs "color": 3 (none is black and invisible; 2 is barely visible)
- text goes in a container with relative placement; cross_alignment 1 centres it horizontally
"""
import json
import os

HERE = os.path.dirname(__file__)
LAYOUT_DIR = os.path.join(HERE, '..', 'build', 'files', 'layout')

PILL_H, PILL_GAP, PILL_PPEM = 24, 6, 13 # 24 high: 5 px above and below 13-ppem text
ROW1, ROW2 = 32, 62                      # pill rows' tops; row 2 ends at 86, well clear of the hub
# Row 1: two equal pills, so the gap between them sits on the 12–6 line; the joined pill under them spans
# both, so the top of the face shares one left and one right edge.
ROW1_PILLS = [("icPillDate_3", "date", 72), ("icPillUTC_3", "utc", 72)]
WX_W = 72 * 2 + PILL_GAP                 # the joined flight pill spans row 1
TEXT_PAD = 9                             # text to the pill's rounded ends (≥ the corner radius, 12, less
                                         # the round end's own inset at mid-height)
# The split design's second row: (frame, key, width), the widths fitting "MVFR" and "16R X5G7" with room
# to spare (the watch's font runs wider than the emulator's).
SPLIT_PILLS = [("#f_cat", "cat2", 56), ("#f_xw", "xw2", 78)]
CARD = (34, 150, 172, 44)                # left, top, width, height: below the hub, inside the dial
ICON_W, ICON_GAP, ICON_TOP = 20, 6, 206

# Each design is its own watch app (own identifier and layouts, same app.js), so one face never carries
# another's layouts: name → (identifier, display name). See art/README.md and `make variants`.
VARIANTS = {"joined": ("ataGlance", "At a Glance"), "split": ("ataGlanceSplit", "At a Glance Split")}

# The watch keeps an image by its name across reinstalls (2026-12-14: resized frames kept drawing at their
# old size), so a frame whose size or look changes gets a new name: bump the _N suffix here and in app.js
# (_3: 24 px pills; _4: the flight pill without its divider).
# Frame images: name → (width, height, corner radius). Frames that can be hidden have a
# blank (transparent) twin of the same size that app.js names instead.
FRAMES = {"icPillDate_3": (72, PILL_H, PILL_H // 2), "icPillUTC_3": (72, PILL_H, PILL_H // 2),
          "icPillWx_4": (WX_W, PILL_H, PILL_H // 2),
          "icPillCat_3": (56, PILL_H, PILL_H // 2), "icPillXw_3": (78, PILL_H, PILL_H // 2),
          "icCard_3": (CARD[2], CARD[3], 9)}
BLANKS = {"icPillWx0_4": (WX_W, PILL_H), "icPillCat0_3": (56, PILL_H), "icPillXw0_3": (78, PILL_H),
          "icCard0_3": (CARD[2], CARD[3])}


def node(i, kind, parent=0, **extra):
    n = {"id": i, "type": kind, "visible": True, "inversion": False}
    if parent is not None:
        n["parent_id"] = parent
    n.update(extra)
    return n


def container(i, left, top, width, height, parent=0, main=0, cross=1):
    """cross: 0 left, 1 centre, 2 right (how its texts sit across it)."""
    return node(i, "container", parent, direction=1, main_alignment=main, cross_alignment=cross,
                dimension={"type": "rigid", "width": width, "height": height},
                placement={"type": "absolute", "left": left, "top": top})


def text(i, parent, value, ppem):
    return node(i, "text", parent, text=value, ppem=ppem, ascent=ppem + 1, color=3, placement={"type": "relative"})


def image(i, name, left, top, width, height):
    return node(i, "image", image_name=name, draw_mode=1, dimension={"type": "rigid", "width": width, "height": height},
                placement={"type": "absolute", "left": left, "top": top})


def pill_row(ids, pills, top):
    """Frames first (drawn underneath), then one centred text container per pill."""
    width = sum(w for _, _, w in pills) + PILL_GAP * (len(pills) - 1)
    x, nodes = 120 - width // 2, []
    for frame, key, w in pills:
        img, c = next(ids), next(ids)
        nodes += [image(img, frame, x, top, w, PILL_H),
                  container(c, x, top, w, PILL_H, main=1), text(next(ids), c, "#" + key, PILL_PPEM)]
        x += w + PILL_GAP
    return nodes


def joined_pill(ids, top):
    """One pill, justified: the category at the left end, the runway at the right, and a centred line for a
    lone "-" or "NO DATA". (A divider between them, dot or line, looked worse on the e-ink than space.)"""
    left, inner = 120 - WX_W // 2 + TEXT_PAD, WX_W - 2 * TEXT_PAD
    img = next(ids)
    nodes = [image(img, "#f_wx", left - TEXT_PAD, top, WX_W, PILL_H)]
    for key, x, w, cross in [("cat", left, inner, 0), ("xw", left, inner, 2), ("wx_mid", left, inner, 1)]:
        c = next(ids)
        nodes += [container(c, x, top, w, PILL_H, main=1, cross=cross), text(next(ids), c, "#" + key, PILL_PPEM)]
    return nodes


def face(icon_count, variant="joined"):
    ids = iter(range(1, 100))
    nodes = [container(0, 0, 0, 240, 240, parent=None, main=1)]
    nodes += pill_row(ids, ROW1_PILLS, ROW1)
    nodes += joined_pill(ids, ROW2) if variant == "joined" else pill_row(ids, SPLIT_PILLS, ROW2)
    left, top, w, h = CARD
    img, c = next(ids), next(ids)
    nodes += [image(img, "#f_card", left, top, w, h), container(c, left, top, w, h, main=1),
              text(next(ids), c, "#when", 12), text(next(ids), c, "#title", 14)]
    x = 120 - (icon_count * (ICON_W + ICON_GAP) - ICON_GAP) // 2
    for k in range(icon_count):
        nodes.append(image(next(ids), "#ic%d" % k, x, ICON_TOP, ICON_W, ICON_W))
        x += ICON_W + ICON_GAP
    return renumber(nodes)


def renumber(nodes):
    """Ids 0, 1, 2… in order. Layouts with ids of 39 and up drew nothing at all on the watch (2026-12-14:
    every blank build had one, every working one stayed under 39), so ids stay small and contiguous."""
    ids = {n["id"]: i for i, n in enumerate(nodes)}
    out = []
    for n in nodes:
        n = dict(n, id=ids[n["id"]])
        if "parent_id" in n:
            n["parent_id"] = ids[n["parent_id"]]
        out.append(n)
    return out


if __name__ == '__main__':
    # python3 art/layouts.py [variant [layout dir]]: the default design into build/files/layout.
    import sys
    variant = sys.argv[1] if len(sys.argv) > 1 else "joined"
    out = sys.argv[2] if len(sys.argv) > 2 else LAYOUT_DIR
    for n in range(6):
        with open(os.path.join(out, 'face_%d' % n), 'w') as f:
            f.write(json.dumps(face(n, variant), separators=(',', ':')))
    frames = [{"name": k, "w": w, "h": h, "r": r} for k, (w, h, r) in FRAMES.items()]
    frames += [{"name": k, "w": w, "h": h, "r": 0, "blank": True} for k, (w, h) in BLANKS.items()]
    with open(os.path.join(HERE, 'frames.json'), 'w') as f:
        f.write(json.dumps(frames, indent=1) + '\n')
    print('wrote %s face_0 … face_5 and art/frames.json' % variant)
