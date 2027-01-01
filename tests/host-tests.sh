#!/usr/bin/env bash
# Host-only tests for the lock, emulator and phone turns, unlock and agent guide of agent-android. They use a fake adb
# and a temporary HOME, so they touch no device. Run: bash ~/projects/agent-android/tests/host-tests.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="${AGENT_ANDROID_SCRIPT:-$here/../bin/agent-android}"
# Setup fails closed: a test that cannot stage its fake adb must never reach a real one.
set -e
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/fake" "$tmp/home/.local/share/android-wallets" "$tmp/config"
cp "$here/fake-adb" "$tmp/bin/adb"
# Fake curl: only the phone's CDP port answers, as the browser package in $FAKE_DIR/cdp_package.
cp "$here/fake-agent-browser" "$tmp/bin/agent-browser"
cp "$here/fake-curl" "$tmp/bin/curl"
chmod +x "$tmp/bin/adb" "$tmp/bin/curl" "$tmp/bin/agent-browser"
printf 'PASSWORD=Pw.123-x\n' > "$tmp/home/.local/share/android-wallets/emulator-test-wallets.txt"
export PATH="$tmp/bin:$PATH" FAKE_DIR="$tmp/fake" HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/config"
unset XDG_STATE_HOME XDG_DATA_HOME ANDROID_SERIAL PI_SESSION_ID AGENT_ANDROID_AGENT AGENT_ANDROID_IN_TURN
# In these tests a python3 process plays the agent program.
export AGENT_ANDROID_AGENT_COMMANDS=python3
[ "$(command -v agent-browser)" = "$tmp/bin/agent-browser" ] || { echo "FAIL setup: agent-browser is not the fake"; exit 1; }
[ "$(command -v curl)" = "$tmp/bin/curl" ] || { echo "FAIL setup: curl is not the fake"; exit 1; }
[ "$(command -v adb)" = "$tmp/bin/adb" ] || { echo "FAIL setup: adb resolves to $(command -v adb), not the fake"; exit 1; }
set +e
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; fi; }
reset() { rm -rf "$tmp/fake"; mkdir -p "$tmp/fake"; echo no > "$tmp/fake/night"; rm -f "$tmp/home/.local/state/agent-android/"*.turn-state*; rm -rf "$tmp/home/.local/state/agent-android/tabs"; }
state_file="$tmp/home/.local/state/agent-android/emulator-5554.turn-state"
S="$script emulator"
T="$script"
guide=$($T help)

# Requirement: a turn runs its command on the emulator even when ANDROID_SERIAL names another device.
reset
ANDROID_SERIAL=phone-serial $T turn -- sh -c 'echo "$ANDROID_SERIAL" > "$FAKE_DIR/serial"' 2>/dev/null
check "turn sets ANDROID_SERIAL to the emulator" '[ "$(cat "$tmp/fake/serial")" = emulator-5554 ]'

# Requirement: a turn runs its command only when Brave itself is the resumed app.
for flag in am_fail front_stuck front_suffix; do
	reset; touch "$tmp/fake/$flag"
	$T turn -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?
	check "Brave not confirmed in front ($flag): command not run" '[ ! -e "$tmp/fake/marker" ] && [ $rc -ne 0 ]'
done

# Requirement: a turn does not start the browser again when it is already in front (that blurs the page).
reset; echo com.brave.browser > "$tmp/fake/top"
$T turn -- touch "$tmp/fake/marker" 2>/dev/null
check "browser already in front: not started again" '[ -e "$tmp/fake/marker" ] && ! grep -q "am start" "$tmp/fake/calls"'

# Requirement: durations are whole decimal seconds; --max 0 is refused; leading zeros are decimal.
reset
$T turn --max 0 -- true 2>/dev/null; check "--max 0 refused" '[ $? -eq 2 ]'
$T turn --wait 08 --max 09 -- true 2>/dev/null; check "--wait 08 --max 09 accepted" '[ $? -eq 0 ]'
for bad in -1 1.5 x '' 99999999999999999999; do $T turn --wait "$bad" -- true 2>/dev/null; check "--wait '$bad' refused" '[ $? -eq 2 ]'; done

# Requirement: a busy emulator exits 3 with the busy message; a command's own exit 3 passes through silently.
reset
$T turn -- sleep 3 2>/dev/null & first=$!; sleep 1
out=$($T turn --wait 1 -- true 2>&1); rc=$?
check "busy turn exits 3 with message" '[ $rc -eq 3 ] && [[ "$out" == *"Another agent holds the emulator"* ]]'
wait $first
out=$($T turn -- sh -c 'exit 3' 2>&1); rc=$?
check "command exit 3 passes through without busy message" '[ $rc -eq 3 ] && [[ "$out" != *"Another agent"* ]]'
$T turn -- sh -c 'exit 7' 2>/dev/null; check "command status passes through" '[ $? -eq 7 ]'

# Requirement: the screen is not free while a turn's command still runs: not after killing the wrapper,
# not after a signal to the whole process group, and a stopped body still restores the state.
reset
$T turn -- sh -c 'sleep 2; touch "$FAKE_DIR/first_done"' 2>/dev/null & w=$!; sleep 1; kill -9 $w 2>/dev/null
$T turn --wait 20 -- sh -c 'if [ -e "$FAKE_DIR/first_done" ]; then touch "$FAKE_DIR/ordered"; fi' 2>/dev/null
check "next turn waits for a killed wrapper's command" '[ -e "$tmp/fake/ordered" ]'
# A command that takes a second to stop after TERM: the next turn must start only after it ended.
reset
setsid bash -c 'echo $$ > "$FAKE_DIR/pg"; exec "$0" turn -- sh -c "trap \"sleep 1; touch \\$FAKE_DIR/first_end; exit 0\" TERM; sleep 10 & wait"' "$script" 2>/dev/null &
sleep 1.5; kill -TERM -- -"$(cat "$tmp/fake/pg")" 2>/dev/null; sleep 0.2
$T turn --wait 20 -- sh -c 'if [ -e "$FAKE_DIR/first_end" ]; then touch "$FAKE_DIR/ordered"; fi' 2>/dev/null
check "group TERM: next turn starts after the command ended" '[ -e "$tmp/fake/ordered" ]'
reset
setsid bash -c 'echo $$ > "$FAKE_DIR/pg"; exec "$0" turn -- sh -c "sleep 3; touch \"\$FAKE_DIR/first_done\""' "$script" 2>/dev/null &
sleep 1.5; kill -KILL -- -"$(cat "$tmp/fake/pg")" 2>/dev/null; sleep 0.3
$T turn --wait 20 -- true 2>/dev/null; sleep 3
check "group KILL ends the turn's command" '[ ! -e "$tmp/fake/first_done" ]'
reset
# The command reports its own turn body (AGENT_ANDROID_IN_TURN is target|pid:start|serial), so only this
# test's turn is signalled; a turn of another suite or of a real agent may run beside it.
$T turn -- sh -c 'adb -s emulator-5554 shell cmd uimode night yes >/dev/null; printf %s "$AGENT_ANDROID_IN_TURN" > "$FAKE_DIR/in_turn"; sleep 5' 2>/dev/null & w=$!
for i in $(seq 1 100); do [ -s "$tmp/fake/in_turn" ] && break; sleep 0.05; done
b=$(cut -d'|' -f2 "$tmp/fake/in_turn"); b=${b%%:*}
[ -n "$b" ] && kill -TERM "$b"; while [ -n "$b" ] && kill -0 "$b" 2>/dev/null; do sleep 0.1; done; wait $w 2>/dev/null
check "stopped turn body restores night mode" '[ "$(cat "$tmp/fake/night")" = no ] && [ ! -e "$state_file" ]'

