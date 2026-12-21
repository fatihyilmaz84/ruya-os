# SPDX-License-Identifier: CC0-1.0
"""Draws package/art/icon.png (512x512, RGBA) and package/art/hero.png (1920x1080), with the
drawing code of ../hello-play-native/make-art.py and a different scene (a pixel board). Python
standard library only; the same bytes on every run.

    python3 make-art.py
"""
import importlib.util
import os
import sys

sys.dont_write_bytecode = True  # no __pycache__ in the other sample's folder
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("native_art", os.path.join(HERE, "..", "hello-play-native", "make-art.py"))
native = importlib.util.module_from_spec(spec)
spec.loader.exec_module(native)


def main():
    icon = [(256, 256, 150, (90, 200, 150)), (256, 256, 112, (200, 240, 220)), (340, 180, 34, (30, 60, 90))]
    native.write_png(os.path.join(HERE, "package", "art", "icon.png"), 512, 512, native.scene(512, 512, icon, True), True)
    # Hero: right two thirds, upper three quarters (the left third and the bottom strip stay calm).
    hero = [
        (1380, 430, 330, (90, 200, 150)),
        (1380, 430, 270, (200, 240, 220)),
        (960, 260, 64, (240, 200, 90)),
        (1740, 230, 44, (235, 240, 250)),
        (1200, 700, 36, (150, 190, 240)),
    ]
    native.write_png(os.path.join(HERE, "package", "art", "hero.png"), 1920, 1080, native.scene(1920, 1080, hero, False), False)


if __name__ == "__main__":
    main()
