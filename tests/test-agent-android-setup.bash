#!/usr/bin/env bash
# Tests for bin/agent-android-setup. Each case runs a copy of the script in a temporary repository with a
# temporary HOME, a PATH of selected system tools, a fake curl and a fake Android CLI, so nothing reaches
# the network, the real SDK, the real home or a device. Run: bash tests/test-agent-android-setup.bash
# AGENT_ANDROID_SETUP_SCRIPT=PATH tests another copy.
set -u
here="$(cd "$(dirname "$0")" && pwd)"
source_script="${AGENT_ANDROID_SETUP_SCRIPT:-$here/../bin/agent-android-setup}"
set -e
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# System tools the script may use; adb, pi, agent-browser, scrcpy and curl are left out on purpose.
mkdir -p "$tmp/sys" "$tmp/fakes" "$tmp/zipsrc/cmdline-tools/bin"
for tool in bash env sed grep head tr cat mkdir mktemp mv rm ln readlink dirname stat sha1sum sha256sum \
	unzip cmp ls id uname flock timeout setsid python3 jq awk chmod cp touch printf sleep find sort wc script; do
	path=$(command -v "$tool") || { echo "FAIL setup: $tool not found"; exit 1; }
	ln -s "$path" "$tmp/sys/$tool"
done

# Fake curl: writes $FAKE_DIR/zip to --output for the pinned URL; flags fail or corrupt the download.
cat > "$tmp/fakes/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_DIR/curl_calls"
out=""; prev=""; url=""
for a; do [ "$prev" = --output ] && out="$a"; prev="$a"; url="$a"; done
[ -e "$FAKE_DIR/curl_fails" ] && exit 22
case "$url" in
	https://dl.google.com/android/repository/commandlinetools-linux-*_latest.zip) cp "$FAKE_DIR/zip" "$out" ;;
	*) exit 22 ;;
esac
[ -e "$FAKE_DIR/curl_corrupt" ] && printf x >> "$out"
exit 0
EOF
for t in pi agent-browser scrcpy; do printf '#!/usr/bin/env bash\nexit 0\n' > "$tmp/fakes/$t"; done
chmod +x "$tmp/fakes/"*

# Fake Android CLI in the command-line tools archive: "android --no-metrics --sdk=R sdk install PKG...".
cat > "$tmp/zipsrc/cmdline-tools/bin/android" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_DIR/android_calls"
printf 'ANDROID_USER_HOME=%s\n' "${ANDROID_USER_HOME:-}" >> "$FAKE_DIR/android_env"
[ -t 0 ] && touch "$FAKE_DIR/android_stdin_tty"
[ -e "$FAKE_DIR/android_fails" ] && { echo "fake android: install failed" >&2; exit 1; }
sdk=""
for a; do case "$a" in --sdk=*) sdk="${a#--sdk=}" ;; esac; done
shift 3
[ "$1" = install ] || exit 2
shift
for p; do
	case "$p" in
		emulator) mkdir -p "$sdk/emulator"; printf '#!/bin/sh\n' > "$sdk/emulator/emulator"; chmod +x "$sdk/emulator/emulator" ;;
		platform-tools) mkdir -p "$sdk/platform-tools"; printf '#!/bin/sh\n' > "$sdk/platform-tools/adb"; chmod +x "$sdk/platform-tools/adb" ;;
		system-images/android-35/google_apis_playstore/x86_64)
			[ -e "$FAKE_DIR/android_skip_image" ] && continue
			mkdir -p "$sdk/$p"; touch "$sdk/$p/system.img" ;;
		*) exit 3 ;;
	esac
done
EOF
chmod +x "$tmp/zipsrc/cmdline-tools/bin/android"
printf 'Pkg.Revision=24.0\nPkg.Path=cmdline-tools;24.0\n' > "$tmp/zipsrc/cmdline-tools/source.properties"
(cd "$tmp/zipsrc" && zip -qr "$tmp/tools.zip" cmdline-tools)

