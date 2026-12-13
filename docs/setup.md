# Setup reference

Run `bin/agent-android-setup` in the checkout. For the installation steps, see [Install with Pi](../README.md#install-with-pi).

## Requirements

Setup targets Omarchy on x86_64 Linux. The package suggestions use `pacman`. Setup does not run privileged commands.

| Requirement | What setup checks |
|---|---|
| Hardware acceleration | Your user can read and write `/dev/kvm`. This check does not boot the emulator. |
| Agent tools | Both `pi` and `agent-browser` are on `PATH`. Pi has created `~/.pi/agent`. Setup does not check the browser tool's version. |
| Command directory | `~/.local/bin` is on `PATH`. Setup does not edit shell startup files. |
| Arch packages | Setup checks commands supplied by `curl`, `unzip`, `coreutils`, `util-linux`, `jq`, `python`, `gawk`, and `scrcpy`. |

Setup requires `scrcpy` even if you plan to run without a window. You do not need to install `adb` separately. The script runs under Bash. It needs a filesystem that supports Linux's `RENAME_NOREPLACE` flag to install new tools and devices.

## Commands

| Argument | Effect |
|---|---|
| `check` or no argument | Reports the current state without making changes. |
| `apply` | Installs missing components and creates links. It can complete independent steps even if another step needs your input. A lock at `~/.local/state/agent-android/setup.lock` prevents simultaneous runs of `apply`. |
| `accept-license` | Shows the SDK terms link in a terminal. Only the owner can type `accept` to record consent in `~/Android/Sdk/licenses/android-sdk-license`. |
| `help`, `-h`, or `--help` | Prints usage and paths. |

Setup runs the Android CLI with `--no-metrics`. Google can still receive an installation identifier during update checks. The installer requires `AGENT_ANDROID_ALLOW_GOOGLE_UPDATE_ID=1` for the step that installs missing SDK packages. This permission is separate from the SDK license.

## Reports

Each row has a status, an item, and details. The **Next** section lists actions.

| Status | Meaning |
|---|---|
| `ok`, `done` | The item was ready or this run completed it. |
| `todo`, `wait` | The item needs `apply` or depends on an earlier step. |
| `user`, `fail` | A person must act or the step failed. |
| `note`, `warn` | Information that does not block setup. |

For `check` and `apply`, exit code `0` means the host checks passed. It does not confirm that Android boots or Brave works. Code `1` means failure, `2` means invalid arguments, `3` means `check` found work for `apply`, and `4` means a person must act.

## Files and paths

You do not need an existing `~/Android` directory. Setup creates the directories it needs.

| Path | Contents |
|---|---|
| `~/Android/Sdk` | Android command-line tools, emulator, platform tools, and Android 15 Google Play system image for x86_64. Downloads take several GB. |
| `~/.android/avd/daily.ini` | Registration for the Android virtual device named `daily`. |
| `~/.android/avd/daily.avd` | Device configuration and, after boot, device data. |
| `~/.local/bin/adb` | Link to the SDK's `adb` if setup cannot find `adb` on `PATH`. |
| `~/.local/bin/agent-android` | Link to `bin/agent-android` in the checkout. |
| `~/.pi/agent/skills/agent-android` | Link to `skills/agent-android` in the checkout. |

The default profile has 4 virtual CPUs, 3072 MB of RAM, a 16 GB data partition, and a 1080 × 2400 display at 420 dpi and 60 Hz. The emulator uses hardware graphics and skips snapshots, audio, and the boot animation. These are device settings, not minimum host requirements. Setup does not copy accounts, wallets, or app data. It does not remove system apps.

Setup reports conflicting links and incompatible `daily` configurations instead of replacing them. It also reports a conflict if these variables point elsewhere. None needs to be set.

| Variable | Expected directory |
|---|---|
| `ANDROID_SDK_ROOT`, `ANDROID_HOME` | `~/Android/Sdk` |
| `ANDROID_AVD_HOME` | `~/.android/avd` |
| `ANDROID_EMULATOR_HOME` | `~/.android` |
| `ANDROID_SDK_HOME`, `ANDROID_PREFS_ROOT` | Your home directory |

Setup sets `ANDROID_USER_HOME` to `~/.android` for the Android CLI it runs. It does not change your shell environment.
