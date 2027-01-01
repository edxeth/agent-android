# Command reference

The [installer](setup.md) prepares the host. The commands below run through `agent-android` after setup.

## Browser commands

`agent-android help` prints the agent guide. `agent-android help owner` lists device commands. Both accept `-h` and `--help` in place of `help`.

`agent-android [--phone] COMMAND` uses Brave on the emulator by default. Only use `--phone` when the user requests the connected phone. It does not select a device by name.

| Command | Effect |
|---|---|
| `open URL` | Opens the agent's tab. `goto` and `navigate` are aliases. |
| `front` | Brings the agent's tab to the front. |
| `tab close` | Closes the current tab. Other `tab` operations are unavailable. |
| `close` | Ends this agent's sessions and closes its tabs on both targets, even with `--phone`. |

For HTTP and HTTPS URLs with an explicit port, `open` links the device port to the same port on the host. This applies to `localhost`, `127.0.0.1`, and `10.0.2.2`. It rewrites `10.0.2.2` to `localhost`. A conflicting link blocks the request. Opening a page also clears stale tabs and links left by agents that exited.

The following commands use `agent-browser` syntax. Run `agent-browser skills get core` for examples.

```text
click dblclick type fill press keyboard hover focus check uncheck select
drag upload download scroll scrollintoview wait screenshot pdf snapshot
eval back forward reload get is find mouse set network cookies storage
diff trace profiler record console errors highlight clipboard
```

The wrapper selects the session, debugging port, and tab. It requires `agent-browser` support for `--session`, `--cdp`, and `--pin-tab`. It rejects these flags from callers, along with `--session-name`, `--no-pin-tab`, `--restore`, `--profile`, `--provider`, `--auto-connect`, `--namespace`, and `--new-tab`.

## Screen access

`agent-android [--phone] turn [--wait S] [--max S] -- COMMAND` reserves the device screen for a command. Each device has its own lock. The turn sets `ANDROID_SERIAL` for `adb` and restores night mode and rotation afterward.

- `--wait` limits the lock wait to 0 through 999999 seconds. The default is 50.
- `--max` limits the command to 1 through 999999 seconds. The default is 120. It does not limit emulator boot time.

`open`, `screenshot`, `front`, `pdf`, and `record` take a turn automatically unless already in one. Related actions and direct device input can share an explicit turn. Keep `record start` and `record stop` inside one explicit turn: an automatic turn ends when `record start` returns, and another agent can then take the screen during the recording.

## Emulator

`agent-android emulator` defaults to `start`. The Android virtual device is `daily`, with ADB serial `emulator-5554`. Brave exposes its debugging connection on host port `9233` after first-run setup.

| Action after `emulator` | Effect |
|---|---|
| `start` | Opens the emulator or mirrors a running headless instance with `scrcpy`. Closing the native window shuts down Android. Closing the mirror does not. |
| `headless` | Starts the emulator without a window if it is off. |
| `window` | Shows the emulator or its mirror and returns. |
| `stop` | Refuses to stop during a turn. Requests Android shutdown first. Forced fallback with `emu kill` can lose unsaved data. |
| `update-browser` | Checks full Brave releases on GitHub and verifies the APK checksum before installation. A first install leaves Brave closed for the owner's privacy choices. |
| `restart-browser` | Stops Brave and starts it again, for a browser that refuses new tabs with one window open. Closes the caller's own tabs first. Exits `3` and restarts nothing while another agent has a tab open. |
| `unlock metamask` | Restarts MetaMask and uses the local test wallet's `PASSWORD=` entry. Setup provides neither the app nor the password. |

Startup, window display, and browser updates wait up to 120 seconds for the lock. Wallet unlock and browser restart wait up to 50 seconds. On systems with both AMD and NVIDIA graphics, the launcher selects the Radeon Vulkan driver if available. Otherwise it uses the host drivers. The Arch package for Radeon Vulkan is `vulkan-radeon`.

## Physical phone

With no arguments, `agent-android` asks which device to show in a terminal. Without a terminal, it starts phone mirroring. `agent-android menu` shows device actions. The menus can use `fzf`.

| Command | Effect |
|---|---|
| `pair [IP:PORT [CODE]]` | Uses Android's temporary wireless debugging pairing port. Prompts for missing values. |
| `connect [IP:PORT]` | Connects without mirroring. The first connection after setup or `forget` needs the address and port on the main wireless debugging screen. It saves the phone identity. |
| `start [IP:PORT]` | Connects and mirrors with `scrcpy`. Audio stays on the phone. `auto` is an alias for `start`. |
| `status` | Shows addresses, ADB state, and port forwards. The output can identify your phone. |
| `forget` | Deletes the saved phone configuration. It does not remove Android's pairing. |

Instead of an address, `start` and `connect` accept `--local` or `--tailscale`. Either flag also works without `start`. Default discovery can use the saved address, local multicast DNS, or Tailscale. Tailscale needs the saved debugging port. After a port change, reconnect locally or supply the new address.

Both connection commands can launch the phone browser and forward its debugging connection to port `9223`. The script calls the browser Titanium and expects package `io.github.jqssun.helium`. Setup does not install it. Phone mirroring can use Hyprland's `hyprctl` to send the screen-off shortcut to `scrcpy`. The reconnect loop allows 12 retries with a 3-second delay.

## Paths and environment

| Setting | Use |
|---|---|
| `ANDROID_SDK_ROOT`, `ANDROID_HOME` | The runtime searches these SDK locations in order before `~/Android/Sdk`. The installer has [stricter path checks](setup.md#files-and-paths). |
| `XDG_CONFIG_HOME` | The phone configuration is `agent-android/config` under this directory. The default base is `~/.config`. |
| `XDG_STATE_HOME` | The logs are `agent-android/emulator.log` and `agent-android/mirror.log`. The default base is `~/.local/state`. Locks, turn state, and tab records always use `~/.local/state/agent-android`. |
| `XDG_DATA_HOME` | The emulator wallet file is `android-wallets/emulator-test-wallets.txt` under this directory. The default base is `~/.local/share`. |
| `AGENT_ANDROID_AGENT`, `PI_SESSION_ID` | Session naming uses the first nonempty value, then falls back to process identity. |
| `AGENT_ANDROID_AGENT_COMMANDS` | Space-separated process names for agent detection. |
| `AGENT_ANDROID_DRM_DIR`, `AGENT_ANDROID_VULKAN_ICD_DIR` | Test overrides for graphics device and driver discovery. |
| `SCRCPY_ICON_DIR` | Icon directory passed to `scrcpy`. |
| `TMPDIR` | Temporary files for turns and browser downloads. Defaults to `/tmp`. |

## Exit codes

Runtime codes depend on the command. They differ from [setup codes](setup.md#reports).

| Code | Common meaning |
|---|---|
| `0` | The command succeeded. Emulator startup alone does not confirm browser access. |
| `1` | An operation failed. |
| `2` | Invalid arguments or exhausted phone reconnection attempts. |
| `3` | A busy device or a phone configuration failure. |
| `4` | No tab for this agent on the requested target, or the first phone connection needs an explicit address. |

A turn can also return the status of the command it runs.