# Requirement: only a real turn runs the internal body.
reset
$T __turn-body 5 -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?
check "direct __turn-body refused" '[ $rc -eq 2 ] && [ ! -e "$tmp/fake/marker" ]'

# Requirement: night mode and rotation come back; an absent setting is deleted, not written as null;
# one failed restore does not skip the others.
reset; echo 1 > "$tmp/fake/set_accelerometer_rotation"
$T turn -- sh -c 'adb -s emulator-5554 shell cmd uimode night yes; adb -s emulator-5554 shell settings put system user_rotation 1; adb -s emulator-5554 shell settings put system accelerometer_rotation 0' >/dev/null 2>&1
check "night mode restored" '[ "$(cat "$tmp/fake/night")" = no ]'
check "absent user_rotation deleted again" '[ ! -e "$tmp/fake/set_user_rotation" ]'
check "accelerometer_rotation restored" '[ "$(cat "$tmp/fake/set_accelerometer_rotation")" = 1 ]'
reset; touch "$tmp/fake/night_restore_fails"; echo 1 > "$tmp/fake/set_accelerometer_rotation"
out=$($T turn -- sh -c 'touch "$FAKE_DIR/payload_ran"; adb -s emulator-5554 shell settings put system accelerometer_rotation 0' 2>&1)
check "failed night restore still restores rotation" '[ "$(cat "$tmp/fake/set_accelerometer_rotation")" = 1 ] && [[ "$out" == *"Could not restore night-mode"* ]]'

# Requirement: state that a killed turn left changed is put back before the next turn runs, and a failed
# put-back keeps the saved state and runs nothing.
reset; mkdir -p "$(dirname "$state_file")"; echo yes > "$tmp/fake/night"; echo "no null null" > "$state_file"
$T turn -- sh -c 'cat "$FAKE_DIR/night" > "$FAKE_DIR/night_seen"' 2>/dev/null
check "interrupted turn's state restored first" '[ "$(cat "$tmp/fake/night_seen")" = no ]'
reset; mkdir -p "$(dirname "$state_file")"; echo yes > "$tmp/fake/night"; echo "no null null" > "$state_file"; touch "$tmp/fake/night_set_fails"
$T turn -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?
check "failed put-back keeps the saved state and runs nothing" '[ $rc -ne 0 ] && [ ! -e "$tmp/fake/marker" ] && [ "$(cat "$state_file")" = "no null null" ]'
reset; mkdir -p "$(dirname "$state_file")"; echo "garbage" > "$state_file"
$T turn -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?
check "unreadable saved state runs nothing" '[ $rc -ne 0 ] && [ ! -e "$tmp/fake/marker" ] && [ "$(cat "$state_file")" = garbage ]'

# Requirement: the lock path does not follow XDG_STATE_HOME.
reset
XDG_STATE_HOME="$tmp/other" $T turn -- sleep 3 2>/dev/null & first=$!; sleep 1
$T turn --wait 1 -- true 2>/dev/null; rc=$?
check "lock shared across XDG_STATE_HOME" '[ $rc -eq 3 ]'
wait $first

