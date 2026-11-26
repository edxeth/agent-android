# agent-android

`agent-android` is one Bash script that runs Android for people and agents on this computer: the `daily` emulator and the owner's phone. It boots, shows and stops the emulator, mirrors the phone with scrcpy, and lets agents check web pages in the Android browser in turns. `agent-android help owner` lists the commands; `agent-android help` is the guide for agents.

The Android SDK, the virtual phone and its apps are described in `~/Android/README.md`.

## Layout

| Path | Contents |
|---|---|
| `bin/agent-android` | The script. `~/.local/bin/agent-android` is a link to it. |
| `tests/` | Three test suites with fake `adb`, `agent-browser` and `curl`. |
| `skills/agent-android/SKILL.md` | The Pi skill that sends agents to `agent-android help`. `~/.pi/agent/skills/agent-android` is a link to its folder. |

## Install

```
ln -s ~/projects/agent-android/bin/agent-android ~/.local/bin/agent-android
ln -s ~/projects/agent-android/skills/agent-android ~/.pi/agent/skills/agent-android
```

## Tests

Run all three after a change. They use fake tools and a temporary home, so they touch no device. Each tests `bin/agent-android` in this repository; `AGENT_ANDROID_SCRIPT=PATH` tests another copy.

- `bash tests/test-agent-android.bash`: phone and emulator flows. Name test functions as arguments to run only those.
- `bash tests/host-tests.sh`: lock, turns, unlock, the agent commands and the agent guide.
- `uv run tests/property-tests.py`: generated inputs for addresses, the command filter, tab ownership and emulator stop; about 4 to 5 minutes. `--selftest` proves that each rule can fail. `uv` fetches the Hypothesis library into its own cache; nothing is installed into the system Python.
