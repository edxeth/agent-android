# AGENTS.md

agent-android is one Bash script, `bin/agent-android`, that drives the Android emulator and the owner's phone for people and agents.

- `~/.local/bin/agent-android` and `~/.pi/agent/skills/agent-android` are symlinks into this repository, so an edit to `bin/agent-android` or `skills/agent-android/SKILL.md` is live for every agent at once; there is no install step.
- `~/Android/README.md` describes the SDK, the virtual phone, its apps and settings, and the emulator log path. Read it before you diagnose an emulator or phone problem.
- After any change to `bin/agent-android`, run all three suites that README.md lists under Tests. They use fakes and a temporary home and touch no device.
- Ask the user before you run `bin/agent-android` against the real emulator or phone: a boot or stop restarts the user's device and moves their workspace.
