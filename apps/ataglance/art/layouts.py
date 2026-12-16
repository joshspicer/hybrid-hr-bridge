#!/usr/bin/env python3
"""The face's layouts and frame images. Run by art/build.sh (`make art`):

    python3 art/layouts.py <variant> <layout dir>   face_0 … face_5 (face_N has N status icons)
    python3 art/layouts.py --frames                 art/frames.json, every frame for art/shapes.swift
    python3 art/layouts.py --calibrate <layout dir>  the calibration face (art/calibrate.sh)

Designs (VARIANTS), each built as its own watch app from the same app.js: pills at 12 o'clock for the
date and UTC hour, then the flight category and best runway, joined in one pill or split in two; the next
event in a card at 6 o'clock; the status icons under it. The middle stays clear for the hands.

Screen: 240×240, hands pivot at the centre (hub radius ~12). Learned on hardware (fw VA0.0.3.0r.v21):
- node ids stay small: a layout using id 39 or more drew nothing (`hrtool check` enforces it)
- text needs "color": 3 (none is black and invisible; 2 is barely visible)
- text goes in a container with relative placement; cross_alignment 0/1/2 = left/centre/right
- the watch keeps an image by its name across reinstalls, so frames are named by kind and size
  ("pill72x24"): a new size is a new name. Change a frame's look without its size? Rename the kind.
"""
import json
import os
import sys

HERE = os.path.dirname(__file__)

VARIANTS = {"joined": ("ataGlance", "At a Glance")}  # one design now (Split, 2026-12, was dropped)

