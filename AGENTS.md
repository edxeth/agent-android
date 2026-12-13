# AGENTS.md

`bin/agent-android` drives the Android emulator and the owner's phone for people and agents.

- After setup, `~/.local/bin/agent-android` and `~/.pi/agent/skills/agent-android` link to the checkout used for installation. Check the link targets before editing. Changes in that checkout affect agents without a reinstall.
- If `~/Android/README.md` exists, read the local device notes before you diagnose an emulator or phone problem. Setup does not create that file.
- After changes under `bin/`, run all suites that README.md lists under Tests. They use fakes and a temporary home and touch no device.
