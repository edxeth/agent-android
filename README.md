# agent-android

Use Pi and `agent-browser` to test web apps in Brave on an Android emulator. Each agent gets a browser tab. Agents take turns when they need the screen. You can also connect a physical phone.

## Install with Pi

Start with Pi and `agent-browser` on x86_64 Omarchy. Enable hardware virtualization. Keep the checkout in place because setup links the command and Pi skill to it.

Open Pi in the checkout and ask:

> Set up agent-android for web testing. Run `bin/agent-android-setup check` as my regular user, then follow the report’s **Next** steps. Ask me when you need permission or a decision. Verify a local page and show me its title and screenshot.

See [requirements and setup details](docs/setup.md) and the [command reference](docs/commands.md).

## Tests

Run these tests after changes under `bin/`. They use fake tools and a temporary home.

- `bash tests/test-agent-android-setup.bash` checks setup, consent, and reruns. It needs `zip`, `unzip`, and `script`. Set `AGENT_ANDROID_SETUP_SCRIPT` to test another installer.
- `bash tests/test-agent-android.bash` checks phone and emulator flows. Pass test function names to run selected cases.
- `bash tests/host-tests.sh` checks locks, turns, browser commands, wallet unlock, and the agent guide. It also uses Perl.
- `uv run tests/property-tests.py` checks generated inputs for addresses, command filtering, tab ownership, and emulator shutdown. Pass `addresses`, `command_filter`, `ownership`, or `emulator_stop` to select a rule. Add `--selftest` to check that the rules catch deliberate faults. `uv` fetches Hypothesis in an isolated environment.

Set `AGENT_ANDROID_SCRIPT` to test another copy of `bin/agent-android` in the runtime suites.