# A repository copy whose pinned archive values and KVM device are those of the fakes.
mkdir -p "$tmp/repo/bin" "$tmp/repo/skills/agent-android"
printf '#!/usr/bin/env bash\n' > "$tmp/repo/bin/agent-android"
printf -- '---\nname: agent-android\n---\n' > "$tmp/repo/skills/agent-android/SKILL.md"
sha1=$(sha1sum "$tmp/tools.zip"); sha256=$(sha256sum "$tmp/tools.zip"); size=$(stat -c %s "$tmp/tools.zip")
sed -e "s|^CMDLINE_TOOLS_SIZE=.*|CMDLINE_TOOLS_SIZE=\"$size\"|" \
	-e "s|^CMDLINE_TOOLS_SHA1=.*|CMDLINE_TOOLS_SHA1=\"${sha1%% *}\"|" \
	-e "s|^CMDLINE_TOOLS_SHA256=.*|CMDLINE_TOOLS_SHA256=\"${sha256%% *}\"|" \
	-e "s|^KVM_DEVICE=.*|KVM_DEVICE=\"\$HOME/kvm\"|" "$source_script" > "$tmp/repo/bin/agent-android-setup"
chmod +x "$tmp/repo/bin/agent-android" "$tmp/repo/bin/agent-android-setup"
for v in SIZE SHA1 SHA256; do grep -q "^CMDLINE_TOOLS_$v=\"[0-9a-f]*\"$" "$tmp/repo/bin/agent-android-setup" || { echo "FAIL setup: $v not replaced"; exit 1; }; done
grep -q '^KVM_DEVICE="$HOME/kvm"$' "$tmp/repo/bin/agent-android-setup" || { echo "FAIL setup: KVM_DEVICE not replaced"; exit 1; }
S="$tmp/repo/bin/agent-android-setup"
set +e

unset ANDROID_SDK_ROOT ANDROID_HOME ANDROID_AVD_HOME ANDROID_USER_HOME ANDROID_EMULATOR_HOME ANDROID_SDK_HOME \
	ANDROID_PREFS_ROOT XDG_STATE_HOME
export FAKE_DIR="$tmp/fake"
H="$tmp/home"
SDK="$H/Android/Sdk"
AVD="$H/.android/avd"
LICENSE_HASH=24333f8a63b6825ea9c5514f83c2829b004d1fee
pass=0; fail=0
check() { if eval "$2"; then pass=$((pass+1)); echo "ok   $1"; else fail=$((fail+1)); echo "FAIL $1"; echo "$out" | sed 's/^/     | /'; fi; }

# A fresh home: Pi has run (~/.pi/agent exists), KVM works, ~/.local/bin is on PATH.
fresh() {
	rm -rf "$H" "$FAKE_DIR"; mkdir -p "$H/.pi/agent" "$FAKE_DIR"
	touch "$H/kvm"; chmod 600 "$H/kvm"
	cp "$tmp/tools.zip" "$FAKE_DIR/zip"
	export HOME="$H" PATH="$H/.local/bin:$tmp/fakes:$tmp/sys"
}
accept() { mkdir -p "$SDK/licenses"; printf '\n%s' "$LICENSE_HASH" > "$SDK/licenses/android-sdk-license"; }
snapshot() { (cd "$H" && find . -path ./kvm -prune -o -printf '%p %y %s %l\n' | sort; find . -type f -exec sha256sum {} + | sort); }
run() { out=$("$S" "$@" 2>&1); rc=$?; }
status_of() { printf '%s\n' "$out" | awk -v item="$1" '$2 == item { print $1; exit }'; }

# A recorded SDK license is not consent to send the CLI update identifier.
fresh; accept
AGENT_ANDROID_ALLOW_GOOGLE_UPDATE_ID=0 run apply
check "CLI waits for update ID consent" '[ $rc -eq 4 ] && [ ! -e "$FAKE_DIR/android_calls" ] && [ "$(status_of sdk-packages)" = user ]'
export AGENT_ANDROID_ALLOW_GOOGLE_UPDATE_ID=1

# Requirement: check is the default and changes nothing; a fresh computer stops at the license (exit 4).
fresh
before=$(snapshot)
run
check "fresh check: exit 4" '[ $rc -eq 4 ]'
check "fresh check: license is the user's step" '[ "$(status_of sdk-license)" = user ] && [[ "$out" == *"accept-license"* ]]'
check "fresh check: downloads wait for the license" '[ "$(status_of cmdline-tools)" = wait ] && [ "$(status_of sdk-packages)" = wait ] && [ "$(status_of avd)" = wait ]'
check "fresh check: links are todo for apply" '[ "$(status_of agent-android)" = todo ] && [ "$(status_of pi-skill)" = todo ]'
check "fresh check: changes nothing, calls nothing" '[ "$(snapshot)" = "$before" ] && [ ! -e "$FAKE_DIR/curl_calls" ]'

