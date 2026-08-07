# Volfied for MiSTer FPGA

An FPGA implementation of Taito's **Volfied** (1989), built on the Taito
C-Chip arcade core — the same 68000 + Z80 + C-Chip platform as the Rainbow
Islands release.

Claim territory by drawing lines across enemy space. Cut off 80% of the
screen to advance, and try not to get your tail clipped.

> **Beta.** The core boots, plays and sounds correct. See
> [Known Issues](#known-issues) before you file a bug.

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
2. Copy the `.rbf` into `/_Arcade/cores/`.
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

- **Minor sprite flicker** in busy scenes. Traced to the sprite renderer's
  per-line time budget: the OAM scan is cut off at end-of-line before it
  reaches the last entries. Fix in progress.
- **Direct Video on CRTs is not supported yet.** Analog output via the I/O
  board works as standard. Under active investigation.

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
