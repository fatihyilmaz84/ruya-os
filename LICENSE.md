# Licensing

RuyaOS is free and open source software.

| Part | Licence | Why |
|---|---|---|
| `shell/` (compositor + UI) | GPL-3.0-or-later | Links Qt Wayland Compositor (GPLv3) per ADR-002 option A |
| `services/` (Rust) | MIT OR Apache-2.0 | Rust ecosystem convention; usable as libraries elsewhere |
| `image/`, `scripts/`, `tests/` | GPL-3.0-or-later | Same as the shell |
| `image/flatpak/runtime/files/etc/` (three settings files of the app runtime) | MIT | From Fedora's package `flatpak-runtime-config`; origin in the `README` beside them; full text in `LICENSES/MIT.txt` |
| `docs/` | CC-BY-4.0 | Documentation |
| `image/rootfs/usr/share/ruyaos/looks/avatars/` (the avatar pictures) and `image/avatars/` (their drawings and SVG) | CC BY-SA 4.0 (`image/avatars/make.js`, the script, is GPL-3.0-or-later like `image/`) | Made for the project; who uses them credits the RuyaOS project and keeps the licence (owner, 2026-12-29); see `LICENSE-Avatars.txt` beside the pictures (installed to `share/licenses/ruyaos`); full text in `LICENSES/CC-BY-SA-4.0.txt` |
| `shell/assets/wallpapers/` (bundled pictures) | CC0 1.0 | Made for the project by `scripts/make-wallpapers.py`, no third-party material; see `shell/assets/wallpapers/LICENSE-Wallpapers.txt` (installed to `share/licenses/ruyaos`); full text in `LICENSES/CC0-1.0.txt` |

Full texts are in [`LICENSES/`](LICENSES/). The CC-BY-4.0 text is available at https://creativecommons.org/licenses/by/4.0/legalcode.

The built OS image also contains third-party software under its own licences, including non-free redistributable components from RPM Fusion: the NVIDIA driver and patent-encumbered codecs (ADR-009). Each image ships an SBOM listing them.