# Requirement: apply never accepts the license: without it nothing is downloaded, the links are made.
fresh
run apply
check "apply without license: exit 4, nothing downloaded" '[ $rc -eq 4 ] && [ ! -e "$FAKE_DIR/curl_calls" ] && [ ! -e "$SDK" ]'
check "apply without license: links made" '[ "$(readlink "$H/.local/bin/agent-android")" = "$tmp/repo/bin/agent-android" ] && [ "$(readlink "$H/.pi/agent/skills/agent-android")" = "$tmp/repo/skills/agent-android" ]'

# Requirement: accept-license needs a person at a terminal and records only an explicit "accept".
fresh
out=$(printf 'accept\n' | "$S" accept-license 2>&1); rc=$?
check "accept-license without a terminal: refused, nothing written" '[ $rc -eq 4 ] && [ ! -e "$SDK/licenses" ]'
out=$(printf 'yes\n' | script -qec "$S accept-license" /dev/null 2>&1); rc=$?
check "accept-license answered yes: not recorded" '[ $rc -eq 4 ] && [ ! -e "$SDK/licenses/android-sdk-license" ]'
out=$(printf 'accept\n' | script -qec "$S accept-license" /dev/null 2>&1); rc=$?
check "accept-license answered accept: hash recorded" '[ $rc -eq 0 ] && grep -qx "$LICENSE_HASH" "$SDK/licenses/android-sdk-license"'
run
check "after accept: check plans the download" '[ $rc -eq 3 ] && [ "$(status_of sdk-license)" = ok ] && [ "$(status_of cmdline-tools)" = todo ]'

# Requirement: with the license, apply provisions the SDK from the verified archive, installs the packages
# without metrics and without a terminal, creates the daily phone and links adb; exit 0 with next steps.
# The run gets a terminal, so that the check below proves the Android CLI's input is closed.
fresh; accept
out=$(script -qec "$S apply" /dev/null < /dev/null 2>&1); rc=$?
check "full apply: exit 0, ready" '[ $rc -eq 0 ] && [[ "$out" == *"Result: ready"* ]]'
check "full apply: next steps name update-browser, onboarding and smoke check" '[[ "$out" == *"agent-android emulator update-browser"* && "$out" == *"agent-android emulator window"* && "$out" == *"agent-android screenshot"* ]]'
check "new disk phone does not authorize updating a running emulator" '[[ "$out" == *"agent-android emulator headless"* && "$out" != *"Install the browser on the new phone"* ]]'
check "full apply: tools unpacked to cmdline-tools/latest" '[ -x "$SDK/cmdline-tools/latest/bin/android" ]'
check "full apply: Android CLI ran once with --no-metrics and --sdk" '[ "$(cat "$FAKE_DIR/android_calls")" = "--no-metrics --sdk=$SDK sdk install emulator platform-tools system-images/android-35/google_apis_playstore/x86_64" ]'
check "full apply: Android CLI got ANDROID_USER_HOME=~/.android and no terminal" '[ "$(cat "$FAKE_DIR/android_env")" = "ANDROID_USER_HOME=$H/.android" ] && [ ! -e "$FAKE_DIR/android_stdin_tty" ]'
cfg="$AVD/daily.avd/config.ini"
val() { sed -n "s/^$1=//p" "$cfg"; }
check "full apply: daily matches the real phone" '[ "$(val hw.cpu.ncore)" = 4 ] && [ "$(val hw.ramSize)" = 3072 ] && [ "$(val hw.lcd.width)" = 1080 ] && [ "$(val hw.lcd.height)" = 2400 ] && [ "$(val hw.lcd.density)" = 420 ] && [ "$(val hw.lcd.vsync)" = 60 ] && [ "$(val disk.dataPartition.size)" = 16G ] && [ "$(val vm.heapSize)" = 228M ] && [ "$(val fastboot.forceColdBoot)" = yes ] && [ "$(val hw.gpu.enabled)" = yes ]'
check "full apply: daily uses Android 35 Google Play x86_64" '[ "$(val image.sysdir.1)" = system-images/android-35/google_apis_playstore/x86_64/ ] && [ "$(val tag.id)" = google_apis_playstore ] && [ "$(val abi.type)" = x86_64 ]'
check "full apply: daily.ini points at the phone" 'grep -qx "path=$AVD/daily.avd" "$AVD/daily.ini" && grep -qx "target=android-35" "$AVD/daily.ini"'
check "full apply: adb linked from platform-tools" '[ "$(readlink "$H/.local/bin/adb")" = "$SDK/platform-tools/adb" ]'
check "full apply: no staging folders left" '[ -z "$(find "$H" -name ".agent-android-setup.*")" ]'
check "full apply: no shell startup file or ~/.androidrc written" '[ ! -e "$H/.bashrc" ] && [ ! -e "$H/.zshenv" ] && [ ! -e "$H/.profile" ] && [ ! -e "$H/.androidrc" ]'

