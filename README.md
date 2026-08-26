# Volfied for MiSTer FPGA

An FPGA implementation of Taito's **Volfied** (1989), built on the Taito
C-Chip arcade core — the same 68000 + Z80 + C-Chip platform as the Rainbow
Islands release.

Claim territory by drawing lines across enemy space. Cut off 80% of the
screen to advance, and try not to get your tail clipped.

> **Beta.** The core boots, plays and sounds correct, and runs on both HDMI
> and analog/Direct Video output. See [Known Issues](#known-issues) before
> filing a bug — and please include the details listed at the bottom of
> [KNOWN_ISSUES.md](KNOWN_ISSUES.md), since several past reports turned out to
> depend on options that were not mentioned.

---

## Hardware Implemented

| Component | Role | Implementation |
|---|---|---|
| Motorola 68000 | Main CPU | `fx68k` — cycle-accurate, fully synchronous |
| Zilog Z80 | Sound CPU | `T80` |
| Yamaha YM2203 (OPN) | FM + SSG audio | `jt03` |
| Taito PC060HA | 68000 ↔ Z80 comms ("CIU") | Original implementation |
| Taito PC090OJ | Sprite hardware | Original implementation |
| Taito TC0030CMD | C-Chip protection MCU | `ika87ad` — real µPD78C11 execution |

### Notable details

**The C-Chip actually runs.** Volfied's protection MCU isn't simulated,
table-driven or patched around — the core executes the original µPD78C11
program, the same as the arcade board.

**No tilemap.** Volfied is unusual for a Taito board of this era: there is no
PC080SN tile layer at all. The entire playfield is a **512×512 bitmap** that
the 68000 draws into directly, using masked read-modify-write accesses gated
by a hardware mask register. That's what fills in your captured territory, and
the core implements that path natively rather than approximating it.

**Full sound handshake.** The PC060HA mailbox protocol is implemented in full,
including the boot-time command/echo self-test that the game refuses to start
without.

---

## Installation

Volfied needs **two** ROM zips, because the C-Chip MCU ROM lives in MAME's
shared C-Chip set:

1. Copy `volfied.zip` **and** `cchip.zip` into `/games/mame/` on your SD card.
2. Copy `Arcade-Volfied_YYYYMMDD.rbf` into `/_Arcade/cores/`.
3. Copy the `.mra` into `/_Arcade/`.
4. Load the game from the `.mra`.

The `.mra` assembles the main program, sound, sprite and C-Chip regions
automatically, and works with Merged, Non-Merged and Split MAME sets.

---

## Options

Standard MiSTer arcade OSD, plus:

- **DIP switches** — Difficulty, Lives, Bonus Life, Language, Cabinet, Demo
  Sounds, Service Mode, and a 32768 Lives cheat.
- **CRT Adjust** — lagless horizontal stretch, squeeze and positioning that
  won't drop sync or disturb the OSD.
- **Aspect ratio / refresh rate** — including a 60.00 Hz mode for CRTs whose
  vertical hold can't reach the PCB's native 59.83 Hz.

---

## Known Issues

See [KNOWN_ISSUES.md](KNOWN_ISSUES.md) for the full record, including what was
ruled out and why — several of the entries below were misdiagnosed at least
once, and the reasoning is kept so it is not repeated.

- **Sprite drop-out in very busy scenes.** The sprite renderer has a hard
  per-line cycle budget; when SDRAM is contended (the level-end score tally,
  or a boss death with many explosions) the gfx fetch slows and the lowest
  priority sprites do not fit. Substantially improved by removing the
  320-cycle line-buffer clear, which was 10% of every line — awaiting a
  further round of hardware testing to say how much remains.

### Resolved

- **Direct Video on a consumer CRT.** Fixed and hardware-verified on a Sony
  Trinitron, 13 Aug 2026. Needed three things together: a wider HSync pulse
  (4.05 → 4.95 µs), the front/back porch ratio corrected to NTSC convention,
  and a per-line reset of the fractional pixel-clock accumulator so its phase
  against HSync stops drifting.
- **High score save/load.** Now implemented against MAME's `hiscore.dat`
  window, with an OSD-selectable diagnostic panel (**HS Debug**) that reports
  each stage of the save/restore path.
- **Vertical line at the right edge**, and **glitching during the level-end
  score tally** — both root-caused and fixed.

---

## Credits

This core stands on a lot of other people's work.

- **Jorge Cwik (ijor)** — [fx68k](https://github.com/ijor/fx68k), the
  cycle-accurate 68000. © 2018.
- **José Tejada (jotego)** — [JT03](https://github.com/jotego/jt12) YM2203
  core, and `jttc0030cmd`, the C-Chip wrapper, from
  [JTCORES](https://github.com/jotego/jtcores). jotego's `rastan` core was
  also an invaluable reference for the C-Chip integration.
- **Raki** — the `IKA87AD` µPD78C11 core that makes real C-Chip execution
  possible.
- **Daniel Wallner** — the T80 Z80 core.
- **Sorgelig and the [MiSTer-devel](https://github.com/MiSTer-devel)
  community** — the MiSTer framework this is built on.
- **The MAME team** — indispensable as hardware documentation and as a
  ground-truth reference throughout development.

---

## Licence

The core's own source is released under the GNU General Public License v3.

Third-party components carry their own terms:

- **`jttc0030cmd.v`** (JTCORES, Andrea Bogazzi) — GPLv3.
- **`IKA87AD*.sv`** (© 2023, Raki) — distributed under a file titled
  *"Taito C-Chip Temporary License"*, the body of which is the **BSD
  2-Clause** licence verbatim. Permissive, and compatible with GPLv3. Its
  copyright notice is kept in `rtl/ika87ad/LICENSE` as clause 1 requires;
  please keep that file alongside the sources if you fork or mirror this
  repository.
- **fx68k** (Jorge Cwik) and **T80** (Daniel Wallner) — see the notices in
  their respective directories.

No ROM data is included in or distributed with this core.
