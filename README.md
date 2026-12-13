# agent-android

`agent-android` is one Bash script that runs Android for people and agents on this computer: the `daily` emulator and the owner's phone. It boots, shows and stops the emulator, mirrors the phone with scrcpy, and lets agents check web pages in the Android browser in turns. `agent-android help owner` lists the commands; `agent-android help` is the guide for agents.

The Android SDK, the virtual phone and its apps are described in `~/Android/README.md`.

## Layout

| Path | Contents |
|---|---|
| `bin/agent-android` | The script. `~/.local/bin/agent-android` is a link to it. |
| `tests/` | Three test suites with fake `adb`, `agent-browser` and `curl`. |
| `skills/agent-android/SKILL.md` | The Pi skill that sends agents to `agent-android help`. `~/.pi/agent/skills/agent-android` is a link to its folder. |

## Install with Pi on Omarchy (x86_64)

Keep this checkout in place: setup links the command and Pi skill here. With Pi and `agent-browser` installed, open Pi in the checkout and ask:

> Set up agent-android for web testing. Follow README.md and finish with a screenshot of a local test page. Ask me only when you need permission or a decision.

### Instructions for the agent

1. Run `bin/agent-android-setup check` (read-only), then `bin/agent-android-setup apply` for routine steps. Rerun after each blocker. Never run setup as root. Ask before privileged changes. Leave conflicting files and existing virtual phones alone.
2. Follow the report’s **Next** steps. Only the owner may accept the SDK license. Separately, ask before allowing the Android CLI to send an installation identifier to Google for update checks. Use the command in the report only with permission. The SDK and image download several GB into `~/Android/Sdk`.
3. Exit 0 means the host is ready, not that web automation works. Exit 3 means apply is needed, 4 needs a person, 1 means failure and 2 means invalid arguments. On a fresh setup, run `agent-android help`, then follow the browser and local page checks in the report. Leave Brave’s privacy choices to the owner. Do not update an existing browser merely to verify setup.
4. Report the observed title and screenshot path, or the exact blocker. Stop the temporary server and close the test tab even on failure. Leave the emulator running unless asked to stop it.

The emulator uses Android 15 (Google Play, x86_64), 4 virtual CPUs, 3072 MB RAM and a 1080 × 2400 display at 420 dpi. It uses hardware graphics and skips snapshots, audio and the boot animation. These are the original laptop’s settings, not measured minimums. Setup does not copy accounts, wallets or app data, or remove system apps.

## Tests

Run all four after a change. They use fake tools and a temporary home, so they touch no device. Each tests `bin/agent-android` in this repository; `AGENT_ANDROID_SCRIPT=PATH` tests another copy.

- `bash tests/test-agent-android-setup.bash`: setup, consent gates and reruns. Requires `zip` and `unzip`.
- `bash tests/test-agent-android.bash`: phone and emulator flows. Name test functions as arguments to run only those.
- `bash tests/host-tests.sh`: lock, turns, unlock, the agent commands and the agent guide.
- `uv run tests/property-tests.py`: generated inputs for addresses, the command filter, tab ownership and emulator stop; about 4 to 5 minutes. `--selftest` proves that each rule can fail. `uv` fetches the Hypothesis library into its own cache; nothing is installed into the system Python.
