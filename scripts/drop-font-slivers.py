#!/usr/bin/env python3
"""Drops the slivers that merging overlaps leaves behind in an icon cut (RUY-1882).

Called by scripts/subset-icons.sh for each static cut:

    python drop-font-slivers.py <font in> <font out>

skia-pathops works in rounded coordinates, so where a curve met a straight edge it can leave a closed
contour that runs along the edge and back: up to about 40 square units in an em of 960 x 960, where the
smallest real contour of our icons has about 1800. Such a contour draws nothing one can see, but it may
overlap the shape beside it, which scripts/check-font-coverage.py refuses (the two fill rules differ
there).
"""
import sys

from fontTools.pens.areaPen import AreaPen
from fontTools.pens.recordingPen import DecomposingRecordingPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import TTFont

SLIVER_AREA = 100   # square font units


def contours_of(glyph_set, name):
    """The glyph's contours, each a list of pen calls."""
    pen = DecomposingRecordingPen(glyph_set)
    glyph_set[name].draw(pen)
    contours, current = [], []
    for call in pen.value:
        current.append(call)
        if call[0] in ("closePath", "endPath"):
            contours.append(current)
            current = []
    return contours


def replay(contour, pen):
    for operator, operands in contour:
        getattr(pen, operator)(*operands)


def area(contour):
    pen = AreaPen()
    replay(contour, pen)
    return abs(pen.value)


def main(src, dst):
    font = TTFont(src)
    glyph_set, glyf = font.getGlyphSet(), font["glyf"]
    for name in font.getGlyphOrder():
        contours = contours_of(glyph_set, name)
        kept = [c for c in contours if area(c) >= SLIVER_AREA]
        if len(kept) == len(contours):
            continue
        pen = TTGlyphPen(None)
        for contour in kept:
            replay(contour, pen)
        glyf[name] = pen.glyph()
        print("%s: dropped %d sliver(s)" % (name, len(contours) - len(kept)))
    font.save(dst)


main(*sys.argv[1:3])
