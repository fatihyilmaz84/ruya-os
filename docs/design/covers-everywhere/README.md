# RuyaOS Covers Everywhere (RUY-2081): the pictures on the boards

The canvas (https://claude.ai/artifact/VhK5jxr2Npt1Bmf6XxX8dy) draws every grid and row of items on 2:3 covers and
compares three ways to draw an app that has no 2:3 picture. The numbers are in `docs/specs/04-design-system.md`
section 5.13, not here.

The apps and games on the boards are **made up**, and their icons (`art/i-*.svg`) and wide pictures (`art/w-*.svg`)
are stand-ins drawn for these boards. The one real app is ROM Manager, with its own cover (`art/rm-cover.webp`, a
smaller copy of `../rom-manager-art/cover.webp`). `Main.dc.html` names the uploaded copies (`/_blob/<id>`), in the
order of the class names `i-<name>`, `w-<name>` and `rm-cover`. Pictures of real Store apps belong to their makers:
when they are added, they are uploaded to the canvas only and never put in git, as in `../cover-card/`.
