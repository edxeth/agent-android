# Changelog

## [Unreleased]

## [0.1.0] - 2026-12-13

### New Features

- **Pi-guided setup on Omarchy**: Pi helps you install the Android SDK, create an Android 15 emulator, and set up Brave on x86_64 Omarchy. See [Install with Pi](README.md#install-with-pi).
- **Test local web apps on Android**: Agents can use an emulator or a connected phone. Each agent gets its own browser tab and takes turns using the screen. See [Browser commands](docs/commands.md#browser-commands).

### Added

- Added `bin/agent-android-setup check` to report missing tools and conflicting paths. Run `bin/agent-android-setup apply` to install missing components or resume setup.
- Added automatic port forwarding for local web apps. Open `http://localhost:5173` on Android to reach a development server on the same port on your computer.
- Added `agent-android emulator window` to watch a headless emulator without restarting it. Closing the mirror leaves the emulator running.
- Added wireless phone pairing and mirroring with `scrcpy`. The Pi skill defaults to the emulator and uses `--phone` only when you request the connected phone.

### Changed

- The emulator now uses the host graphics drivers instead of forcing the Radeon driver on every machine. It keeps the Radeon workaround on systems with both AMD and NVIDIA graphics when the driver is available.

### Fixed

- Fixed a snapshot warning that flashed during shutdown. `agent-android emulator stop` now asks Android to power off before it tries a forced stop.
- Fixed premature shutdown reports that could prevent an immediate restart. The command waits for the emulator process to exit and rechecks the device before forcing a stop.