# Requirement: rerunnable: a second apply changes nothing, downloads nothing and reports ready.
before=$(snapshot); rm -f "$FAKE_DIR/curl_calls" "$FAKE_DIR/android_calls"
run apply
check "rerun apply: exit 0 and unchanged" '[ $rc -eq 0 ] && [ "$(snapshot)" = "$before" ] && [ ! -e "$FAKE_DIR/curl_calls" ] && [ ! -e "$FAKE_DIR/android_calls" ]'
run
check "rerun check: exit 0" '[ $rc -eq 0 ] && [ "$(status_of avd)" = ok ]'

# Requirement: a download that does not match the pinned size and checksums is not installed; a rerun recovers.
fresh; accept; touch "$FAKE_DIR/curl_corrupt"
run apply
check "corrupt download: exit 1, nothing installed" '[ $rc -eq 1 ] && [ "$(status_of cmdline-tools)" = fail ] && [ ! -e "$SDK/cmdline-tools/latest" ] && [ ! -e "$FAKE_DIR/android_calls" ]'
check "corrupt download: no staging left" '[ -z "$(find "$H" -name ".agent-android-setup.*")" ]'
rm "$FAKE_DIR/curl_corrupt"
run apply
check "corrupt download, rerun: ready" '[ $rc -eq 0 ] && [ -e "$AVD/daily.ini" ]'
fresh; accept; touch "$FAKE_DIR/curl_fails"
run apply
check "failed download: exit 1 with next action" '[ $rc -eq 1 ] && [[ "$out" == *"could not download"* ]] && [ ! -e "$SDK/cmdline-tools/latest" ]'

# Requirement: a failed or partial package install creates no phone; a rerun installs only what is missing.
fresh; accept; touch "$FAKE_DIR/android_fails"
run apply
check "Android CLI fails: exit 1, no phone" '[ $rc -eq 1 ] && [ "$(status_of sdk-packages)" = fail ] && [ ! -e "$AVD" ]'
rm "$FAKE_DIR/android_fails"; touch "$FAKE_DIR/android_skip_image"
run apply
check "image missing after install: exit 1, no phone" '[ $rc -eq 1 ] && [ "$(status_of sdk-packages)" = fail ] && [ ! -e "$AVD" ]'
rm "$FAKE_DIR/android_skip_image"; rm -f "$FAKE_DIR/android_calls"
run apply
check "rerun installs only the image, then ready" '[ $rc -eq 0 ] && [ "$(cat "$FAKE_DIR/android_calls")" = "--no-metrics --sdk=$SDK sdk install system-images/android-35/google_apis_playstore/x86_64" ] && [ -e "$AVD/daily.ini" ]'