# Requirement: ab gives each agent one browser session per target, stable across its shells and scripts,
# on the target's port and pinned to its tab.
A="$script"; PA="$script --phone"
export PI_SESSION_ID=agent-one
ab_args() { grep -E " $1( |$)" "$tmp/fake/ab_calls" | tail -1; }
reset
$A open http://x >/dev/null 2>&1; $A eval one >/dev/null 2>&1
first=$(ab_args eval)
bash -c 'bash -c "\"$1\" eval two"' _ "$script" >/dev/null 2>&1
check "ab session is stable across the agent's shells" '[ -n "$first" ] && [ "${first% one}" = "$(ab_args eval | sed "s/ two$//")" ]'
check "ab uses the emulator port and pins the tab" '[[ "$first" =~ ^--session\ pi-e-[0-9a-f]{16}\ --cdp\ 9233\ --pin-tab\ eval\ one$ ]]'
PI_SESSION_ID=agent-two $A open http://x >/dev/null 2>&1; PI_SESSION_ID=agent-two $A eval three >/dev/null 2>&1
check "ab session differs between agents" '[ "${first%% --cdp*}" != "$(ab_args eval | sed "s/ --cdp.*//")" ]'
printf 'phoneB tcp:9223 localabstract:chrome_devtools_remote\n' > "$tmp/fake/phone_forward"
mkdir -p "$tmp/config/agent-android"; printf 'PHONE_ANDROID_SERIAL=phoneB\n' > "$tmp/config/agent-android/config"
$PA open http://x >/dev/null 2>&1
check "ab on the phone uses the phone port and its own session" '[[ "$(ab_args open)" =~ ^--session\ pi-p-[0-9a-f]{16}\ --cdp\ 9223\ --pin-tab\ open ]]'
$A eval fail >/dev/null 2>&1; check "ab passes the command status through" '[ $? -eq 9 ]'
reset
# Without a name in the environment, the agent is the nearest ancestor process that is no shell or wrapper.
agent_run() { env -u PI_SESSION_ID python3 -c 'import subprocess,sys
for a in sys.argv[2:]: subprocess.run(["sh","-c",sys.argv[1]+" "+a], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' "$script" "$@"; }
sess() { grep -E " $1( |$)" "$tmp/fake/ab_calls" | tail -1 | sed "s/ --cdp.*//"; }
reset
agent_run "open http://x" "eval one"
check "ab without a name in the environment: one session for the agent's shells" '[ -n "$(sess open)" ] && [ "$(sess open)" = "$(sess "eval one")" ]'
agent_run "open http://y"
check "ab without a name in the environment: another agent gets another session" '[ "$(sess "open http://x")" != "$(sess "open http://y")" ]'

# Requirement: an agent's open closes what agents left behind whose process ended, and nothing of a
# running agent.
reset
agent_run "open http://x"
agent_run "open http://y"
check "ab open closes the tab of an agent that ended without close" 'grep -q "json/close/TARGET1" "$tmp/fake/curl_calls" && [ "$(ls "$tmp/home/.local/state/agent-android/tabs" | grep -c owner)" = 1 ]'
reset
PI_SESSION_ID=live $A open http://x >/dev/null 2>&1; PI_SESSION_ID=other $A open http://y >/dev/null 2>&1
check "ab open keeps the tab of an agent that still runs" '! grep -q "json/close" "$tmp/fake/curl_calls" 2>/dev/null'

# Requirement: without a tab of its own, an agent's commands run nothing and exit 4: before open, and after
# its session ended.
reset
$A eval one >/dev/null 2>&1; rc=$?
check "ab before open: exit 4, nothing run" '[ $rc -eq 4 ] && ! grep -q "eval" "$tmp/fake/ab_calls" 2>/dev/null'
$A open http://x >/dev/null 2>&1; $A eval one >/dev/null 2>&1
check "ab after open: command runs" '[ $? -eq 0 ] && grep -q "eval one" "$tmp/fake/ab_calls"'
: > "$tmp/fake/ab_sessions"
$A eval idle >/dev/null 2>&1
check "ab after an idle session ended, tab still there: command runs" '[ $? -eq 0 ] && grep -q "eval idle" "$tmp/fake/ab_calls"'
: > "$tmp/fake/cdp_targets"
$A eval lost >/dev/null 2>&1; rc=$?
check "ab after its tab is gone: exit 4, nothing run" '[ $rc -eq 4 ] && ! grep -q "eval lost" "$tmp/fake/ab_calls"'
touch "$tmp/fake/ab_tab_gone"
$A open http://x >/dev/null 2>&1; rc=$?
check "ab open after its tab was closed gets a new tab" '[ $rc -eq 0 ] && grep -q -- "--pin-tab tab new http://x" "$tmp/fake/ab_calls"'

# Requirement: an agent cannot list or select other tabs, choose a session, or close other sessions.
reset; $A open http://x >/dev/null 2>&1; before=$(wc -l < "$tmp/fake/ab_calls")
for bad in "tab list" "tab t1" "tab new" "tab" "close --all" "--session x eval 1" "session list"; do
	$A $bad >/dev/null 2>&1; rc=$?
	check "ab refuses: $bad" '[ $rc -eq 2 ] && [ "$(wc -l < "$tmp/fake/ab_calls")" = "$before" ]'
done
$A front >/dev/null 2>&1
check "ab front selects the agent's own tab" 'grep -q -- "--pin-tab tab t7$" "$tmp/fake/ab_calls"'

# Requirement: close ends the session and closes every tab that the agent opened, also from a session
# that ended earlier, and no other tab.
reset
$A open http://x >/dev/null 2>&1; : > "$tmp/fake/ab_sessions"; $A open http://y >/dev/null 2>&1
$A close >/dev/null 2>&1
check "ab close closes the agent's tabs on the emulator port" 'grep -q "127.0.0.1:9233/json/close/TARGET1" "$tmp/fake/curl_calls" && grep -q "127.0.0.1:9233/json/close/TARGET2" "$tmp/fake/curl_calls"'
check "ab close closes no other tab and ends the session" '! grep -q "close/USERTAB" "$tmp/fake/curl_calls" && [ ! -s "$tmp/fake/ab_sessions" ] && [ -z "$(ls "$tmp/home/.local/state/agent-android/tabs" 2>/dev/null)" ]'
reset; touch "$tmp/fake/ab_open_fails"
$A open http://x >/dev/null 2>&1; $A close >/dev/null 2>&1
check "ab close also closes the tab of a failed open" 'grep -q "json/close/TARGET1" "$tmp/fake/curl_calls"'
unset PI_SESSION_ID

# Requirement: a phone turn runs its command on the device that serves port 9223, with that phone's
# browser in front, and runs nothing when no phone serves the port.
P="$script --phone"
phone_state="$tmp/home/.local/state/agent-android/phone.turn-state"
phone_setup() {
	reset
	printf 'List of devices attached\nphoneA\tdevice\nphoneB\tdevice\nemulator-5554\tdevice\n' > "$tmp/fake/devices"
	printf 'phoneB tcp:9223 localabstract:chrome_devtools_remote\n' > "$tmp/fake/phone_forward"
	mkdir -p "$tmp/config/agent-android"; printf 'PHONE_ANDROID_SERIAL=phoneB\n' > "$tmp/config/agent-android/config"
}
phone_setup
$P turn -- sh -c 'echo "$ANDROID_SERIAL" > "$FAKE_DIR/serial"' 2>/dev/null
check "phone turn sets ANDROID_SERIAL to the device that serves 9223" '[ "$(cat "$tmp/fake/serial")" = phoneB ]'
check "phone turn brings the phone's browser to the front of that device" 'grep -q "ARGS=-s phoneB shell am start -n io.github.jqssun.helium/" "$tmp/fake/calls" && [ "$(cat "$tmp/fake/top")" = io.github.jqssun.helium ]'
check "phone turn sends no device command to the emulator" '! grep -q "ARGS=-s emulator-5554 shell" "$tmp/fake/calls"'
reset
out=$($P turn -- touch "$tmp/fake/marker" 2>&1); rc=$?
check "no phone on 9223: command not run" '[ $rc -ne 0 ] && [ ! -e "$tmp/fake/marker" ] && [[ "$out" == *"No phone serves CDP port 9223"* ]]'
phone_setup; touch "$tmp/fake/front_stuck"
$P turn -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?
check "phone browser not in front: command not run" '[ $rc -ne 0 ] && [ ! -e "$tmp/fake/marker" ]'

# Requirement: only the user's pinned phone, with its browser on the port, is a phone turn's target.
not_run() { $P turn -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?; check "$1: command not run" '[ $rc -ne 0 ] && [ ! -e "$tmp/fake/marker" ]'; }
phone_setup; printf 'phoneA tcp:9223 localabstract:chrome_devtools_remote\n' > "$tmp/fake/phone_forward"
not_run "another device than the pinned phone on 9223"
phone_setup; printf 'phoneB tcp:9223 tcp:9999\n' > "$tmp/fake/phone_forward"
not_run "9223 forwarded to something else than DevTools"
phone_setup; echo com.other.browser > "$tmp/fake/cdp_package"
not_run "another browser answers on 9223"
phone_setup; rm -f "$tmp/config/agent-android/config"
not_run "no phone set up"
out=$(phone_setup; $P turn -- true 2>&1; printf 'phoneA tcp:9223 localabstract:chrome_devtools_remote\n' > "$tmp/fake/phone_forward"; $P turn -- true 2>&1)
check "phone turn prints no device serial" '[[ "$out" != *phoneA* && "$out" != *phoneB* ]]'

# Requirement: a phone turn wakes a sleeping phone, and runs nothing on a phone that stays off or is locked.
phone_setup; touch "$tmp/fake/asleep"
$P turn -- touch "$tmp/fake/marker" 2>/dev/null
check "sleeping phone is woken before the command" '[ -e "$tmp/fake/marker" ] && [ ! -e "$tmp/fake/asleep" ]'
phone_setup; touch "$tmp/fake/asleep" "$tmp/fake/wake_on_third"
$P turn -- touch "$tmp/fake/marker" 2>/dev/null
check "phone that wakes on the third try: command runs" '[ -e "$tmp/fake/marker" ]'
phone_setup; touch "$tmp/fake/serial_changes"
out=$($P turn -- sh -c 'adb shell cmd uimode night yes >/dev/null; touch "$FAKE_DIR/payload_ran"' 2>&1); rc=$?
check "another device on the phone address at the end: nothing restored, saved state kept" '[ "$(cat "$tmp/fake/night")" = yes ] && [ "$(cat "$phone_state")" = "no null null" ] && [[ "$out" == *"no longer connected"* ]]'
phone_setup; touch "$tmp/fake/asleep" "$tmp/fake/wake_fails"
not_run "phone screen stays off"
phone_setup; touch "$tmp/fake/locked"
not_run "phone locked"

# Requirement: a turn whose state cannot be saved runs nothing.
phone_setup; mkdir -p "$phone_state.tmp"
not_run "phone state cannot be saved"
rmdir "$phone_state.tmp"

# Requirement: two phone turns exclude each other; a phone turn and an emulator turn do not.
phone_setup
$P turn -- sleep 3 2>/dev/null & first=$!; sleep 1
out=$($P turn --wait 1 -- true 2>&1); rc=$?
check "busy phone turn exits 3 with message" '[ $rc -eq 3 ] && [[ "$out" == *"Another agent holds the phone"* ]]'
$T turn --wait 1 -- touch "$tmp/fake/emu_ran" 2>/dev/null
check "emulator turn runs during a phone turn" '[ -e "$tmp/fake/emu_ran" ]'
wait $first

# Requirement: a phone turn puts the phone's night mode back, and restores a killed phone turn's state first.
phone_setup
$P turn -- sh -c 'adb shell cmd uimode night yes' >/dev/null 2>&1
check "phone turn restores night mode" '[ "$(cat "$tmp/fake/night")" = no ] && [ ! -e "$phone_state" ]'
phone_setup; mkdir -p "$(dirname "$phone_state")"; echo yes > "$tmp/fake/night"; echo "no null null" > "$phone_state"
$P turn -- sh -c 'cat "$FAKE_DIR/night" > "$FAKE_DIR/night_seen"' 2>/dev/null
check "interrupted phone turn's state restored first" '[ "$(cat "$tmp/fake/night_seen")" = no ]'

# Requirement: the internal body of a phone turn refuses to run without the phone lock.
phone_setup
$P __turn-body 5 -- touch "$tmp/fake/marker" 2>/dev/null; rc=$?
check "direct phone __turn-body refused" '[ $rc -eq 2 ] && [ ! -e "$tmp/fake/marker" ]'

# Requirement: open and screenshot take a turn by themselves, wait for a running turn, and do not take a
# second turn inside one; a command without a tab takes no turn.
export PI_SESSION_ID=agent-auto
reset
$T turn -- sh -c 'sleep 3; touch "$FAKE_DIR/first_done"' 2>/dev/null & first=$!; sleep 1
$A open http://x >/dev/null 2>&1; rc=$?
check "ab open waits for the running turn, then opens" '[ $rc -eq 0 ] && [ -e "$tmp/fake/first_done" ] && grep -q "open http://x" "$tmp/fake/ab_calls"'
wait $first
reset
timeout 20 $T turn -- "$script" open http://x >/dev/null 2>&1
check "ab open inside a turn takes no second turn" '[ $? -eq 0 ]'
reset
$A screenshot f.png >/dev/null 2>&1; rc=$?
check "ab screenshot without a tab: exit 4 and no turn" '[ $rc -eq 4 ] && ! grep -q "dumpsys\|am start" "$tmp/fake/calls" 2>/dev/null'
$A open http://x >/dev/null 2>&1; : > "$tmp/fake/ab_calls"; : > "$tmp/fake/calls"
$A screenshot f.png >/dev/null 2>&1
check "ab screenshot takes a turn and brings the agent's tab to the front first" 'grep -q "cmd uimode night" "$tmp/fake/calls" && [ "$(grep -n -- "--pin-tab tab t7$" "$tmp/fake/ab_calls" | head -1 | cut -d: -f1)" -lt "$(grep -n "screenshot f.png" "$tmp/fake/ab_calls" | cut -d: -f1)" ]'
: > "$tmp/fake/calls"
$A eval one >/dev/null 2>&1
check "ab eval takes no turn" '[ $? -eq 0 ] && ! grep -q "cmd uimode night" "$tmp/fake/calls"'

# Requirement: open links a localhost port to the device: adds a missing link, keeps a link that already
# leads to the same port, refuses a port that leads elsewhere, and loads 10.0.2.2 as localhost.
reset
$A open http://localhost:4000/a >/dev/null 2>&1
check "ab open adds a missing port link on the emulator" 'grep -q "ARGS=-s emulator-5554 reverse --no-rebind tcp:4000 tcp:4000" "$tmp/fake/calls"'
reset; printf 'host-1 tcp:4000 tcp:4000\n' > "$tmp/fake/reverse_list"
$A open http://localhost:4000/a >/dev/null 2>&1
check "ab open keeps an existing port link" '[ $? -eq 0 ] && ! grep -q "reverse --no-rebind" "$tmp/fake/calls"'
reset; printf 'host-1 tcp:4000 tcp:4001\n' > "$tmp/fake/reverse_list"
out=$($A open http://localhost:4000/a 2>&1); rc=$?
check "ab open refuses a port that leads elsewhere, opens nothing" '[ $rc -ne 0 ] && [[ "$out" == *"already leads to tcp:4001"* ]] && ! grep -q "open http" "$tmp/fake/ab_calls" 2>/dev/null'
reset
$A open http://10.0.2.2:4000/a >/dev/null 2>&1
check "ab open loads 10.0.2.2 as localhost and links the port" 'grep -q "open http://localhost:4000/a" "$tmp/fake/ab_calls" && grep -q "reverse --no-rebind tcp:4000 tcp:4000" "$tmp/fake/calls"'
reset
$A open https://example.com/ >/dev/null 2>&1
check "ab open links nothing for another host" '! grep -q "reverse" "$tmp/fake/calls"'

# Requirement: on the phone, close removes the port links that this agent added, and only those.
phone_setup
$PA open http://localhost:4000/ >/dev/null 2>&1
check "ab open on the phone links the port on the phone" 'grep -q "ARGS=-s phoneB reverse --no-rebind tcp:4000 tcp:4000" "$tmp/fake/calls"'
$PA close >/dev/null 2>&1
check "ab close on the phone removes the link that the agent added" 'grep -q "ARGS=-s phoneB reverse --remove tcp:4000" "$tmp/fake/calls"'
phone_setup; printf 'host-1 tcp:4000 tcp:4000\n' > "$tmp/fake/reverse_list"
$PA open http://localhost:4000/ >/dev/null 2>&1; $PA close >/dev/null 2>&1
check "ab close on the phone keeps a link that it did not add" '! grep -q "reverse --remove" "$tmp/fake/calls"'
reset
$A open http://localhost:4000/ >/dev/null 2>&1; $A close >/dev/null 2>&1
check "ab close on the emulator leaves the port link" '! grep -q "reverse --remove" "$tmp/fake/calls"'
unset PI_SESSION_ID

# Requirement: only whole commands that stay on the agent's own tab and session pass: no batch, no other
# session or tab through a later option, and goto loads a page the way open does.
export PI_SESSION_ID=agent-rv
reset; $A open http://x >/dev/null 2>&1; before=$(wc -l < "$tmp/fake/ab_calls")
for bad in "batch tab-list" "read http://y" "eval 1 --session other" "eval 1 --no-pin-tab" "screenshot f.png --cdp=9223"; do
	$A $bad >/dev/null 2>&1; rc=$?
	check "ab refuses: $bad" '[ $rc -eq 2 ] && [ "$(wc -l < "$tmp/fake/ab_calls")" = "$before" ]'
done
reset
$A goto http://localhost:4000/ >/dev/null 2>&1
check "ab goto opens like open: turn, port link, open" 'grep -q "cmd uimode night" "$tmp/fake/calls" && grep -q "reverse --no-rebind tcp:4000 tcp:4000" "$tmp/fake/calls" && grep -q -- "--pin-tab open http://localhost:4000/" "$tmp/fake/ab_calls"'

# Requirement: a turn marker without a running turn of that target's device does not replace the turn.
reset
AGENT_ANDROID_IN_TURN=emulator ANDROID_SERIAL=emulator-5554 $A open http://x >/dev/null 2>&1
check "left-over turn marker: open still takes its turn" 'grep -q "cmd uimode night" "$tmp/fake/calls"'
phone_setup
AGENT_ANDROID_IN_TURN=emulator ANDROID_SERIAL=phoneB $A open http://localhost:4000/ >/dev/null 2>&1
check "turn marker with the phone as device: the emulator link goes to the emulator" '! grep -q "ARGS=-s phoneB reverse --no-rebind" "$tmp/fake/calls" && grep -q "ARGS=-s emulator-5554 reverse --no-rebind tcp:4000" "$tmp/fake/calls"'

# Requirement: every form of a local URL with a port gets its link.
for u in "http://localhost:4000?x=1" "http://localhost:4000#top" "HTTP://LocalHost:4000/a"; do
	reset; $A open "$u" >/dev/null 2>&1
	check "ab open links the port of $u" 'grep -q "reverse --no-rebind tcp:4000 tcp:4000" "$tmp/fake/calls"'
done
reset; $A open "http://10.0.2.2:4000?x=1" >/dev/null 2>&1
check "ab open loads 10.0.2.2 with a query as localhost" 'grep -q -- "open http://localhost:4000?x=1" "$tmp/fake/ab_calls"'

# Requirement: a page whose address contains tab_gone opens once.
reset; $A open http://x/tab_gone >/dev/null 2>&1
check "ab open of a URL with tab_gone in it opens one tab" '[ $? -eq 0 ] && ! grep -q "tab new" "$tmp/fake/ab_calls"'

# Requirement: close leaves no tab of the agent in the browser, and keeps on record a tab that did not close.
reset; $A open http://x >/dev/null 2>&1; $A close >/dev/null 2>&1; rc=$?
check "ab close: the agent's tab is gone from the browser" '[ $rc -eq 0 ] && [ ! -s "$tmp/fake/cdp_targets" ]'
reset; $A open http://x >/dev/null 2>&1; touch "$tmp/fake/cdp_close_fails"
$A close >/dev/null 2>&1; rc=$?
check "ab close that cannot close a tab fails and keeps it on record" '[ $rc -ne 0 ] && grep -qx TARGET1 "$tmp/home/.local/state/agent-android/tabs/"pi-e-*[0-9a-f]'
rm -f "$tmp/fake/cdp_close_fails"; $A close >/dev/null 2>&1
check "a second ab close then closes it" '[ $? -eq 0 ] && [ ! -s "$tmp/fake/cdp_targets" ]'

# Requirement: a port link on the phone outlives the agent that added it while another agent still runs.
phone_setup
PI_SESSION_ID=first $PA open http://localhost:4000/ >/dev/null 2>&1
PI_SESSION_ID=second $PA open http://localhost:4000/ >/dev/null 2>&1
PI_SESSION_ID=first $PA close >/dev/null 2>&1
check "phone link stays while another agent still runs" '! grep -q "reverse --remove" "$tmp/fake/calls"'
PI_SESSION_ID=second $PA close >/dev/null 2>&1
check "phone link goes when the last agent closes" 'grep -q "ARGS=-s phoneB reverse --remove tcp:4000" "$tmp/fake/calls"'

# Requirement: close ends everything of the agent on both devices, and a command sent to the wrong
# device names the right one.
phone_setup
$PA open http://localhost:4000/ >/dev/null 2>&1
out=$($A eval one 2>&1); rc=$?
check "command without --phone while the tab is on the phone: exit 4 and the right command" '[ $rc -eq 4 ] && [[ "$out" == *"agent-android --phone eval one"* ]]'
out=$($A close 2>&1); rc=$?
check "close without --phone also closes the tab and the link on the phone" '[ $rc -eq 0 ] && [[ "$out" == *"the phone"* ]] && [ ! -s "$tmp/fake/cdp_targets" ] && grep -q "ARGS=-s phoneB reverse --remove tcp:4000" "$tmp/fake/calls"'
out=$($A close 2>&1)
check "close with nothing open says so" '[[ "$out" == *"no tab open"* ]]'

# Requirement: a helper program between the agent and ab does not become a second agent.
reset
env -u PI_SESSION_ID python3 -c 'import subprocess,sys
for a in ("open http://x","eval one"): subprocess.run(["perl","-e","system(@ARGV)","sh","-c",sys.argv[1]+" "+a], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' "$script"
check "helper programs of one agent share its session" '[ -n "$(sess open)" ] && [ "$(sess open)" = "$(sess "eval one")" ]'
unset PI_SESSION_ID

# Requirement: the marker of a turn that ended does not let a command into another agent's running turn.
export PI_SESSION_ID=agent-rv2
reset
$T turn -- sh -c 'sleep 3; touch "$FAKE_DIR/first_done"' 2>/dev/null & first=$!; sleep 1
AGENT_ANDROID_IN_TURN="emulator|999999:1|emulator-5554" ANDROID_SERIAL=emulator-5554 $A open http://x >/dev/null 2>&1
check "marker of an ended turn: open waits for the running turn" '[ -e "$tmp/fake/first_done" ] && grep -q "open http://x" "$tmp/fake/ab_calls"'
wait $first

# Requirement: options that open another tab or another session space are refused; connect with a
# DevTools port is not taken for the owner's phone connection.
reset; $A open http://x >/dev/null 2>&1; before=$(wc -l < "$tmp/fake/ab_calls")
for bad in "click a --new-tab" "eval 1 --namespace other"; do
	$A $bad >/dev/null 2>&1; rc=$?
	check "refused: $bad" '[ $rc -eq 2 ] && [ "$(wc -l < "$tmp/fake/ab_calls")" = "$before" ]'
done
: > "$tmp/fake/calls"
$A connect 9223 >/dev/null 2>&1; rc=$?
check "connect with a DevTools port is refused and connects nothing" '[ $rc -eq 2 ] && ! grep -q "connect" "$tmp/fake/calls"'

# Requirement: the command named for the right device keeps each argument whole.
phone_setup
$PA open http://x >/dev/null 2>&1
out=$($A eval 'a b; c' 2>&1)
check "right-device command quotes its arguments" '[[ "$out" == *"agent-android --phone eval a\ b\;\ c"* ]]'

# Requirement: close on one device still runs when close on the other fails, and the command fails.
phone_setup
$A open http://x >/dev/null 2>&1; $PA open http://y >/dev/null 2>&1; touch "$tmp/fake/cdp_close_fails_9233"
$A close >/dev/null 2>&1; rc=$?
check "failed close on the emulator: the phone tab is still closed, the command fails" '[ $rc -ne 0 ] && grep -q "127.0.0.1:9223/json/close/TARGET2" "$tmp/fake/curl_calls" && [ "$(cat "$tmp/fake/cdp_targets")" = TARGET1 ]'

# Requirement: a browser that does not answer keeps the agent's tabs on record.
reset; $A open http://x >/dev/null 2>&1; touch "$tmp/fake/cdp_list_fails"
$A close >/dev/null 2>&1; rc=$?
check "close while the browser does not answer fails and keeps the record" '[ $rc -ne 0 ] && grep -qx TARGET1 "$tmp/home/.local/state/agent-android/tabs/"pi-e-*[0-9a-f]'
unset PI_SESSION_ID

# Requirement: the port link of an agent that ended passes to the agent that sweeps it, and goes with
# that agent's close.
phone_setup
agent_run "--phone open http://localhost:4000/"
PI_SESSION_ID=sweeper $PA open http://localhost:4000/ >/dev/null 2>&1
check "sweep of an ended agent keeps its port link for the sweeper" 'grep -q "json/close/TARGET1" "$tmp/fake/curl_calls" && ! grep -q "reverse --remove" "$tmp/fake/calls"'
PI_SESSION_ID=sweeper $PA close >/dev/null 2>&1
check "the sweeper's close removes the inherited port link" 'grep -q "ARGS=-s phoneB reverse --remove tcp:4000" "$tmp/fake/calls"'

# Requirement: an agent known only through a helper process that ended is not swept while its session is
# still active.
reset
env -u PI_SESSION_ID AGENT_ANDROID_AGENT_COMMANDS=none perl -e 'system(@ARGV)' sh -c "$script open http://x" >/dev/null 2>&1
AGENT_ANDROID_AGENT_COMMANDS=none PI_SESSION_ID=other $A open http://y >/dev/null 2>&1
check "tab behind an ended helper stays while its session is active" '! grep -q "json/close/TARGET1" "$tmp/fake/curl_calls" 2>/dev/null'
sed -i '1d' "$tmp/fake/ab_sessions"
AGENT_ANDROID_AGENT_COMMANDS=none PI_SESSION_ID=other $A open http://z >/dev/null 2>&1
check "tab behind an ended helper goes once its session has ended" 'grep -q "json/close/TARGET1" "$tmp/fake/curl_calls"'

# Requirement: emulator update-browser installs the newest full release with the x86_64 APK, only after
# its checksum matched; it skips prereleases and releases of other channels, and installs nothing when
# the browser is current, the checksum differs or the release has no checksum file.
UPD="$script emulator update-browser"
release() { # name prerelease tag assets...
	local name="$1" pre="$2" tag="$3"; shift 3
	local a list=""
	for a in "$@"; do list="$list${list:+,}{\"name\":\"$a\",\"browser_download_url\":\"https://github.test/$tag/$a\"}"; done
	printf '{"name":"%s","prerelease":%s,"draft":false,"tag_name":"%s","assets":[%s]}' "$name" "$pre" "$tag" "$list"
}
upd_setup() {
	reset; echo 1.100.59 > "$tmp/fake/browser_version"; printf 'new-apk-bytes' > "$tmp/fake/download_apk"
	printf '%s  BraveMonox64.apk\n' "$(sha256sum < "$tmp/fake/download_apk" | cut -d" " -f1)" > "$tmp/fake/download_sum"
}
upd_setup
printf '[%s,%s,%s,%s]' "$(release "Nightly v1.102.40" false v1.102.40 BraveMonox64.apk BraveMonox64.apk.sha256)" "$(release "Release v1.100.61" true v1.100.61 BraveMonox64.apk BraveMonox64.apk.sha256)" "$(release "Release v1.100.60" false v1.100.60 BraveMonoarm64.apk BraveMonox64.apk BraveMonox64.apk.sha256)" "$(release "Release v1.100.59" false v1.100.59 BraveMonox64.apk BraveMonox64.apk.sha256)" > "$tmp/fake/releases.json"
out=$($UPD 2>&1); rc=$?
check "update-browser installs the newest full release" '[ $rc -eq 0 ] && grep -q "ARGS=-s emulator-5554 install -r .*BraveMonox64.apk" "$tmp/fake/calls" && grep -q "github.test/v1.100.60/BraveMonox64.apk" "$tmp/fake/curl_calls" && [[ "$out" == *"from 1.100.59 to 1.100.60"* ]]'
check "update-browser takes no Nightly and no prerelease" '! grep -q "v1.102.40\|v1.100.61" "$tmp/fake/curl_calls"'
echo 1.100.60 > "$tmp/fake/browser_version"; : > "$tmp/fake/calls"
out=$($UPD 2>&1); rc=$?
check "update-browser installs nothing when the browser is current" '[ $rc -eq 0 ] && ! grep -q " install " "$tmp/fake/calls" && [[ "$out" == *"newest release"* ]]'
upd_setup; cp "$tmp/fake/releases.json" /dev/null 2>&1
printf '[%s]' "$(release "Release v1.100.60" false v1.100.60 BraveMonox64.apk BraveMonox64.apk.sha256)" > "$tmp/fake/releases.json"
printf '%064d  BraveMonox64.apk\n' 0 > "$tmp/fake/download_sum"
$UPD >/dev/null 2>&1; rc=$?
check "update-browser with a wrong checksum installs nothing" '[ $rc -ne 0 ] && ! grep -q " install " "$tmp/fake/calls"'
upd_setup
printf '[%s]' "$(release "Release v1.100.60" false v1.100.60 BraveMonox64.apk)" > "$tmp/fake/releases.json"
$UPD >/dev/null 2>&1; rc=$?
check "update-browser without a checksum file installs nothing" '[ $rc -ne 0 ] && ! grep -q " install " "$tmp/fake/calls"'
upd_setup; printf '[%s]' "$(release "Release v1.100.60" false v1.100.60 BraveMonox64.apk BraveMonox64.apk.sha256)" > "$tmp/fake/releases.json"; touch "$tmp/fake/install_fails"
out=$($UPD 2>&1); rc=$?
check "update-browser reports an APK that Android refuses" '[ $rc -ne 0 ] && [[ "$out" == *"refused"* ]]'

# Requirement: on a fresh AVD without Brave, update-browser installs the newest full release after the
# checksum check, and leaves Brave closed: its first-run screens hold consent and privacy choices that
# only the user makes, so nothing launches, taps or types in it.
upd_setup; touch "$tmp/fake/browser_absent"
printf '[%s]' "$(release "Release v1.100.60" false v1.100.60 BraveMonox64.apk BraveMonox64.apk.sha256)" > "$tmp/fake/releases.json"
out=$($UPD 2>&1); rc=$?
check "update-browser installs Brave on a fresh AVD" '[ $rc -eq 0 ] && grep -q "ARGS=-s emulator-5554 install .*BraveMonox64.apk" "$tmp/fake/calls" && grep -q "github.test/v1.100.60/BraveMonox64.apk" "$tmp/fake/curl_calls" && [[ "$out" == *"Brave 1.100.60 is installed"* ]]'
check "a fresh Brave stays closed for the user's first-run choices" '! grep -Eq "am start|monkey|input " "$tmp/fake/calls" && [[ "$out" == *"agent-android emulator window"* ]]'
upd_setup; touch "$tmp/fake/browser_absent"
printf '[%s]' "$(release "Release v1.100.60" false v1.100.60 BraveMonox64.apk BraveMonox64.apk.sha256)" > "$tmp/fake/releases.json"
printf '%064d  BraveMonox64.apk\n' 0 > "$tmp/fake/download_sum"
$UPD >/dev/null 2>&1; rc=$?
check "fresh install with a wrong checksum installs nothing" '[ $rc -ne 0 ] && ! grep -q " install " "$tmp/fake/calls"'
# Requirement: an unreadable package list is no "not installed": nothing is downloaded or installed.
upd_setup; touch "$tmp/fake/pm_fails"
printf '[%s]' "$(release "Release v1.100.60" false v1.100.60 BraveMonox64.apk BraveMonox64.apk.sha256)" > "$tmp/fake/releases.json"
out=$($UPD 2>&1); rc=$?
check "update-browser stops when the package list cannot be read" '[ $rc -ne 0 ] && ! grep -q " install " "$tmp/fake/calls" && ! grep -q "github.test" "$tmp/fake/curl_calls" 2>/dev/null'

# Requirement: the unlock types into MetaMask's focused field through stdin and confirms on readable screens.
reset
out=$($S unlock metamask 2>&1); rc=$?
check "unlock succeeds and types the password" '[ $rc -eq 0 ] && [ "$(cat "$tmp/fake/typed")" = Pw.123-x ]'
check "password never in this computer's command lines" '! grep -q "Pw.123-x" "$tmp/fake/calls"'
reset; touch "$tmp/fake/no_unlock"
$S unlock metamask >/dev/null 2>&1; check "unlock fails when the password screen stays" '[ $? -ne 0 ]'
reset; touch "$tmp/fake/disconnect_after_unlock"
$S unlock metamask >/dev/null 2>&1; check "unlock fails when the emulator goes away after the tap" '[ $? -ne 0 ]'
reset; touch "$tmp/fake/dump_fail_after_unlock"
$S unlock metamask >/dev/null 2>&1; check "unreadable screens after the tap are no success" '[ $? -ne 0 ]'
reset; touch "$tmp/fake/dump_fail_after_unlock" "$tmp/fake/window_flags"
$S unlock metamask >/dev/null 2>&1; check "MetaMask window without FLAG_SECURE confirms the unlock" '[ $? -eq 0 ]'
reset; touch "$tmp/fake/no_unlock" "$tmp/fake/window_flags"
$S unlock metamask >/dev/null 2>&1; check "MetaMask window with FLAG_SECURE is no success" '[ $? -ne 0 ]'
reset; touch "$tmp/fake/foreign_focus"
$S unlock metamask >/dev/null 2>&1; rc=$?
check "focus in another app: nothing typed" '[ $rc -ne 0 ] && [ ! -e "$tmp/fake/typed" ]'
# Requirement: the unlock names its wallet; a bare unlock is a usage error and types nothing.
reset
$S unlock >/dev/null 2>&1; rc=$?
check "unlock without a wallet name refused" '[ $rc -eq 2 ] && [ ! -e "$tmp/fake/typed" ]'
printf 'PASSWORD=a b\n' > "$tmp/home/.local/share/android-wallets/emulator-test-wallets.txt"; reset
$S unlock metamask >/dev/null 2>&1; check "password with a space refused" '[ $? -ne 0 ] && [ ! -e "$tmp/fake/typed" ]'
printf 'PASSWORD=a\nPASSWORD=b\n' > "$tmp/home/.local/share/android-wallets/emulator-test-wallets.txt"; reset
$S unlock metamask >/dev/null 2>&1; check "two PASSWORD lines refused" '[ $? -ne 0 ]'

# Requirement (issue 2): when the browser refuses a new tab, the advice follows the number of its windows:
# with one window it names the restart, with two the window to close.
export PI_SESSION_ID=agent-nt
reset; touch "$tmp/fake/ab_no_new_tab"
out=$($A open http://x 2>&1); rc=$?
check "refused tab with one window: the advice names the restart" '[ $rc -ne 0 ] && [[ "$out" == *"emulator restart-browser"* ]] && [[ "$out" != *"Manage windows"* ]]'
reset; touch "$tmp/fake/ab_no_new_tab"
printf '  * Hist  #0: ActivityRecord{2 u0 com.brave.browser/org.chromium.chrome.browser.ChromeTabbedActivity t2}\n' > "$tmp/fake/activities"
out=$($A open http://x 2>&1)
check "refused tab with two windows: the advice names the window to close" '[[ "$out" == *"Manage windows"* ]] && [[ "$out" != *"restart-browser"* ]]'

# Requirement (issue 2): restart-browser stops the emulator's browser and brings its DevTools back, closes
# the caller's own tab first, and restarts nothing while another agent has a tab open. An agent whose
# open was refused has no tab and blocks no restart.
reset; $A open http://x >/dev/null 2>&1
$S restart-browser >/dev/null 2>&1; rc=$?
check "restart-browser stops the browser and closes the caller's tab first" '[ $rc -eq 0 ] && grep -q "shell am force-stop com.brave.browser" "$tmp/fake/calls" && [ ! -s "$tmp/fake/cdp_targets" ]'
reset; PI_SESSION_ID=agent-other $A open http://x >/dev/null 2>&1
$S restart-browser >/dev/null 2>&1; rc=$?
check "restart-browser refuses with exit 3 while another agent has a tab open" '[ $rc -eq 3 ] && ! grep -q "force-stop" "$tmp/fake/calls"'
PI_SESSION_ID=agent-other $A close >/dev/null 2>&1
$S restart-browser >/dev/null 2>&1; rc=$?
check "restart-browser runs once the other agent closed its tab" '[ $rc -eq 0 ] && grep -q "force-stop com.brave.browser" "$tmp/fake/calls"'
reset; touch "$tmp/fake/ab_no_new_tab"; PI_SESSION_ID=agent-other $A open http://x >/dev/null 2>&1
$S restart-browser >/dev/null 2>&1; rc=$?
check "an agent whose open was refused does not block the restart" '[ $rc -eq 0 ] && grep -q "force-stop com.brave.browser" "$tmp/fake/calls"'
# Requirement (issue 2): a restart as the command of the caller's own turn does not wait for that turn, and
# a restart during which the emulator leaves ADB (a crash) fails at once and says so.
reset; touch "$tmp/fake/gone_after_stop"
out=$(timeout 20 $S restart-browser 2>&1); rc=$?
check "restart-browser stops waiting when the emulator leaves ADB" '[ $rc -eq 1 ] && [[ "$out" == *"left ADB"* ]]'
reset
timeout 20 $T turn -- "$script" emulator restart-browser >/dev/null 2>&1; rc=$?
check "restart-browser inside the caller's turn takes no second turn" '[ $rc -eq 0 ] && grep -q "force-stop com.brave.browser" "$tmp/fake/calls"'
unset PI_SESSION_ID

echo "passed $pass, failed $fail"
[ $fail -eq 0 ]