PILL_H, GAP, PPEM, PAD = 24, 6, 13, 9    # PAD: text to a pill's rounded end
TEXT_DY = -3                             # moves all text down (px), from the calibration face
ROW1, ROW2 = 32, 62                      # rows end at 56 and 86, clear of the hub
DATE_W = 72                              # two equal pills, so their gap sits on the 12–6 line
WX_W = 2 * DATE_W + GAP                  # the joined pill spans row 1
LINE_PAD = 6                             # the joined pill's one line, to its ends
# Local weather beside the hub, in the band between the airport row and the card: rain on the left
# ("RAIN 14:15"), the temperature on the right. (left, width); both centred on the hub's height.
# Their centres mirror each other across the hub (58 and 182): the narrower temperature pill sat closer
# to the hub when both had the same gap (photo, 2026-12-16).
RAIN_PILL, HUB_ROW = (16, 84), 108
TEMP_PILL = (240 - (RAIN_PILL[0] + RAIN_PILL[1] // 2) - 28, 56)
CARD = (34, 150, 172, 44)                # left, top, width, height
ICON, ICON_GAP, ICON_TOP = 20, 6, 206

# Frames app.js can hide: info key → (kind, width, height). Hidden means the same-size "blank" image.
# app.js names these too (`frames`); keep the two in step.
HIDEABLE = {"f_wx": ("pill", WX_W, PILL_H), "f_rain": ("pill", RAIN_PILL[1], PILL_H),
            "f_temp": ("pill", TEMP_PILL[1], PILL_H), "f_card": ("card", CARD[2], CARD[3])}
RADIUS = {"pill": PILL_H // 2, "card": 9}


def frame(kind, w, h):
    return "%s%dx%d" % (kind, w, h)


def box(left, top, w, h):
    return {"dimension": {"type": "rigid", "width": w, "height": h}, "placement": {"type": "absolute", "left": left, "top": top}}


class Face:
    """Collects nodes, numbered 0, 1, 2… in order (frames before the text drawn on them)."""
    def __init__(self):
        self.nodes = []
        self.add("container", parent_id=None, direction=1, main_alignment=1, cross_alignment=1, **box(0, 0, 240, 240))

    def add(self, kind, parent_id=0, **extra):
        n = {"id": len(self.nodes), "type": kind, "visible": True, "inversion": False}
        if parent_id is not None:
            n["parent_id"] = parent_id
        n.update(extra)
        self.nodes.append(n)
        return n["id"]

    def image(self, name, left, top, w, h):
        self.add("image", image_name=name, draw_mode=1, **box(left, top, w, h))

    def texts(self, left, top, w, h, keys, cross=1, dy=None):
        top += TEXT_DY if dy is None else dy
        c = self.add("container", direction=1, main_alignment=1, cross_alignment=cross, **box(left, top, w, h))
        for key, ppem in keys:
            self.add("text", parent_id=c, text="#" + key, ppem=ppem, ascent=ppem + 1, color=3, placement={"type": "relative"})

    def pills(self, pills, top, frame_of):
        """A centred row of pills: [(text key, width)]; frame_of(key, width) names each frame."""
        x = 120 - (sum(w for _, w in pills) + GAP * (len(pills) - 1)) // 2
        for key, w in pills:
            self.image(frame_of(key, w), x, top, w, PILL_H)
            self.texts(x, top, w, PILL_H, [(key, PPEM)])
            x += w + GAP


def face(icon_count, variant):
    f = Face()
    f.pills([("date", DATE_W), ("utc", DATE_W)], ROW1, lambda key, w: frame("pill", w, PILL_H))
    # One centred line, "VFR · BKN045 · 27008"; app.js wx_line picks what fits. The text is ~10 px tall,
    # so it can come nearer the rounded ends than PAD: LINE_PAD gives it 138 px.
    left = 120 - WX_W // 2
    f.image("#f_wx", left, ROW2, WX_W, PILL_H)
    f.texts(left + LINE_PAD, ROW2, WX_W - 2 * LINE_PAD, PILL_H, [("wx_line", PPEM)])
    for key, (left, w) in [("rain", RAIN_PILL), ("temp", TEMP_PILL)]:
        f.image("#f_" + key, left, HUB_ROW, w, PILL_H)
        f.texts(left + LINE_PAD, HUB_ROW, w - 2 * LINE_PAD, PILL_H, [(key, PPEM)])
    left, top, w, h = CARD
    f.image("#f_card", left, top, w, h)
    f.texts(left, top, w, h, [("when", 12), ("title", 14)])
    x = 120 - (icon_count * (ICON + ICON_GAP) - ICON_GAP) // 2
    for k in range(icon_count):
        f.image("#ic%d" % k, x + k * (ICON + ICON_GAP), ICON_TOP, ICON, ICON)
    return f.nodes


# The calibration face: date-size pills in two columns, each with its text moved down by a labelled
# number of pixels (text keys c0…c9 = "-2 WED" …). Pick the one that looks centred and set TEXT_DY to
# it plus the current TEXT_DY. Rows skip the band the hands are parked in (both at 3 o'clock).
CAL_ROWS, CAL_SHIFTS = (26, 56, 86, 136, 166), (-4, -3, -2, -1, 0, 1, 2, 3, 4, 5)


def calibration():
    f = Face()
    k = 0
    for top in CAL_ROWS:
        for left in (120 - GAP // 2 - DATE_W, 120 + GAP // 2):
            f.image(frame("pill", DATE_W, PILL_H), left, top, DATE_W, PILL_H)
            f.texts(left, top, DATE_W, PILL_H, [("c%d" % k, PPEM)], dy=TEXT_DY + CAL_SHIFTS[k])
            k += 1
    return f.nodes


def frames():
    """Every frame image: the date/UTC pill, the hideable frames and their blanks."""
    out = {frame("pill", DATE_W, PILL_H): ("pill", DATE_W, PILL_H)}
    for kind, w, h in HIDEABLE.values():
        out[frame(kind, w, h)] = (kind, w, h)
        out[frame("blank", w, h)] = ("blank", w, h)
    return [{"name": name, "w": w, "h": h, "r": RADIUS.get(kind, 0), "blank": kind == "blank"}
            for name, (kind, w, h) in sorted(out.items())]


if __name__ == '__main__':
    if sys.argv[1:] == ["--frames"]:
        with open(os.path.join(HERE, 'frames.json'), 'w') as f:
            f.write(json.dumps(frames(), indent=1) + '\n')
    elif sys.argv[1] == "--calibrate":
        with open(os.path.join(sys.argv[2], 'face_0'), 'w') as f:
            f.write(json.dumps(calibration(), separators=(',', ':')))
    else:
        variant, out = sys.argv[1], sys.argv[2]
        for n in range(6):
            with open(os.path.join(out, 'face_%d' % n), 'w') as f:
                f.write(json.dumps(face(n, variant), separators=(',', ':')))