# Requirement: existing files, links and phones are never replaced.
fresh; accept
mkdir -p "$H/.local/bin" "$H/.pi/agent/skills" "$AVD/daily.avd"
printf 'mine\n' > "$H/.local/bin/agent-android"
ln -s /elsewhere "$H/.pi/agent/skills/agent-android"
printf 'hw.ramSize=8192\n' > "$AVD/daily.avd/config.ini"
printf 'path=%s\n' "$AVD/daily.avd" > "$AVD/daily.ini"
run apply
check "existing files: user steps, untouched" '[ $rc -eq 4 ] && [ "$(status_of agent-android)" = user ] && [ "$(status_of pi-skill)" = user ] && [ "$(cat "$H/.local/bin/agent-android")" = mine ] && [ "$(readlink "$H/.pi/agent/skills/agent-android")" = /elsewhere ]'
check "existing daily that differs: user decision, untouched" '[ "$(status_of avd)" = user ] && [[ "$out" == *"hw.ramSize=8192"* ]] && [ "$(cat "$AVD/daily.avd/config.ini")" = hw.ramSize=8192 ] && [ "$(wc -l < "$AVD/daily.ini")" = 1 ]'

# Requirement: a daily.avd folder without daily.ini is the user's unless it is setup's own unfinished phone.
fresh; accept
"$S" apply >/dev/null 2>&1; rm "$AVD/daily.ini"
run apply
check "unfinished setup phone: completed" '[ $rc -eq 0 ] && [ "$(status_of avd)" = done ] && [ -e "$AVD/daily.ini" ]'
rm "$AVD/daily.ini"; touch "$AVD/daily.avd/userdata-qemu.img"
run apply
check "foreign daily.avd: user step, untouched" '[ $rc -eq 4 ] && [ "$(status_of avd)" = user ] && [ ! -e "$AVD/daily.ini" ] && [ -e "$AVD/daily.avd/userdata-qemu.img" ]'

# Requirement: older command-line tools without the Android CLI are not replaced.
fresh; accept; mkdir -p "$SDK/cmdline-tools/latest/bin"; touch "$SDK/cmdline-tools/latest/bin/sdkmanager"
run apply
check "old cmdline-tools: user step, untouched, no download" '[ $rc -eq 4 ] && [ "$(status_of cmdline-tools)" = user ] && [ ! -e "$FAKE_DIR/curl_calls" ] && [ ! -e "$SDK/cmdline-tools/latest/bin/android" ]'

# Requirement: privileged host steps are the user's, with the exact command; setup takes none.
fresh; rm "$H/kvm"
run
check "no KVM device: user step" '[ $rc -eq 4 ] && [ "$(status_of kvm)" = user ] && [[ "$out" == *"virtualization"* ]]'
fresh; chmod 000 "$H/kvm"
run
check "KVM not usable: kvm group step" '[ "$(status_of kvm)" = user ] && [[ "$out" == *"sudo usermod -aG kvm"* ]]'
unzip_path=$(readlink "$tmp/sys/unzip")
fresh; accept; rm "$tmp/sys/unzip"
run apply
check "missing unzip: pacman step, download waits" '[ $rc -eq 4 ] && [[ "$out" == *"sudo pacman -S --needed unzip"* ]] && [ "$(status_of cmdline-tools)" = wait ] && [ ! -e "$FAKE_DIR/curl_calls" ]'
ln -s "$unzip_path" "$tmp/sys/unzip"
fresh; export PATH="$tmp/fakes:$tmp/sys"
run
check "~/.local/bin not on PATH: user step" '[ "$(status_of path)" = user ]'
fresh; rm -r "$H/.pi"
run apply
check "Pi never ran: user step, no ~/.pi made" '[ "$(status_of pi-skill)" = user ] && [ ! -e "$H/.pi" ]'

# Requirement: a second apply at the same time does nothing.
fresh; accept; mkdir -p "$H/.local/state/agent-android"
flock "$H/.local/state/agent-android/setup.lock" sleep 3 & holder=$!
sleep 0.5
run apply
wait $holder
check "concurrent apply: exit 1, nothing done" '[ $rc -eq 1 ] && [[ "$out" == *"Another agent-android-setup apply"* ]] && [ ! -e "$FAKE_DIR/curl_calls" ] && [ ! -e "$H/.local/bin" ]'

