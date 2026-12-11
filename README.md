# PvZ QoL Mod

A lightweight quality-of-life companion for **Plants vs. Zombies: Game of the
Year Edition (Steam)** on Windows.

It speeds up the whole game, selects seed packets from the keyboard, finds the
shovel automatically, and collects sun and coins without moving the physical
mouse cursor.

Created by [Nicolas Risso](https://github.com/NicolasRisso).

## Features

- **Game-speed control** — four editable decimal speed presets (`0.01x`–`100x`, default `1x`, `2x`, `3x`, `5x`).
- **Measured speed** — reads PvZ's own update counter to show the effective rate.
- **Keyboard seed & Zen Garden selection** — number keys select seed slots 1–10 in levels and tools 1–9 in Zen Garden.
- **Automatic shovel position** — reads the active SeedBank slot count from memory.
- **Automatic collection** — collects sun, silver/gold coins, and diamonds.
- **Safe hand detection** — collection pauses while a plant, shovel, or tool is held.
- **Cursor-safe input** — posts clicks to PvZ without moving the physical cursor.
- **System tray hide** — `Alt+H` hides the panel to the Windows notification area while keeping all hotkeys and automation active.
- **Automatic reconnect** — survives game restarts and loading transitions.

## Requirements

- Windows 10 or Windows 11
- Plants vs. Zombies GOTY on Steam, version **1.2.0.1096**
- A legally purchased copy of the game

Other releases, localized executables, GOG builds, and modified game binaries
may have different memory layouts. The tool verifies the supported build and
refuses to write when its fingerprint does not match.

## Download and run

1. Download `pvz-qol-mod.exe` from the
   [latest release](https://github.com/NicolasRisso/PvZ-QoL-Mod/releases/latest).
2. Start Plants vs. Zombies through Steam and enter the game normally.
3. Run `pvz-qol-mod.exe`. The panel connects to the real game process automatically.
4. Return focus to PvZ and use the hotkeys below.

No installation is required. The Roboto UI font and all runtime dependencies are
embedded in the executable.

Closing the panel restores the game to 1x speed.

## Controls

| Input | Action |
|---|---|
| `Q` / `W` / `E` / `R` | Select speed presets 1–4 directly (default `1x`, `2x`, `3x`, `5x`) |
| `Alt` | Cycle forward through the 4 speed presets |
| `Shift+Alt` | Cycle backward through the 4 speed presets |
| `1`–`9` | Select seed slots 1–9 (or Zen Garden tools 1–9 left-to-right) |
| `0` | Select seed slot 10 |
| `X` | Select the shovel (disabled in Zen Garden) |
| `A` | Toggle automatic sun/coin collection |
| `Alt+H` | Hide or restore the panel to the Windows system tray (works globally) |

Gameplay hotkeys act only while the PvZ window is focused. Clean `Alt` and
`Shift+Alt` taps change speed; `Alt+Tab` and `Alt+H` are ignored by the speed
cycler.

All four speed presets and the auto-collect toggle can also be clicked in the
panel. Each preset has an editable decimal box directly underneath it accepting
values from `0.01` to `100` (press `Enter` or click outside to apply, or `Esc`
to cancel an edit). Values outside `0.01`–`100` restore the previous speed.

Pressing `Alt+H` (or clicking **Hide to Tray**) hides the panel to the Windows
system tray / notification area while keeping hotkeys, speed control, and
auto-collect running in the background. Left-click the tray icon to restore the
window, or right-click it for **Show** and **Exit**.

## How it works

PvZ's Steam launcher starts a separate 32-bit `popcapgame1.exe` process containing
the actual game. PvZ QoL Mod is a normal 64-bit companion application that opens
that process through documented Windows APIs.

### Speed control

The PopCap SexyApp Framework stores a double-precision speed multiplier on the
main application object. The mod resolves and validates that object, then changes
only that multiplier. Animations, cooldowns, zombie movement, and sun production
therefore remain synchronized.

### Seed packets and shovel

Seed keys post `WM_MOUSEMOVE`, `WM_LBUTTONDOWN`, and `WM_LBUTTONUP` directly to
the PvZ window at the appropriate packet center. The game receives an ordinary
click, but Windows never moves the real cursor. Packet coordinates are computed
from each live `SeedPacket`'s `GameObject` bounds plus `SeedPacket::mOffsetX`
(`+0x30`), so both standard and sliding conveyor-belt packets are targeted
accurately.

The shovel position follows PvZ's `Board::GetSeedBankExtraWidth` layout: the mod
reads `SeedBank::mNumPackets` from the active Board and clicks `x = 492 + {0,
60, 76, 112, 153}` (clamped for 6–10 slots, `y = 42`), matching the compressed
card spacing used on 8–10 slot banks. Its position updates automatically as
adventure levels grant more slots or the player purchases slot upgrades.

In Zen Garden (`LawnApp::mGameMode == 43`), `1`–`9` click the nine garden tool
slots from left to right while playing and unpaused, and `X` is disabled.

### Automatic collection

Sun and money are entries in the same in-memory `DataArray<Coin>`. At 20 Hz the
mod validates the active Board, checks that the hand is empty, and clicks the
center of each live ordinary collectible. It ignores awards, presents, seed
packets, chocolate, and special tools.

Auto-collection stops when PvZ loses focus or when its CursorObject reports a
plant/tool in hand. A short input grace period also prevents queued collection
clicks from cancelling keyboard seed selection.

Detailed reverse-engineering notes and validated offsets are documented in
[`docs/FINDINGS.md`](docs/FINDINGS.md).

## Building from source

Install [Odin](https://odin-lang.org/docs/install/) and run this from the repository
root on Windows:

```powershell
odin check src -vet
odin build src -out:pvz-qol-mod.exe -o:speed -extra-linker-flags:"/FORCE:MULTIPLE"
```

Odin includes the raylib and raygui bindings used by the panel. Roboto is loaded
from `assets/Roboto.ttf` at compile time and embedded in the final executable.

`/FORCE:MULTIPLE` is required because raylib and User32 both export a symbol named
`CloseWindow`. See the explanatory comment in `src/main.odin`.

### Local pre-commit check

Enable the repository's local Git pre-commit hook to run strict Odin type/vet
checks and a full release build verification before every commit:

```powershell
git config core.hooksPath .githooks
```

You can also run the same verification script manually at any time:

```powershell
.\scripts\check.ps1
```

## Project layout

```text
assets/             Embedded Roboto font and its license
docs/FINDINGS.md    Reverse-engineering and calibration notes
.githooks/          Local Git pre-commit hook
scripts/check.ps1   Local strict Odin check and build verification script
src/game.odin       Process attachment and guarded memory access
src/offsets.odin    Supported-build addresses and field offsets
src/seedbank.odin   Window input, seed selection, and shovel logic
src/autocollect.odin
src/tray.odin       Windows system tray icon, menu, and global Alt+H hotkey
src/main.odin       Panel, hotkeys, and application loop
```

## Limitations

- Only Steam GOTY 1.2.0.1096 is currently supported.
- On conveyor-belt levels, packet click coordinates account for
  `SeedPacket::mOffsetX` (`+0x30`) so sliding packets can be selected by their
  current slot index, though slot order still shifts as packets are used or
  arrive.
- Very high speed multipliers can make PvZ unstable or difficult to control.
- This is intended for the original offline single-player game only.

## Antivirus notice

The mod reads/writes another process and synthesizes window input—the same behavior
used by game trainers. Some antivirus products may therefore classify it as a
HackTool or Riskware even when the executable is built from this source.

For verification, you can build directly from this source or compare a release's
SHA-256 checksum. The project never injects a DLL, patches the executable,
modifies game files, or sends gameplay data over a network.

## Legal

This repository contains no Plants vs. Zombies code or assets. It is an independent
fan-made project and is not affiliated with or endorsed by PopCap or Electronic Arts.

## License

PvZ QoL Mod is available under the [MIT License](LICENSE).

Roboto is distributed under the [SIL Open Font License](assets/OFL-Roboto.txt).
