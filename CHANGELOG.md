# Changelog

## [Unreleased]

## [0.2.0] - 2027-01-01

### Added

- Added `agent-android emulator restart-browser` for a browser that refuses new tabs. It closes the caller's own tabs first and refuses while another agent has a tab open ([#2](https://github.com/edxeth/agent-android/issues/2)).

### Fixed

- Fixed the advice for "Could not create a Tab", which always asked to close a second browser window. It now counts the browser's windows and names a restart when only one is open ([#2](https://github.com/edxeth/agent-android/issues/2)).
- Fixed `agent-android help`, which did not mention video recording. It now shows `record start` and `record stop` and says to keep a recording inside one turn ([#1](https://github.com/edxeth/agent-android/issues/1)).
- Fixed a wait of up to several minutes for the browser's DevTools after the emulator crashed. The wait now ends as soon as ADB no longer lists the emulator and names the emulator log.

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