# Review F1: an existing setup.lock is neither truncated nor followed; a link there is the user's to resolve.
fresh; mkdir -p "$H/.local/state/agent-android"
printf 'keep me\n' > "$H/userdata.txt"
ln -s "$H/userdata.txt" "$H/.local/state/agent-android/setup.lock"
run apply
check "lock is a link: user step, link and target untouched" '[ $rc -eq 4 ] && [[ "$out" == *setup.lock* ]] && [ "$(cat "$H/userdata.txt")" = "keep me" ] && [ "$(readlink "$H/.local/state/agent-android/setup.lock")" = "$H/userdata.txt" ] && [ ! -e "$H/.local/bin" ]'
fresh; mkdir -p "$H/.local/state/agent-android"
printf 'old lock\n' > "$H/.local/state/agent-android/setup.lock"
run apply
check "lock file exists: apply runs, file not truncated" '[ $rc -eq 4 ] && [ "$(status_of agent-android)" = done ] && [ "$(cat "$H/.local/state/agent-android/setup.lock")" = "old lock" ]'

# Review F2: a file, link or folder that another program puts in place while setup publishes is never
# replaced or adopted. The fake runs FAKE_RACE_DO once when mv, python3 or mktemp is called with
# FAKE_RACE_DEST as its last argument, then runs the real tool. FAKE_RACE_DO gets its paths expanded.
cat > "$tmp/race" <<'EOF'
#!/usr/bin/env bash
if [ "${!#}" = "${FAKE_RACE_DEST:-}" ] && [ ! -e "$FAKE_DIR/raced" ]; then
	touch "$FAKE_DIR/raced"; eval "$FAKE_RACE_DO"
fi
exec "$FAKE_SYS/${0##*/}" "$@"
EOF
chmod +x "$tmp/race"
export FAKE_SYS="$tmp/sys"
race_on() { for t in mv python3 mktemp; do ln -sf "$tmp/race" "$tmp/fakes/$t"; done; export FAKE_RACE_DEST="$1" FAKE_RACE_DO="$2"; }
race_off() { rm -f "$tmp/fakes/mv" "$tmp/fakes/python3" "$tmp/fakes/mktemp"; unset FAKE_RACE_DEST FAKE_RACE_DO; }
fresh; accept
race_on "$AVD/daily.ini" "mv '$AVD/daily.avd' '$AVD/old'; mkdir '$AVD/daily.avd'; touch '$AVD/daily.avd/foreign'"
run apply; race_off
check "directory swapped before registration: refuse foreign device" '[ $rc -eq 1 ] && [ -f "$AVD/daily.avd/foreign" ] && [ ! -e "$AVD/daily.ini" ]'
fresh; accept
mkdir -p "$SDK/system-images/android-35/google_apis_playstore/x86_64"
touch "$SDK/system-images/android-35/google_apis_playstore/x86_64/system.img" "$FAKE_DIR/curl_corrupt"
run apply
check "failed SDK staging with existing image leaves no archive" '[ $rc -eq 1 ] && [ -z "$(find "$H" -name ".agent-android-setup.*")" ]'
fresh; accept
race_on "$AVD/daily.ini" "printf 'foreign\n' > '$AVD/daily.ini'"
run apply; race_off
check "daily.ini appears while publishing: fail, foreign ini kept" '[ $rc -eq 1 ] && [ -e "$FAKE_DIR/raced" ] && [ "$(status_of avd)" = fail ] && [ "$(cat "$AVD/daily.ini")" = foreign ]'
fresh; accept
race_on "$AVD/.agent-android-setup.XXXXXX" "mkdir -p '$AVD/daily.avd'; printf 'hw.ramSize=1\n' > '$AVD/daily.avd/config.ini'; touch '$AVD/daily.avd/userdata.img'"
run apply; race_off
check "foreign daily.avd appears after the check: fail, not registered" '[ $rc -eq 1 ] && [ -e "$FAKE_DIR/raced" ] && [ "$(status_of avd)" = fail ] && [ ! -e "$AVD/daily.ini" ] && [ "$(cat "$AVD/daily.avd/config.ini")" = hw.ramSize=1 ] && [[ "$out" != *"Result: ready"* ]]'
fresh; accept
# rename(2) replaces an empty folder, so an empty one is the case that a plain move gets wrong.
race_on "$SDK/cmdline-tools/latest" "mkdir '$SDK/cmdline-tools/latest'; touch '$FAKE_DIR/latest-made'"
run apply; race_off
check "tools folder appears while publishing: fail, folder kept" '[ $rc -eq 1 ] && [ -e "$FAKE_DIR/raced" ] && [ "$(status_of cmdline-tools)" = fail ] && [ -d "$SDK/cmdline-tools/latest" ] && [ -z "$(ls -A "$SDK/cmdline-tools/latest")" ]'

