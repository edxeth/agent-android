# agent-android

Use Pi and `agent-browser` to test web apps in Brave on an Android emulator. Each agent gets a browser tab. Agents take turns when they need the screen. You can also connect a physical phone.

## Install with Pi

Use an x86_64 Omarchy laptop with hardware virtualization enabled. Install Pi and `agent-browser` first. Keep the checkout in place because setup links the command and Pi skill to it.

You do not need to create `~/Android` or install `adb` yourself. Setup checks for `scrcpy` and other [host requirements](docs/setup.md#requirements). It downloads several GB of Android tools and the system image on a fresh machine.

Open Pi in the checkout and ask:

> Set up agent-android for web testing. Follow README.md and finish with a screenshot of a local test page. Ask me only when you need permission or a decision.

### Instructions for the agent

1. Run `bin/agent-android-setup check` without root privileges. Read the [setup report](docs/setup.md#reports). Ask the owner to resolve conflicting paths and run any privileged commands.
2. Run `bin/agent-android-setup apply` as the same user. Follow the **Next** steps and rerun after each blocker. Only the owner may run `bin/agent-android-setup accept-license`. Ask separately before allowing the Android CLI to send an installation identifier to Google.
3. Once the host is ready, run `agent-android help` and `adb devices`. If `emulator-5554` is already running, confirm its identity with the owner before using it.
4. Run `agent-android emulator headless`. If Brave is missing and the target is confirmed, run `agent-android emulator update-browser`. Do not update an installed browser to verify setup.
5. If Brave needs first-run choices, run `agent-android emulator window`. Wait for the owner to finish those screens.
6. Follow the local page check in the setup report. Verify the page title and inspect the screenshot. Report the title and screenshot path or the exact blocker. Even on failure, close the test tab and stop the temporary server. Leave the emulator running unless asked to stop it.

For regular use, see the [command reference](docs/commands.md). Run `agent-android help owner` for device commands.

## Tests

Run these commands after changes under `bin/`. The suites use fake tools and a temporary home. They do not touch a device.

- `bash tests/test-agent-android-setup.bash` checks setup, consent, and reruns. It needs `zip`, `unzip`, and `script`. Set `AGENT_ANDROID_SETUP_SCRIPT` to test another installer.
- `bash tests/test-agent-android.bash` checks phone and emulator flows. Pass test function names to run selected cases.
- `bash tests/host-tests.sh` checks locks, turns, browser commands, wallet unlock, and the agent guide. It also uses Perl.
- `uv run tests/property-tests.py` checks generated inputs for addresses, command filtering, tab ownership, and emulator shutdown. Pass `addresses`, `command_filter`, `ownership`, or `emulator_stop` to select a rule. Add `--selftest` to check that the rules catch deliberate faults. `uv` fetches Hypothesis in an isolated environment.

Set `AGENT_ANDROID_SCRIPT` to test another copy of `bin/agent-android` in the runtime suites.