# Review F3: a setting that points agent-android or the emulator at another SDK or phone folder is the
# user's decision, not ready; one that names setup's own folder is fine.
for setting in "ANDROID_AVD_HOME=$H/other" "ANDROID_SDK_ROOT=$H/other" "ANDROID_HOME=$H/other" \
	"ANDROID_EMULATOR_HOME=$H/other" "ANDROID_SDK_HOME=$H/other" "ANDROID_PREFS_ROOT=$H/other"; do
	fresh; accept; mkdir -p "$H/other"
	out=$(env "$setting" "$S" apply 2>&1); rc=$?
	check "${setting%%=*} elsewhere: user step, not ready" '[ $rc -eq 4 ] && [ "$(status_of environment)" = user ] && [[ "$out" != *"Result: ready"* ]]'
done
fresh; accept
out=$(env ANDROID_AVD_HOME="$AVD" ANDROID_SDK_ROOT="$SDK" ANDROID_EMULATOR_HOME="$H/.android" ANDROID_SDK_HOME="$H" ANDROID_PREFS_ROOT="$H" "$S" apply 2>&1); rc=$?
check "settings that name setup's folders: ready" '[ $rc -eq 0 ] && [ -z "$(status_of environment)" ]'

# Review F4: only a phone that this run created gets the browser install step; an existing phone is not
# updated to verify setup, and one that differs from the daily phone needs the user's decision.
fresh; accept
"$S" apply >/dev/null 2>&1
run
check "existing daily: ready without the update-browser step" '[ $rc -eq 0 ] && [[ "$out" != *"Install the browser"* ]] && [[ "$out" == *"agent-android emulator headless"* ]]'
printf 'hw.ramSize=8192\n' > "$AVD/daily.avd/config.ini"
run
check "existing daily that differs: user decision, no browser step" '[ $rc -eq 4 ] && [ "$(status_of avd)" = user ] && [[ "$out" != *"Result: ready"* ]] && [[ "$out" != *"update-browser"* ]] && [ "$(cat "$AVD/daily.avd/config.ini")" = hw.ramSize=8192 ]'

# Review F6: commands in the report are quoted, so they run from a checkout with spaces in its path.
fresh
cp -r "$tmp/repo" "$tmp/repo with space"
SP="$tmp/repo with space/bin/agent-android-setup"
mkdir -p "$H/.local/bin"; printf 'mine\n' > "$H/.local/bin/agent-android"
out=$("$SP" 2>&1)
cmd=$(printf '%s\n' "$out" | sed -n 's/.*the user runs in a terminal: //p')
out=$(bash -c "$cmd" < /dev/null 2>&1); rc=$?
check "license command with spaces runs the script" '[ $rc -eq 4 ] && [[ "$out" == *"asks the person at a terminal"* ]]'
out=$("$SP" 2>&1)
cmd=$(printf '%s\n' "$out" | sed -n 's/.*and reruns: //p' | head -n 1)
out=$(bash -c "$cmd" 2>&1); rc=$?
check "rerun command with spaces runs the script" '[ $rc -ne 127 ] && [[ "$out" == *"Result:"* ]]'
rm -rf "$tmp/repo with space"
fresh; mkdir -p "$H/my bin"; printf 'mine\n' > "$H/my bin/agent-android"; export PATH="$H/my bin:$PATH"
sed "s|^LOCAL_BIN=.*|LOCAL_BIN=\"\$HOME/my bin\"|" "$S" > "$tmp/spaced-setup"; chmod +x "$tmp/spaced-setup"
out=$("$tmp/spaced-setup" 2>&1)
cmd=$(printf '%s\n' "$out" | sed -n 's/.*Look at it (\(ls -l .*\))\. If it.*/\1/p')
out=$(bash -c "$cmd" 2>&1); rc=$?
check "ls command for a path with spaces names that file" '[ $rc -eq 0 ] && [[ "$out" == *"my bin/agent-android"* ]]'
rm -f "$tmp/spaced-setup"

# Requirement: bad arguments are usage errors.
fresh
run nonsense; check "unknown command: exit 2" '[ $rc -eq 2 ]'
run check extra; check "extra argument: exit 2" '[ $rc -eq 2 ]'

echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
