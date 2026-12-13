#!/usr/bin/env bash
set -euo pipefail

SCRIPT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../bin" && pwd)/agent-android"
if [[ -v AGENT_ANDROID_SCRIPT ]]; then
	SCRIPT="$AGENT_ANDROID_SCRIPT"
fi
TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TEST_ROOT="$(mktemp -d /tmp/agent-android-tests.XXXXXX)"
MOCK_BIN="$TEST_ROOT/bin"
mkdir -p "$MOCK_BIN"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

assert_eq() {
	local expected="$1"
	local actual="$2"
	local message="$3"
	[[ "$expected" == "$actual" ]] || fail "$message (expected $expected, got $actual)"
}

assert_contains() {
	local file="$1"
	local text="$2"
	grep -F -- "$text" "$file" >/dev/null || fail "missing '$text' in $file"
}

assert_not_contains() {
	local file="$1"
	local text="$2"
	if grep -F -- "$text" "$file" >/dev/null; then
		fail "unexpected '$text' in $file"
	fi
}

assert_empty() {
	[[ ! -s "$1" ]] || fail "expected empty file: $1"
}

cleanup() {
	rm -rf "$TEST_ROOT"
}
trap cleanup EXIT

cat >"$MOCK_BIN/adb" <<'MOCK'
#!/usr/bin/bash
state="$MOCK_DEVICES_FILE"
serial=""
if [[ "$1" == "-s" ]]; then
	serial="$2"
	shift 2
fi
if [[ "$*" == *"force-stop"* ]]; then
	printf 'forbidden force-stop: %s\n' "$*" >> "$MOCK_FORBIDDEN_LOG"
	exit 99
fi
printf '%s\n' "$*" >> "$MOCK_ADB_LOG"
printf '%s|%s\n' "$serial" "$*" >> "$MOCK_ADB_SERIAL_LOG"

case "$1" in
	start-server)
		exit 0
		;;
	devices)
		if [[ "$MOCK_ADB_MODE" == "hang_devices" ]]; then
			trap '' TERM
			/usr/bin/sleep 30
			exit 0
		fi
		cat "$state"
		exit 0
		;;
	connect)
		target="$2"
		printf '%s device\n' "$target" >> "$state"
		printf 'connected to %s\n' "$target"
		exit 0
		;;
	disconnect)
		target="$2"
		awk -v target="$target" '$1 != target { print }' "$state" > "$state.tmp"
		/usr/bin/mv "$state.tmp" "$state"
		exit 0
		;;
	shell)
		shift
		if [[ "$*" == "reboot -p" ]]; then
			case "$MOCK_ADB_MODE" in
				reboot_refused) exit 1 ;;
				# Android accepts, but before it exits another AVD takes over the serial.
				reboot_swap) printf 'work\n' > "$MOCK_EMULATOR_AVD_FILE"; exit 0 ;;
				# The transport drops during the power-off, so adb reports a failure.
				reboot_drop_fail)
					awk -v serial="$serial" '$1 != serial { print }' "$state" > "$state.tmp"
					/usr/bin/mv "$state.tmp" "$state"
					exit 1
					;;
			esac
			awk -v serial="$serial" '$1 != serial { print }' "$state" > "$state.tmp"
			/usr/bin/mv "$state.tmp" "$state"
			exit 0
		fi
		if [[ "$*" == *"getprop ro.serialno"* ]]; then
			id="$MOCK_DEFAULT_ID"
			while IFS='|' read -r key value; do
				[[ "$key" == "$serial" ]] && id="$value"
			done < "$MOCK_DEVICE_IDS_FILE"
			if [[ "$MOCK_ADB_MODE" == "identity_changes" ]]; then
				if [[ -f "$MOCK_ID_READ_FILE" ]]; then
					id=BAD
				fi
				touch "$MOCK_ID_READ_FILE"
			fi
			printf '%s\n' "$id"
			exit 0
		fi
		if [[ "$*" == *"pidof io.github.jqssun.helium"* ]]; then
			case "$MOCK_TITANIUM_MODE" in
				running) printf '4242\n'; exit 0 ;;
				absent) exit 1 ;;
				transport) printf 'error: device %s transport unavailable\n' "$serial" >&2; exit 1 ;;
			esac
		fi
		if [[ "$*" == *"am start"* ]]; then
			printf '%s\n' "$*" >> "$MOCK_AM_START_LOG"
			# Right after boot the real emulator refused the first browser launch.
			if [[ "$MOCK_EMULATOR_BROWSER_MODE" == late && "$*" == *"com.brave.browser"* ]]; then
				if (( $(grep -c 'com.brave.browser' "$MOCK_AM_START_LOG") < 2 )); then
					printf 'Error type 3\nError: Activity class {com.brave.browser/com.google.android.apps.chrome.Main} does not exist.\n'
					exit 1
				fi
				touch "$MOCK_EMULATOR_BROWSER_RUNNING_FILE"
			fi
			exit 0
		fi
		if [[ "$*" == *"cat /proc/net/unix"* ]]; then
			touch "$MOCK_UNIX_READ_FILE"
			if [[ "$MOCK_EMULATOR_BROWSER_MODE" == late && ! -e "$MOCK_EMULATOR_BROWSER_RUNNING_FILE" ]]; then
				exit 0
			fi
			cat "$MOCK_UNIX_FILE"
			exit 0
		fi
		if [[ "$*" == *"getprop sys.boot_completed"* ]]; then
			awk -v serial="$serial" '$1 == serial && $2 == "device" { found = 1 } END { exit found ? 0 : 1 }' "$state" || exit 1
			if [[ "$MOCK_EMULATOR_MODE" == collision && -s "$MOCK_EMULATOR_PID_FILE" ]]; then
				# Answer only after the losing launch has exited: a booted serial beside a dead launch.
				touch "$MOCK_BOOT_QUERIED_FILE"
				pid="$(cat "$MOCK_EMULATOR_PID_FILE")"
				for _ in {1..100}; do
					stat="$(/usr/bin/ps -o stat= -p "$pid" | /usr/bin/tr -d ' ')"
					[[ -z "$stat" || "$stat" == Z* ]] && break
					/usr/bin/sleep 0.05
				done
			fi
			printf '%s\r\n' "$MOCK_BOOT_COMPLETED"
			exit 0
		fi
		if [[ "$*" == "pm list packages com.brave.browser" ]]; then
			# A fresh AVD has no Brave yet; pm lists only the packages that match and exits 0.
			[[ "$MOCK_EMULATOR_BROWSER_MODE" == uninstalled ]] || printf 'package:com.brave.browser\n'
			exit 0
		fi
		if [[ "$*" == *"pidof com.brave.browser"* ]]; then
			case "$MOCK_EMULATOR_BROWSER_MODE" in
				running) printf '1849\n'; exit 0 ;;
				absent|uninstalled) exit 1 ;;
				late)
					[[ -e "$MOCK_EMULATOR_BROWSER_RUNNING_FILE" ]] || exit 1
					printf '1849\n'
					exit 0
					;;
			esac
		fi
		exit 99
		;;
	emu)
		if ! awk -v serial="$serial" '$1 == serial { found = 1 } END { exit found ? 0 : 1 }' "$state"; then
			printf 'error: device %s not found\n' "$serial" >&2
			exit 1
		fi
		case "$2" in
			avd)
				name="$MOCK_EMULATOR_AVD"
				[[ -s "$MOCK_EMULATOR_AVD_FILE" ]] && name="$(cat "$MOCK_EMULATOR_AVD_FILE")"
				# Models another AVD taking the serial once the DevTools step has read the device sockets.
				if [[ "$MOCK_EMULATOR_SWAP_AFTER_DEVTOOLS" == 1 && -e "$MOCK_UNIX_READ_FILE" ]]; then
					name=work
				fi
				printf '%s\r\nOK\r\n' "$name"
				exit 0
				;;
			kill)
				awk -v serial="$serial" '$1 != serial { print }' "$state" > "$state.tmp"
				/usr/bin/mv "$state.tmp" "$state"
				printf 'OK: killing emulator, bye bye\r\n'
				exit 0
				;;
		esac
		exit 99
		;;
	forward)
		subcommand="$2"
		case "$subcommand" in
			--list)
				[[ "$MOCK_ADB_MODE" == "fail_forward_list" ]] && exit 1
				if [[ "$MOCK_FORWARD_LIST_FAIL_AFTER_TEMP" == "1" && -f "$MOCK_TEMP_FORWARD_CREATED_FILE" ]]; then
					exit 1
				fi
				cat "$MOCK_FORWARD_STATE"
				exit 0
				;;
			--no-rebind)
				local_socket="$3"
				remote="$4"
				if [[ "$local_socket" == "tcp:0" ]]; then
					port="$(cat "$MOCK_NEXT_PORT_FILE")"
					printf '%s\n' "$((port + 1))" > "$MOCK_NEXT_PORT_FILE"
					local_socket="tcp:$port"
					touch "$MOCK_TEMP_FORWARD_CREATED_FILE"
				fi
				if awk -v local_socket="$local_socket" '$2 == local_socket { found = 1 } END { exit found ? 0 : 1 }' "$MOCK_FORWARD_STATE"; then
					exit 1
				fi
				printf '%s %s %s\n' "$serial" "$local_socket" "$remote" >> "$MOCK_FORWARD_STATE"
				[[ "$local_socket" == tcp:* && "$3" == "tcp:0" ]] && printf '%s\n' "$port"
				exit 0
				;;
			--remove)
				local_socket="$3"
				awk -v serial="$serial" -v local_socket="$local_socket" '$1 != serial || $2 != local_socket { print }' "$MOCK_FORWARD_STATE" > "$MOCK_FORWARD_STATE.tmp"
				/usr/bin/mv "$MOCK_FORWARD_STATE.tmp" "$MOCK_FORWARD_STATE"
				exit 0
				;;
		esac
		exit 99
		;;
	pair)
		exit 0
		;;
esac
exit 99
MOCK
chmod +x "$MOCK_BIN/adb"

cat >"$MOCK_BIN/curl" <<'MOCK'
#!/usr/bin/bash
count=0
[[ -s "$MOCK_CURL_COUNT_FILE" ]] && count="$(cat "$MOCK_CURL_COUNT_FILE")"
printf '%s\n' "$((count + 1))" > "$MOCK_CURL_COUNT_FILE"
if [[ "$MOCK_CURL_FAIL" == "1" ]]; then
	exit 22
fi
if [[ "$MOCK_CDP_READY_AFTER" -gt 0 && -s "$MOCK_AM_START_LOG" && "$count" -lt "$MOCK_CDP_READY_AFTER" ]]; then
	exit 22
fi
url=""
for arg in "$@"; do
	[[ "$arg" == http://* ]] && url="$arg"
done
port="$(printf '%s\n' "$url" | sed -n 's#^http://127.0.0.1:\([0-9][0-9]*\)/.*#\1#p')"
remote="$(awk -v local_socket="tcp:$port" '$2 == local_socket { print $3; exit }' "$MOCK_FORWARD_STATE")"
package=""
while IFS='|' read -r key value; do
	[[ "$key" == "$remote" ]] && package="$value"
done < "$MOCK_CDP_MAP_FILE"
[[ -n "$package" ]] || exit 22
printf '{"Android-Package":"%s"}\n' "$package"
MOCK
chmod +x "$MOCK_BIN/curl"

cat >"$MOCK_BIN/tailscale" <<'MOCK'
#!/usr/bin/bash
printf '%s\n' "$*" >> "$MOCK_TAILSCALE_LOG"
case "$1 $2" in
	'status --json')
		[[ -s "$MOCK_TAILSCALE_STATUS_FILE" ]] || exit 1
		cat "$MOCK_TAILSCALE_STATUS_FILE"
		;;
	'ping --c')
		[[ -s "$MOCK_TAILSCALE_PING_FILE" ]] || exit 1
		cat "$MOCK_TAILSCALE_PING_FILE"
		;;
	*) exit 1 ;;
esac
MOCK
chmod +x "$MOCK_BIN/tailscale"

cat >"$MOCK_BIN/python3" <<'MOCK'
#!/usr/bin/bash
if (( $# == 0 )); then
	program="$(cat)"
	[[ "$program" == *'QUERY = "_adb-tls-connect._tcp.local"'* ]] || exit 99
	printf 'discover host=%s\n' "${SCRCPY_MDNS_HOST:-}" >> "$MOCK_MDNS_LOG"
	cat "$MOCK_MDNS_FILE"
	[[ -s "$MOCK_MDNS_FILE" ]]
	exit $?
fi
exec /usr/bin/python3 "$@"
MOCK
chmod +x "$MOCK_BIN/python3"

cat >"$MOCK_BIN/bash" <<'MOCK'
#!/usr/bin/bash
if [[ "$1" == "-c" && "$2" == *"/dev/tcp/"* ]]; then
	printf '%s:%s\n' "$4" "$5" >> "$MOCK_TCP_LOG"
	[[ "$4:$5" == "$MOCK_UNREACHABLE_ENDPOINT" ]] && exit 1
	[[ "$MOCK_TCP_OK" == "1" ]] && exit 0
	exit 1
fi
exec /usr/bin/bash "$@"
MOCK
chmod +x "$MOCK_BIN/bash"

cat >"$MOCK_BIN/scrcpy" <<'MOCK'
#!/usr/bin/bash
count=0
[[ -s "$MOCK_SCRCPY_COUNT_FILE" ]] && count="$(cat "$MOCK_SCRCPY_COUNT_FILE")"
printf '%s\n' "$((count + 1))" > "$MOCK_SCRCPY_COUNT_FILE"
icon='<unset>'
if [[ -v SCRCPY_ICON_DIR ]]; then
	icon="$SCRCPY_ICON_DIR"
fi
printf 'pid=%s\nicon=%s\nargs=%s\n' "$$" "$icon" "$*" >> "$MOCK_SCRCPY_LOG"
case "$MOCK_SCRCPY_MODE" in
	exit0) exit 0 ;;
	exit2) exit 2 ;;
	reconnect_other_route)
		if (( count == 0 )); then
			printf '%s device\n' "$MOCK_OTHER_ROUTE_SERIAL" > "$MOCK_DEVICES_FILE"
			exit 2
		fi
		exit 0
		;;
	window)
		printf '%s\n' "$$" > "$MOCK_SCRCPY_PID_FILE"
		/usr/bin/sleep 1
		exit 0
		;;
	spawn)
		/usr/bin/sleep 1000 &
		child="$!"
		printf '%s\n' "$child" > "$MOCK_SCRCPY_CHILD_PID_FILE"
		printf 'child=%s\n' "$child" >> "$MOCK_SCRCPY_LOG"
		while true; do /usr/bin/sleep 1; done
		;;
	spawn_exit0|spawn_exit1)
		/usr/bin/sleep 1000 &
		printf '%s\n' "$!" > "$MOCK_SCRCPY_CHILD_PID_FILE"
		exit "${MOCK_SCRCPY_MODE#spawn_exit}"
		;;
	long)
		while true; do /usr/bin/sleep 1; done
		;;
	linger)
		# Like scrcpy: after the device goes away, the window stays a moment before it closes.
		while /usr/bin/grep -q '^emulator-5554 ' "$MOCK_DEVICES_FILE"; do /usr/bin/sleep 0.1; done
		/usr/bin/sleep 1
		exit 0
		;;
esac
exit 0
MOCK
chmod +x "$MOCK_BIN/scrcpy"

cat >"$MOCK_BIN/pgrep" <<'MOCK'
#!/usr/bin/bash
# Lists only the test's own mirror when the case names it; otherwise the real pgrep answers.
if [[ -n "${MOCK_PGREP_SCRCPY_FILE:-}" && "$*" == "-x scrcpy" ]]; then
	cat "$MOCK_PGREP_SCRCPY_FILE"
	exit 0
fi
exec /usr/bin/pgrep "$@"
MOCK
chmod +x "$MOCK_BIN/pgrep"

cat >"$MOCK_BIN/hyprctl" <<'MOCK'
#!/usr/bin/bash
printf '%s\n' "$*" >> "$MOCK_HYPR_LOG"
if [[ "$1" == "-i" ]]; then
	shift 2
fi
case "$1" in
	status) exit 0 ;;
	instances)
		if [[ "$MOCK_HYPR_MODE" == "hang" ]]; then
			trap '' TERM
			/usr/bin/sleep 30
		fi
		if [[ "$MOCK_HYPR_MODE" == "none" || "$MOCK_HYPR_MODE" == "hang" ]]; then
			printf '[]\n'
		else
			printf '[{"instance":"mock","time":1}]\n'
		fi
		;;
	clients)
		if [[ "$MOCK_HYPR_MODE" == "block" ]]; then
			/usr/bin/sleep 1000 &
			child="$!"
			printf '%s\n' "$child" > "$MOCK_HYPR_CHILD_PID_FILE"
			while true; do /usr/bin/sleep 1; done
		fi
		if [[ "$MOCK_HYPR_MODE" == "hang" ]]; then
			trap '' TERM
			/usr/bin/sleep 30
		fi
		if [[ -s "$MOCK_SCRCPY_PID_FILE" && "$MOCK_HYPR_MODE" != "none" ]]; then
			printf '[{"pid":%s,"class":"scrcpy","address":"0xabc"}]\n' "$(cat "$MOCK_SCRCPY_PID_FILE")"
		else
			printf '[]\n'
		fi
		;;
	eval)
		# Like hyprctl 0.56: without the Lua config manager the reply is an error text, but the exit status is 0.
		if [[ "$MOCK_HYPR_MODE" == legacy* ]]; then
			printf 'eval is only supported with the lua config manager\n'
			exit 0
		fi
		printf 'ok\n'
		;;
	dispatch)
		printf '%s\n' "$*" >> "$MOCK_HYPR_DISPATCH_LOG"
		# Like hyprctl 0.56: a legacy config rejects a dispatcher with exit status 0, a Lua config with 7.
		if [[ "$MOCK_HYPR_MODE" == legacy_invalid ]]; then
			printf 'Invalid dispatcher\n'
		elif [[ "$MOCK_HYPR_MODE" == legacy* ]]; then
			if [[ "$2" == hl.* ]]; then printf 'Invalid dispatcher\n'; else printf 'ok\n'; fi
		elif [[ "$2" == hl.* ]]; then
			printf 'ok\n'
		else
			printf 'error: [string "return hl.dispatch(%s)"]:1: syntax error\n' "$2"
			exit 7
		fi
		;;
	workspaces)
		cat "$MOCK_HYPR_WORKSPACES_FILE"
		;;
	activeworkspace)
		printf '{"id":%s,"windows":%s}\n' "$MOCK_HYPR_ACTIVE_WORKSPACE" "$MOCK_HYPR_ACTIVE_WINDOWS"
		;;
esac
exit 0
MOCK
chmod +x "$MOCK_BIN/hyprctl"

cat >"$MOCK_BIN/sleep" <<'MOCK'
#!/usr/bin/bash
if [[ "$MOCK_FAST_SLEEP" == "1" ]]; then
	exit 0
fi
exec /usr/bin/sleep "$@"
MOCK
chmod +x "$MOCK_BIN/sleep"

cat >"$MOCK_BIN/mv" <<'MOCK'
#!/usr/bin/bash
if [[ "$MOCK_FAIL_MV" == "1" ]]; then
	exit 1
fi
exec /usr/bin/mv "$@"
MOCK
chmod +x "$MOCK_BIN/mv"

cat >"$MOCK_BIN/agent-browser" <<'MOCK'
#!/usr/bin/bash
printf '%s\n' "$*" >> "$MOCK_AGENT_BROWSER_LOG"
exit 99
MOCK
chmod +x "$MOCK_BIN/agent-browser"

cat >"$MOCK_BIN/emulator" <<'MOCK'
#!/usr/bin/bash
# Read the standard streams before the block below redirects this shell's own stdout.
stdin_target="$(/usr/bin/readlink "/proc/$$/fd/0")"
stdout_target="$(/usr/bin/readlink "/proc/$$/fd/1")"
{
	printf 'args=%s\n' "$*"
	printf 'gpu_env=%s|%s\n' "${VK_DRIVER_FILES:-}" "${DRI_PRIME:-}"
	printf 'qt=%s\n' "${QT_QPA_PLATFORM:-}"
	if [[ "$(/usr/bin/ps -o sid= -p "$$" | /usr/bin/tr -d ' ')" == "$$" ]]; then
		printf 'session_leader=yes\n'
	else
		printf 'session_leader=no\n'
	fi
	printf 'stdin=%s\n' "$stdin_target"
	printf 'stdout=%s\n' "$stdout_target"
	printf 'cwd=%s\n' "$PWD"
	printf 'hypr_dispatch_before_launch=%s\n' "$(tr '\n' ';' < "$MOCK_HYPR_DISPATCH_LOG")"
} >> "$MOCK_EMULATOR_LOG"
case "$MOCK_EMULATOR_MODE" in
	boot)
		printf '%s\n' "$$" > "$MOCK_EMULATOR_PID_FILE"
		printf 'emulator-5554 device\n' >> "$MOCK_DEVICES_FILE"
		exec /usr/bin/sleep "$MOCK_EMULATOR_LIFETIME"
		;;
	crash)
		printf 'FATAL        | mock emulator crashed\n' >&2
		exit 1
		;;
	collision)
		# Another instance owns the serial; this launch loses the console port and exits.
		printf '%s\n' "$$" > "$MOCK_EMULATOR_PID_FILE"
		printf 'emulator-5554 device\n' >> "$MOCK_DEVICES_FILE"
		# Exit only after the wrapper has asked the serial for its boot state.
		for _ in {1..100}; do
			[[ -e "$MOCK_BOOT_QUERIED_FILE" ]] && break
			/usr/bin/sleep 0.05
		done
		printf 'ERROR        | mock console port 5554 is already in use\n' >&2
		exit 1
		;;
esac
exit 99
MOCK
chmod +x "$MOCK_BIN/emulator"

# Only the process listing that looks for an emulator window is faked; the real emulator on this
# host must not leak into the tests. Every other ps call reaches the real ps.
cat >"$MOCK_BIN/ps" <<'MOCK'
#!/usr/bin/bash
if [[ "$*" == "-ww -eo args=" ]]; then
	[[ "${MOCK_PS_MODE:-}" == fail ]] && exit 1
	cat "$MOCK_PS_ARGS_FILE"
	exit 0
fi
exec /usr/bin/ps "$@"
MOCK
chmod +x "$MOCK_BIN/ps"

new_case() {
	CASE_DIR="$TEST_ROOT/$1"
	mkdir -p "$CASE_DIR/config/agent-android"
	export XDG_CONFIG_HOME="$CASE_DIR/config"
	export MOCK_DEVICES_FILE="$CASE_DIR/devices"
	export MOCK_DEVICE_IDS_FILE="$CASE_DIR/device-ids"
	export MOCK_ID_READ_FILE="$CASE_DIR/identity-read"
	export MOCK_FORWARD_STATE="$CASE_DIR/forwards"
	export MOCK_CDP_MAP_FILE="$CASE_DIR/cdp-map"
	export MOCK_UNIX_FILE="$CASE_DIR/unix"
	export MOCK_NEXT_PORT_FILE="$CASE_DIR/next-port"
	export MOCK_ADB_LOG="$CASE_DIR/adb.log"
	export MOCK_AM_START_LOG="$CASE_DIR/am-start.log"
	export MOCK_TAILSCALE_STATUS_FILE="$CASE_DIR/tailscale.json"
	export MOCK_TAILSCALE_PING_FILE="$CASE_DIR/tailscale-ping"
	export MOCK_TAILSCALE_LOG="$CASE_DIR/tailscale.log"
	export MOCK_MDNS_FILE="$CASE_DIR/mdns"
	export MOCK_MDNS_LOG="$CASE_DIR/mdns.log"
	export MOCK_TCP_LOG="$CASE_DIR/tcp.log"
	export MOCK_UNREACHABLE_ENDPOINT=""
	export MOCK_CURL_COUNT_FILE="$CASE_DIR/curl.count"
	export MOCK_CURL_FAIL=0
	export MOCK_CDP_READY_AFTER=0
	export MOCK_FORWARD_LIST_FAIL_AFTER_TEMP=0
	export MOCK_TEMP_FORWARD_CREATED_FILE="$CASE_DIR/temp-forward-created"
	export MOCK_SCRCPY_COUNT_FILE="$CASE_DIR/scrcpy.count"
	export MOCK_SCRCPY_LOG="$CASE_DIR/scrcpy.log"
	export MOCK_SCRCPY_PID_FILE="$CASE_DIR/scrcpy.pid"
	export MOCK_SCRCPY_CHILD_PID_FILE="$CASE_DIR/scrcpy-child.pid"
	export MOCK_HYPR_LOG="$CASE_DIR/hypr.log"
	export MOCK_HYPR_DISPATCH_LOG="$CASE_DIR/hypr-dispatch.log"
	export MOCK_HYPR_CHILD_PID_FILE="$CASE_DIR/hypr-child.pid"
	export MOCK_AGENT_BROWSER_LOG="$CASE_DIR/agent-browser.log"
	export MOCK_FORBIDDEN_LOG="$CASE_DIR/forbidden.log"
	export MOCK_TCP_OK=1
	export MOCK_DEFAULT_ID=GOOD
	export MOCK_TITANIUM_MODE=running
	export MOCK_ADB_MODE=normal
	export MOCK_SCRCPY_MODE=exit0
	export MOCK_OTHER_ROUTE_SERIAL=""
	export MOCK_HYPR_MODE=none
	export MOCK_FAST_SLEEP=1
	export MOCK_FAIL_MV=0
	export MOCK_ADB_SERIAL_LOG="$CASE_DIR/adb-serial.log"
	export MOCK_EMULATOR_LOG="$CASE_DIR/emulator.log"
	export MOCK_EMULATOR_PID_FILE="$CASE_DIR/emulator.pid"
	export MOCK_EMULATOR_MODE=boot
	export MOCK_EMULATOR_AVD=daily
	export MOCK_EMULATOR_SWAP_AFTER_DEVTOOLS=0
	export MOCK_UNIX_READ_FILE="$CASE_DIR/unix-read"
	export MOCK_PS_ARGS_FILE="$CASE_DIR/ps-args"
	export MOCK_HYPR_WORKSPACES_FILE="$CASE_DIR/hypr-workspaces.json"
	export MOCK_HYPR_ACTIVE_WORKSPACE=1 MOCK_HYPR_ACTIVE_WINDOWS=1
	unset MOCK_PGREP_SCRCPY_FILE MOCK_PS_MODE || true
	export MOCK_EMULATOR_AVD_FILE="$CASE_DIR/avd-name"
	export MOCK_BOOT_QUERIED_FILE="$CASE_DIR/boot-queried"
	export MOCK_EMULATOR_LIFETIME=5
	export MOCK_BOOT_COMPLETED=1
	export MOCK_EMULATOR_BROWSER_MODE=running
	export MOCK_EMULATOR_BROWSER_RUNNING_FILE="$CASE_DIR/browser-running"
	export ANDROID_SDK_ROOT="$CASE_DIR/sdk"
	# The GPUs and Vulkan drivers that the emulator launch looks at; a case adds them with fake_gpus.
	export AGENT_ANDROID_DRM_DIR="$CASE_DIR/drm" AGENT_ANDROID_VULKAN_ICD_DIR="$CASE_DIR/icd"
	mkdir -p "$AGENT_ANDROID_DRM_DIR" "$AGENT_ANDROID_VULKAN_ICD_DIR"
	export XDG_STATE_HOME="$CASE_DIR/state"
	# The emulator lock and the MetaMask password file live under HOME and XDG_DATA_HOME: keep both inside the case.
	export HOME="$CASE_DIR/home"
	export XDG_DATA_HOME="$CASE_DIR/data"
	mkdir -p "$HOME" "$XDG_DATA_HOME"
	export PATH="$MOCK_BIN:/usr/bin:/bin"
	unset SCRCPY_ICON_DIR HYPRLAND_INSTANCE_SIGNATURE ANDROID_HOME QT_QPA_PLATFORM || true
	: > "$MOCK_DEVICES_FILE"
	: > "$MOCK_DEVICE_IDS_FILE"
	: > "$MOCK_FORWARD_STATE"
	: > "$MOCK_CDP_MAP_FILE"
	: > "$MOCK_UNIX_FILE"
	echo 39000 > "$MOCK_NEXT_PORT_FILE"
	: > "$MOCK_ADB_LOG"
	: > "$MOCK_AM_START_LOG"
	: > "$MOCK_TAILSCALE_STATUS_FILE"
	: > "$MOCK_TAILSCALE_PING_FILE"
	: > "$MOCK_TAILSCALE_LOG"
	: > "$MOCK_MDNS_FILE"
	: > "$MOCK_MDNS_LOG"
	: > "$MOCK_TCP_LOG"
	: > "$MOCK_CURL_COUNT_FILE"
	rm -f "$MOCK_TEMP_FORWARD_CREATED_FILE"
	: > "$MOCK_SCRCPY_COUNT_FILE"
	: > "$MOCK_SCRCPY_LOG"
	: > "$MOCK_SCRCPY_PID_FILE"
	: > "$MOCK_SCRCPY_CHILD_PID_FILE"
	: > "$MOCK_HYPR_LOG"
	: > "$MOCK_HYPR_DISPATCH_LOG"
	: > "$MOCK_HYPR_CHILD_PID_FILE"
	: > "$MOCK_AGENT_BROWSER_LOG"
	: > "$MOCK_FORBIDDEN_LOG"
	: > "$MOCK_ADB_SERIAL_LOG"
	: > "$MOCK_EMULATOR_LOG"
	: > "$MOCK_EMULATOR_PID_FILE"
	: > "$MOCK_PS_ARGS_FILE"
	printf '[]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	rm -f "$MOCK_EMULATOR_BROWSER_RUNNING_FILE" "$MOCK_BOOT_QUERIED_FILE" "$MOCK_UNIX_READ_FILE"
	mkdir -p "$ANDROID_SDK_ROOT/emulator"
	ln -s "$MOCK_BIN/emulator" "$ANDROID_SDK_ROOT/emulator/emulator"
}

write_pinned_config() {
	cat >"$XDG_CONFIG_HOME/agent-android/config" <<'EOF'
PHONE_LAST_SERIAL=10.0.0.2:5555
PHONE_PORT=5555
PHONE_LAN_HOST=10.0.0.2
PHONE_TAILSCALE_DNS=
PHONE_TAILSCALE_IP=
PHONE_ANDROID_SERIAL=GOOD
EOF
}

enable_cdp_package() {
	printf 'localabstract:chrome_devtools_remote|io.github.jqssun.helium\n' > "$MOCK_CDP_MAP_FILE"
}

run_script() {
	LAST_RC=0
	: > "$CASE_DIR/stdout"
	: > "$CASE_DIR/stderr"
	/usr/bin/bash "$SCRIPT" "$@" > "$CASE_DIR/stdout" 2> "$CASE_DIR/stderr" || LAST_RC=$?
}

run_script_input() {
	local input="$1"
	shift
	LAST_RC=0
	: > "$CASE_DIR/stdout"
	: > "$CASE_DIR/stderr"
	printf '%s' "$input" | /usr/bin/bash "$SCRIPT" "$@" > "$CASE_DIR/stdout" 2> "$CASE_DIR/stderr" || LAST_RC=$?
}

# script(1) gives the wrapper a terminal on stdin; the bare command asks for a target only then.
# The terminal merges stdout and stderr into one file.
run_script_tty() {
	local input="$1"
	LAST_RC=0
	: > "$CASE_DIR/stdout"
	printf '%s' "$input" | /usr/bin/script -qefc "/usr/bin/bash $(printf '%q' "$SCRIPT")" /dev/null > "$CASE_DIR/stdout" 2>&1 || LAST_RC=$?
}

enable_emulator_cdp() {
	printf 'localabstract:chrome_devtools_remote|com.brave.browser\n' > "$MOCK_CDP_MAP_FILE"
	printf '000000000000 00000002 00000000 0001 01 12345 @chrome_devtools_remote\n' > "$MOCK_UNIX_FILE"
}

# fake_gpus VENDOR_ID... [-- ICD_FILE...]: the PCI vendors of the host's GPUs and its Vulkan driver files.
fake_gpus() {
	local n=0
	while (( $# > 0 )) && [[ "$1" != -- ]]; do
		mkdir -p "$AGENT_ANDROID_DRM_DIR/card$n/device"
		printf '%s\n' "$1" > "$AGENT_ANDROID_DRM_DIR/card$n/device/vendor"
		n=$((n + 1))
		shift
	done
	(( $# > 0 )) && shift
	while (( $# > 0 )); do
		printf '{}\n' > "$AGENT_ANDROID_VULKAN_ICD_DIR/$1"
		shift
	done
}

stop_mock_emulator() {
	[[ -s "$MOCK_EMULATOR_PID_FILE" ]] || return 0
	/usr/bin/kill "$(cat "$MOCK_EMULATOR_PID_FILE")" 2>/dev/null || true
}

test_bootstrap_required() {
	new_case bootstrap
	run_script connect
	assert_eq 4 "$LAST_RC" 'fresh automatic connect must require explicit bootstrap'
	assert_contains "$CASE_DIR/stderr" 'Automatic discovery is disabled until this phone is pinned'
	assert_not_contains "$MOCK_ADB_LOG" 'connect '
	assert_empty "$MOCK_TAILSCALE_LOG"
}

test_explicit_bootstrap_and_atomic_config() {
	new_case explicit-bootstrap
	enable_cdp_package
	cat >"$XDG_CONFIG_HOME/agent-android/config" <<'EOF'
# preserve this comment
UNRELATED_SETTING=keep-me
EOF
	run_script connect 192.168.1.5:5555
	assert_eq 0 "$LAST_RC" 'explicit bootstrap should connect'
	assert_eq 'Ready: 192.168.1.5:5555' "$(cat "$CASE_DIR/stdout")" 'connect stdout'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'UNRELATED_SETTING=keep-me'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" '# preserve this comment'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_ANDROID_SERIAL=GOOD'
	assert_contains "$MOCK_ADB_LOG" 'forward --no-rebind tcp:9223 localabstract:chrome_devtools_remote'
	[[ -z "$(find "$XDG_CONFIG_HOME/agent-android" -name 'config.tmp.*' -print -quit)" ]] || fail 'temporary config file remained'
}

test_cdp_occupied_unrelated() {
	new_case cdp-occupied
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	printf '10.0.0.2:5555 tcp:9223 tcp:9999\n' > "$MOCK_FORWARD_STATE"
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'occupied CDP port must not break ADB connect'
	assert_eq '10.0.0.2:5555 tcp:9223 tcp:9999' "$(cat "$MOCK_FORWARD_STATE")" 'unrelated forward preserved'
	assert_not_contains "$MOCK_ADB_LOG" 'forward --remove tcp:9223'
	assert_not_contains "$MOCK_ADB_LOG" 'forward --no-rebind tcp:9223'
}

test_cdp_fixed_port_owned_by_other_serial() {
	new_case cdp-other-serial
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	printf 'other-phone:5555 tcp:9223 localabstract:chrome_devtools_remote\n' > "$MOCK_FORWARD_STATE"
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'different-device fixed-port conflict must remain optional'
	assert_eq 'other-phone:5555 tcp:9223 localabstract:chrome_devtools_remote' "$(cat "$MOCK_FORWARD_STATE")" 'different-device forward preserved'
	assert_not_contains "$MOCK_FORWARD_STATE" '10.0.0.2:5555 tcp:9223'
	assert_empty "$MOCK_FORBIDDEN_LOG"
}

test_cdp_existing_correct_and_mismatch() {
	new_case cdp-existing-correct
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	printf '10.0.0.2:5555 tcp:9223 localabstract:chrome_devtools_remote\n' > "$MOCK_FORWARD_STATE"
	enable_cdp_package
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'correct existing CDP forward should be reused'
	assert_not_contains "$MOCK_ADB_LOG" 'forward --no-rebind tcp:9223'

	new_case cdp-existing-fallback
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	printf '10.0.0.2:5555 tcp:9223 localabstract:chrome_devtools_remote_123\n' > "$MOCK_FORWARD_STATE"
	printf 'localabstract:chrome_devtools_remote_123|io.github.jqssun.helium\n' > "$MOCK_CDP_MAP_FILE"
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'correct existing fallback CDP forward should be reused'
	assert_not_contains "$MOCK_ADB_LOG" 'forward --no-rebind tcp:9223'

	new_case cdp-existing-mismatch
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	printf '10.0.0.2:5555 tcp:9223 localabstract:chrome_devtools_remote\n' > "$MOCK_FORWARD_STATE"
	cat >"$MOCK_CDP_MAP_FILE" <<'EOF'
localabstract:chrome_devtools_remote|com.android.chrome
localabstract:chrome_devtools_remote_999|com.android.chrome
localabstract:chrome_devtools_remote_123|io.github.jqssun.helium
EOF
	cat >"$MOCK_UNIX_FILE" <<'EOF'
000000000000 00000002 00000000 0001 01 12345 @chrome_devtools_remote
000000000000 00000002 00000000 0001 01 12346 @chrome_devtools_remote_999
000000000000 00000002 00000000 0001 01 12347 @chrome_devtools_remote_123
EOF
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'mismatched existing CDP must remain optional'
	assert_eq '10.0.0.2:5555 tcp:9223 localabstract:chrome_devtools_remote' "$(cat "$MOCK_FORWARD_STATE")" 'mismatched existing forward preserved'
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:39000'
	assert_contains "$MOCK_ADB_LOG" 'forward --no-rebind tcp:0 localabstract:chrome_devtools_remote_123'
	assert_contains "$MOCK_ADB_LOG" 'forward --remove tcp:39000'
}

test_cdp_fallback_after_created_shared() {
	new_case cdp-fallback
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	cat >"$MOCK_CDP_MAP_FILE" <<'EOF'
localabstract:chrome_devtools_remote|com.android.chrome
localabstract:chrome_devtools_remote_999|com.android.chrome
localabstract:chrome_devtools_remote_123|io.github.jqssun.helium
EOF
	cat >"$MOCK_UNIX_FILE" <<'EOF'
000000000000 00000002 00000000 0001 01 12345 @chrome_devtools_remote
000000000000 00000002 00000000 0001 01 12346 @chrome_devtools_remote_999
000000000000 00000002 00000000 0001 01 12346 @chrome_devtools_remote_123
EOF
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'fallback Titanium CDP socket should be selected'
	assert_eq '10.0.0.2:5555 tcp:9223 localabstract:chrome_devtools_remote_123' "$(cat "$MOCK_FORWARD_STATE")" 'fixed forward should target verified fallback'
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:39000'
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:39001'
	assert_contains "$MOCK_ADB_LOG" 'forward --remove tcp:9223'
	assert_contains "$MOCK_ADB_LOG" 'forward --remove tcp:39000'
	assert_contains "$MOCK_ADB_LOG" 'forward --remove tcp:39001'
}

test_cdp_inaccessible_optional() {
	new_case cdp-inaccessible
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'inaccessible optional CDP must not break ADB connect'
	assert_empty "$MOCK_FORWARD_STATE"
	assert_contains "$CASE_DIR/stderr" 'CDP is unverified'
}

test_cdp_delayed_readiness_after_launch() {
	new_case cdp-delayed-readiness
	enable_cdp_package
	export MOCK_TITANIUM_MODE=absent
	export MOCK_CDP_READY_AFTER=3
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'delayed Titanium CDP readiness should be retried'
	assert_eq '10.0.0.2:5555 tcp:9223 localabstract:chrome_devtools_remote' "$(cat "$MOCK_FORWARD_STATE")" 'delayed ready endpoint should keep fixed forward'
	assert_contains "$MOCK_AM_START_LOG" 'am start -n io.github.jqssun.helium/com.google.android.apps.chrome.Main'
	count="$(cat "$MOCK_CURL_COUNT_FILE")"
	(( count >= 4 )) || fail 'CDP readiness was not retried after Titanium launch'
}

test_ephemeral_forward_failure_cleanup() {
	new_case ephemeral-forward-failure
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	cat >"$MOCK_CDP_MAP_FILE" <<'EOF'
localabstract:chrome_devtools_remote|com.android.chrome
localabstract:chrome_devtools_remote_123|com.android.chrome
EOF
	cat >"$MOCK_UNIX_FILE" <<'EOF'
000000000000 00000002 00000000 0001 01 12345 @chrome_devtools_remote
000000000000 00000002 00000000 0001 01 12346 @chrome_devtools_remote_123
EOF
	export MOCK_FORWARD_LIST_FAIL_AFTER_TEMP=1
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'temporary forward failure should remain optional'
	assert_empty "$MOCK_FORWARD_STATE"
	assert_contains "$MOCK_ADB_LOG" 'forward --no-rebind tcp:0 localabstract:chrome_devtools_remote_123'
	assert_contains "$MOCK_ADB_LOG" 'forward --remove tcp:39000'
}

test_identity_preexisting_and_new_transport() {
	new_case identity-preexisting
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|BAD\n' > "$MOCK_DEVICE_IDS_FILE"
	run_script connect 10.0.0.2:5555
	assert_eq 1 "$LAST_RC" 'wrong pre-existing identity must be rejected'
	assert_eq '10.0.0.2:5555 device' "$(cat "$MOCK_DEVICES_FILE")" 'pre-existing transport preserved'
	assert_not_contains "$MOCK_ADB_LOG" 'disconnect 10.0.0.2:5555'

	new_case identity-new
	write_pinned_config
	printf '10.0.0.2:5555|BAD\n' > "$MOCK_DEVICE_IDS_FILE"
	run_script connect 10.0.0.2:5555
	assert_eq 1 "$LAST_RC" 'wrong new identity must be rejected'
	assert_empty "$MOCK_DEVICES_FILE"
	assert_contains "$MOCK_ADB_LOG" 'disconnect 10.0.0.2:5555'
}

test_identity_changes_before_save() {
	local command
	for command in explicit automatic; do
		new_case "identity-changes-$command"
		write_pinned_config
		cp "$XDG_CONFIG_HOME/agent-android/config" "$CASE_DIR/config-before"
		printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
		export MOCK_ADB_MODE=identity_changes
		if [[ "$command" == explicit ]]; then
			run_script connect 10.0.0.2:5555
		else
			run_script connect
		fi
		assert_eq 3 "$LAST_RC" 'an identity change must prevent saving the endpoint'
		cmp -s "$CASE_DIR/config-before" "$XDG_CONFIG_HOME/agent-android/config" || fail 'identity change overwrote the pinned configuration'
		assert_contains "$CASE_DIR/stderr" 'does not match saved phone'
		assert_empty "$MOCK_AM_START_LOG"
		assert_empty "$MOCK_FORWARD_STATE"
		assert_empty "$CASE_DIR/stdout"
	done
}

test_tailscale_metadata_identity() {
	new_case tailscale-metadata
	cat >"$XDG_CONFIG_HOME/agent-android/config" <<'EOF'
PHONE_LAST_SERIAL=old.ts:5555
PHONE_PORT=5555
PHONE_LAN_HOST=
PHONE_TAILSCALE_DNS=old.ts
PHONE_TAILSCALE_IP=100.64.0.1
PHONE_ANDROID_SERIAL=GOOD
EOF
	cat >"$MOCK_TAILSCALE_STATUS_FILE" <<'EOF'
{"Peer":{"wrong":{"OS":"android","DNSName":"wrong.ts.","TailscaleIPs":["100.64.0.2"],"Online":true},"renamed":{"OS":"android","DNSName":"renamed.ts.","TailscaleIPs":["100.64.0.3"],"Online":true}}}
EOF
	cat >"$MOCK_DEVICE_IDS_FILE" <<'EOF'
old.ts:5555|BAD
wrong.ts:5555|BAD
100.64.0.2:5555|BAD
renamed.ts:5555|GOOD
100.64.0.3:5555|GOOD
EOF
	enable_cdp_package
	run_script connect
	assert_eq 0 "$LAST_RC" 'configured identity should survive Tailscale metadata changes'
	assert_eq 'Ready: renamed.ts:5555' "$(cat "$CASE_DIR/stdout")" 'renamed preferred endpoint selected'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_LAST_SERIAL=renamed.ts:5555'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_TAILSCALE_DNS=renamed.ts'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_ANDROID_SERIAL=GOOD'
}

test_cached_lan_reconnect_before_discovery() {
	new_case cached-lan-reconnect
	write_pinned_config
	enable_cdp_package
	run_script connect
	assert_eq 0 "$LAST_RC" 'cached LAN endpoint should reconnect'
	assert_eq 'Ready: 10.0.0.2:5555' "$(cat "$CASE_DIR/stdout")" 'cached LAN endpoint selected'
	assert_empty "$MOCK_TAILSCALE_LOG"
	assert_empty "$MOCK_MDNS_LOG"
}

test_mdns_changed_address_and_port() {
	new_case mdns-changed-address
	write_pinned_config
	enable_cdp_package
	export MOCK_UNREACHABLE_ENDPOINT=10.0.0.2:5555
	printf '10.0.1.9\t47000\n' > "$MOCK_MDNS_FILE"
	run_script connect
	assert_eq 0 "$LAST_RC" 'mDNS should recover a changed IP and port'
	assert_eq 'Ready: 10.0.1.9:47000' "$(cat "$CASE_DIR/stdout")" 'fresh local endpoint selected'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_LAN_HOST=10.0.1.9'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_PORT=47000'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_ANDROID_SERIAL=GOOD'
	assert_contains "$MOCK_MDNS_LOG" 'discover host=10.0.0.2'
	assert_empty "$MOCK_TAILSCALE_LOG"
	assert_not_contains "$MOCK_ADB_LOG" 'pair '
}

test_local_route_rejects_other_phone_and_tailscale() {
	new_case local-route-identity
	write_pinned_config
	enable_cdp_package
	printf 'PHONE_TAILSCALE_IP=100.64.0.3\n' >> "$XDG_CONFIG_HOME/agent-android/config"
	printf '100.64.0.3:5555 device\n' > "$MOCK_DEVICES_FILE"
	export MOCK_UNREACHABLE_ENDPOINT=10.0.0.2:5555
	printf '10.0.1.8\t47000\n10.0.1.9\t47000\n' > "$MOCK_MDNS_FILE"
	printf '10.0.1.8:47000|BAD\n' > "$MOCK_DEVICE_IDS_FILE"
	run_script connect --local
	assert_eq 0 "$LAST_RC" 'local mode should find the pinned phone, not another device'
	assert_eq 'Ready: 10.0.1.9:47000' "$(cat "$CASE_DIR/stdout")" 'local mode must not reuse the existing Tailscale transport'
	assert_contains "$MOCK_ADB_LOG" 'disconnect 10.0.1.8:47000'
	assert_contains "$MOCK_DEVICES_FILE" '100.64.0.3:5555 device'
	assert_empty "$MOCK_TAILSCALE_LOG"

	new_case local-route-no-fallback
	write_pinned_config
	export MOCK_UNREACHABLE_ENDPOINT=10.0.0.2:5555
	run_script connect --local
	assert_eq 1 "$LAST_RC" 'local mode should fail when no local phone is available'
	assert_empty "$MOCK_TAILSCALE_LOG"
	assert_empty "$CASE_DIR/stdout"
}

test_tailscale_route_skips_local() {
	new_case tailscale-route
	write_pinned_config
	enable_cdp_package
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	cat >"$MOCK_TAILSCALE_STATUS_FILE" <<'EOF'
{"Peer":{"phone":{"OS":"android","DNSName":"phone.ts.","TailscaleIPs":["100.64.0.3"],"Online":true}}}
EOF
	run_script connect --tailscale
	assert_eq 0 "$LAST_RC" 'Tailscale mode should connect through the tailnet'
	assert_eq 'Ready: phone.ts:5555' "$(cat "$CASE_DIR/stdout")" 'Tailscale mode must not reuse the existing LAN transport'
	assert_empty "$MOCK_MDNS_LOG"
	assert_not_contains "$MOCK_TCP_LOG" '10.0.0.2:5555'
	assert_not_contains "$MOCK_TAILSCALE_LOG" 'ping '

	new_case tailscale-route-no-fallback
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	run_script connect --tailscale
	assert_eq 1 "$LAST_RC" 'Tailscale mode should fail rather than use an existing LAN transport'
	assert_empty "$MOCK_MDNS_LOG"
	assert_empty "$MOCK_TCP_LOG"
	assert_empty "$CASE_DIR/stdout"
}

test_route_option_validation_and_reconnect() {
	new_case conflicting-routes
	run_script connect --local --tailscale
	assert_eq 2 "$LAST_RC" 'conflicting routes must be rejected'
	assert_empty "$MOCK_ADB_LOG"
	run_script connect --local 10.0.0.2:5555
	assert_eq 2 "$LAST_RC" 'manual endpoints and forced routes must be mutually exclusive'
	assert_empty "$MOCK_ADB_LOG"
	run_script connect --unknown
	assert_eq 2 "$LAST_RC" 'unknown options must not become connection endpoints'
	assert_empty "$MOCK_ADB_LOG"

	new_case local-route-reconnect
	write_pinned_config
	enable_cdp_package
	export MOCK_SCRCPY_MODE=exit2
	run_script --local
	assert_eq 2 "$LAST_RC" 'top-level local mode should retain the reconnect limit'
	assert_eq 13 "$(grep -c 'pid=' "$MOCK_SCRCPY_LOG")" 'local mode must apply to the initial run and all reconnects'
	assert_empty "$MOCK_TAILSCALE_LOG"
}

test_route_survives_opposite_transport_on_reconnect() {
	local route expected
	for route in local tailscale; do
		new_case "reconnect-other-route-$route"
		write_pinned_config
		enable_cdp_package
		cat >>"$XDG_CONFIG_HOME/agent-android/config" <<'EOF'
PHONE_TAILSCALE_DNS=phone.ts
PHONE_TAILSCALE_IP=100.64.0.3
EOF
		export MOCK_SCRCPY_MODE=reconnect_other_route
		if [[ "$route" == local ]]; then
			expected=10.0.0.2:5555
			export MOCK_OTHER_ROUTE_SERIAL=phone.ts:5555
		else
			expected=phone.ts:5555
			export MOCK_OTHER_ROUTE_SERIAL=10.0.0.2:5555
		fi
		run_script start "--$route"
		assert_eq 0 "$LAST_RC" 'the forced route should reconnect successfully'
		assert_eq 2 "$(grep -c "args=--serial $expected " "$MOCK_SCRCPY_LOG")" 'the forced route must survive the disconnect'
		assert_contains "$MOCK_DEVICES_FILE" "$MOCK_OTHER_ROUTE_SERIAL device"
	done
}

test_mdns_protocol() {
	/usr/bin/python3 "$TEST_DIR/test-mdns.py" "$SCRIPT"
}

test_pinned_lan_preserves_tailscale_metadata() {
	new_case pinned-lan
	cat >"$XDG_CONFIG_HOME/agent-android/config" <<'EOF'
PHONE_LAST_SERIAL=10.0.0.2:5555
PHONE_PORT=5555
PHONE_LAN_HOST=10.0.0.2
PHONE_TAILSCALE_DNS=renamed.ts
PHONE_TAILSCALE_IP=100.64.0.3
PHONE_ANDROID_SERIAL=GOOD
EOF
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	printf '10.0.0.2:5555|GOOD\n' > "$MOCK_DEVICE_IDS_FILE"
	cat >"$MOCK_TAILSCALE_STATUS_FILE" <<'EOF'
{"Peer":{"unrelated":{"OS":"android","DNSName":"wrong.ts.","TailscaleIPs":["100.64.0.2"],"Online":true},"preferred":{"OS":"android","DNSName":"renamed.ts.","TailscaleIPs":["100.64.0.3"],"Online":true}}}
EOF
	printf 'pong via 10.0.0.2:41641\n' > "$MOCK_TAILSCALE_PING_FILE"
	enable_cdp_package
	run_script connect
	assert_eq 0 "$LAST_RC" 'pinned LAN connection should succeed with unrelated Tailscale peers'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_TAILSCALE_DNS=renamed.ts'
	assert_contains "$XDG_CONFIG_HOME/agent-android/config" 'PHONE_TAILSCALE_IP=100.64.0.3'
	# An identity-verified existing transport must not wait for network discovery.
	assert_empty "$MOCK_TAILSCALE_LOG"
	assert_empty "$MOCK_AGENT_BROWSER_LOG"
	assert_empty "$MOCK_FORBIDDEN_LOG"
}

test_titanium_absent_present_transport() {
	new_case titanium-running
	enable_cdp_package
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'running Titanium should be accepted'
	assert_empty "$MOCK_AM_START_LOG"

	new_case titanium-absent
	enable_cdp_package
	export MOCK_TITANIUM_MODE=absent
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'absent Titanium should be launched'
	assert_contains "$MOCK_AM_START_LOG" 'am start -n io.github.jqssun.helium/com.google.android.apps.chrome.Main'

	new_case titanium-transport
	enable_cdp_package
	export MOCK_TITANIUM_MODE=transport
	run_script connect 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'Titanium transport failure remains optional'
	assert_empty "$MOCK_AM_START_LOG"
	assert_contains "$CASE_DIR/stderr" 'leaving the browser untouched'
}

test_config_write_failure() {
	new_case config-failure
	cat >"$XDG_CONFIG_HOME/agent-android/config" <<'EOF'
UNRELATED_SETTING=unchanged
EOF
	export MOCK_FAIL_MV=1
	run_script connect 10.0.0.2:5555
	assert_eq 3 "$LAST_RC" 'config write failure must propagate'
	assert_empty "$CASE_DIR/stdout"
	assert_eq 'UNRELATED_SETTING=unchanged' "$(cat "$XDG_CONFIG_HOME/agent-android/config")" 'failed atomic write must preserve old config'
	[[ -z "$(find "$XDG_CONFIG_HOME/agent-android" -name 'config.tmp.*' -print -quit)" ]] || fail 'failed config write left temporary file'
}

test_status_forward_failure() {
	new_case status-forward-failure
	write_pinned_config
	export MOCK_ADB_MODE=fail_forward_list
	run_script status
	assert_eq 1 "$LAST_RC" 'status must report incomplete inspection as failure'
	assert_contains "$CASE_DIR/stderr" 'Could not inspect ADB forwards'
}

test_status_separates_unverified_addresses() {
	new_case status-unrelated-peer
	write_pinned_config
	cp "$XDG_CONFIG_HOME/agent-android/config" "$CASE_DIR/config-before"
	cat >"$MOCK_TAILSCALE_STATUS_FILE" <<'EOF'
{"Peer":{"other":{"OS":"android","DNSName":"other.ts.","TailscaleIPs":["100.64.0.9"],"Online":true}}}
EOF
	printf 'pong via 10.0.0.99:41641\n' > "$MOCK_TAILSCALE_PING_FILE"
	run_script status
	assert_eq 0 "$LAST_RC" 'status should display saved and discovered data'
	sed '/^Unverified network discovery/,$d' "$CASE_DIR/stdout" > "$CASE_DIR/saved-status"
	assert_contains "$CASE_DIR/saved-status" '10.0.0.2'
	assert_not_contains "$CASE_DIR/saved-status" 'other.ts'
	assert_not_contains "$CASE_DIR/saved-status" '10.0.0.99'
	sed -n '/^Unverified network discovery/,/^ADB devices/p' "$CASE_DIR/stdout" > "$CASE_DIR/discovered-status"
	assert_contains "$CASE_DIR/discovered-status" 'other.ts'
	assert_contains "$CASE_DIR/discovered-status" '10.0.0.99'
	cmp -s "$CASE_DIR/config-before" "$XDG_CONFIG_HOME/agent-android/config" || fail 'status changed the saved configuration'
}

test_pair_bootstrap_instructions() {
	new_case pair-instructions
	run_script pair 10.0.0.2:37000 123456
	assert_eq 0 "$LAST_RC" 'pairing should succeed'
	assert_contains "$CASE_DIR/stdout" 'agent-android connect IP:PORT'
}

test_phone_only_audio() {
	new_case phone-only-audio
	enable_cdp_package
	run_script start 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'phone-only mirror should start'
	assert_contains "$MOCK_SCRCPY_LOG" '--no-audio'
}

test_exactly_twelve_reconnect_attempts() {
	new_case reconnect-twelve
	enable_cdp_package
	export MOCK_SCRCPY_MODE=exit2
	run_script start 10.0.0.2:5555
	assert_eq 2 "$LAST_RC" 'reconnect window should expire with scrcpy disconnects'
	count="$(grep -F -c 'Reconnect attempt ' "$CASE_DIR/stderr" || true)"
	assert_eq 12 "$count" 'configured reconnect count'
	assert_contains "$CASE_DIR/stderr" 'Reconnect attempt 12/12'
	assert_not_contains "$CASE_DIR/stderr" 'Reconnect attempt 13/'
	count="$(grep -F -c 'pid=' "$MOCK_SCRCPY_LOG" || true)"
	assert_eq 13 "$count" 'initial run plus twelve reconnect resolutions'
	count="$(grep -F -c -- '--no-audio' "$MOCK_SCRCPY_LOG" || true)"
	assert_eq 13 "$count" 'phone-only audio must also apply after reconnecting'
}

test_normal_exit_descendant_cleanup() {
	local expected_rc child attempt survived
	for expected_rc in 0 1; do
		new_case "normal-exit-cleanup-$expected_rc"
		enable_cdp_package
		export MOCK_SCRCPY_MODE="spawn_exit$expected_rc"
		run_script start 10.0.0.2:5555
		[[ -s "$MOCK_SCRCPY_CHILD_PID_FILE" ]] || fail 'scrcpy descendant was not started'
		child="$(cat "$MOCK_SCRCPY_CHILD_PID_FILE")"
		for attempt in {1..50}; do
			kill -0 "$child" 2>/dev/null || break
			/usr/bin/sleep 0.02
		done
		survived=0
		if kill -0 "$child" 2>/dev/null; then
			survived=1
			# Clean the failing fixture before reporting a regression.
			/usr/bin/kill -TERM "$child"
		fi
		assert_eq 0 "$survived" 'an owned descendant survived normal scrcpy completion'
		assert_eq "$expected_rc" "$LAST_RC" 'cleanup must preserve the scrcpy exit status'
	done
}

test_child_cleanup_and_unrelated_process() {
	new_case child-cleanup
	enable_cdp_package
	export MOCK_SCRCPY_MODE=spawn
	/usr/bin/sleep 1000 &
	unrelated="$!"
	/usr/bin/bash "$SCRIPT" start 10.0.0.2:5555 > "$CASE_DIR/stdout" 2> "$CASE_DIR/stderr" &
	parent="$!"
	for attempt in {1..100}; do
		[[ -s "$MOCK_SCRCPY_CHILD_PID_FILE" ]] && break
		/usr/bin/sleep 0.05
	done
	[[ -s "$MOCK_SCRCPY_CHILD_PID_FILE" ]] || fail 'scrcpy helper child was not started'
	child="$(cat "$MOCK_SCRCPY_CHILD_PID_FILE")"
	/usr/bin/kill -TERM "$parent"
	parent_rc=0
	wait "$parent" || parent_rc=$?
	assert_eq 143 "$parent_rc" 'SIGTERM should terminate the wrapper'
	for attempt in {1..100}; do
		if ! kill -0 "$child" 2>/dev/null; then
			break
		fi
		/usr/bin/sleep 0.05
	done
	if kill -0 "$child" 2>/dev/null; then
		fail 'managed helper grandchild survived cleanup'
	fi
	if ! kill -0 "$unrelated" 2>/dev/null; then
		fail 'unrelated process was killed'
	fi
	/usr/bin/kill "$unrelated"
}

test_helper_descendant_cleanup() {
	new_case helper-descendant-cleanup
	enable_cdp_package
	export MOCK_SCRCPY_MODE=long
	export MOCK_HYPR_MODE=block
	export HYPRLAND_INSTANCE_SIGNATURE=mock
	export MOCK_FAST_SLEEP=0
	/usr/bin/sleep 1000 &
	unrelated="$!"
	/usr/bin/bash "$SCRIPT" start 10.0.0.2:5555 > "$CASE_DIR/stdout" 2> "$CASE_DIR/stderr" &
	parent="$!"
	for attempt in {1..100}; do
		[[ -s "$MOCK_HYPR_CHILD_PID_FILE" ]] && break
		/usr/bin/sleep 0.05
	done
	[[ -s "$MOCK_HYPR_CHILD_PID_FILE" ]] || fail 'Hyprland helper descendant was not started'
	child="$(cat "$MOCK_HYPR_CHILD_PID_FILE")"
	/usr/bin/kill -TERM "$parent"
	parent_rc=0
	wait "$parent" || parent_rc=$?
	assert_eq 143 "$parent_rc" 'SIGTERM should clean up the screen-off helper'
	for attempt in {1..100}; do
		if ! kill -0 "$child" 2>/dev/null; then
			break
		fi
		/usr/bin/sleep 0.05
	done
	if kill -0 "$child" 2>/dev/null; then
		fail 'screen-off helper descendant survived cleanup'
	fi
	if ! kill -0 "$unrelated" 2>/dev/null; then
		fail 'helper cleanup killed an unrelated process'
	fi
	/usr/bin/kill "$unrelated"
}

test_hyprland_screen_off() {
	new_case hyprland-screen-off
	enable_cdp_package
	export MOCK_SCRCPY_MODE=window
	export MOCK_HYPR_MODE=legacy
	export HYPRLAND_INSTANCE_SIGNATURE=mock
	export MOCK_FAST_SLEEP=0
	run_script start 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'scrcpy should preserve Hyprland screen-off flow'
	assert_contains "$MOCK_HYPR_DISPATCH_LOG" 'dispatch sendshortcut ALT, o, address:0xabc'
}

test_icon_default_and_override() {
	[[ -f /usr/local/share/icons/hicolor/256x256/apps/scrcpy.png ]] || fail 'installed scrcpy icon is missing'
	new_case icon-default
	enable_cdp_package
	run_script start 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'default icon run'
	assert_contains "$MOCK_SCRCPY_LOG" 'icon=/usr/local/share/icons/hicolor/256x256/apps'

	new_case icon-override
	enable_cdp_package
	export SCRCPY_ICON_DIR="$CASE_DIR/user-icons"
	run_script start 10.0.0.2:5555
	assert_eq 0 "$LAST_RC" 'user icon override run'
	assert_contains "$MOCK_SCRCPY_LOG" "icon=$CASE_DIR/user-icons"
}

test_bounded_adb_and_hyprland_failures() {
	new_case bounded-adb
	export MOCK_ADB_MODE=hang_devices
	start_time="$(/usr/bin/date +%s)"
	run_script connect 10.0.0.2:5555
	end_time="$(/usr/bin/date +%s)"
	assert_eq 1 "$LAST_RC" 'hung ADB inspection should fail'
	(( end_time - start_time < 8 )) || fail 'hung ADB inspection exceeded bound'

	new_case bounded-hypr
	enable_cdp_package
	export MOCK_SCRCPY_MODE=window
	export MOCK_HYPR_MODE=hang
	export HYPRLAND_INSTANCE_SIGNATURE=mock
	export MOCK_FAST_SLEEP=0
	start_time="$(/usr/bin/date +%s)"
	run_script start 10.0.0.2:5555
	end_time="$(/usr/bin/date +%s)"
	assert_eq 0 "$LAST_RC" 'hung Hyprland inspection should remain optional'
	(( end_time - start_time < 8 )) || fail 'hung Hyprland inspection exceeded bound'
	assert_contains "$CASE_DIR/stderr" 'Press Alt+O manually'
}

test_emulator_boot_opens_window() {
	new_case emulator-boot
	enable_emulator_cdp
	# With a MetaMask password on file, the boot must still leave MetaMask closed.
	mkdir -p "$XDG_DATA_HOME/android-wallets"
	printf 'PASSWORD=Fake.pass-1\n' > "$XDG_DATA_HOME/android-wallets/emulator-test-wallets.txt"
	# The owner's laptop: an NVIDIA GPU (0x10de) beside the AMD iGPU (0x1002), with both Vulkan drivers.
	fake_gpus 0x10de 0x1002 -- nvidia_icd.json radeon_icd.json
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'emulator start should boot the emulator with its window'
	assert_contains "$MOCK_EMULATOR_LOG" 'args=-avd daily -port 5554 -no-snapshot -no-audio -no-boot-anim -gpu host'
	assert_not_contains "$MOCK_EMULATOR_LOG" '-no-window'
	# Both Vulkan and OpenGL run on the AMD iGPU: the NVIDIA renderer crashed within a few browser launches.
	assert_contains "$MOCK_EMULATOR_LOG" "gpu_env=$AGENT_ANDROID_VULKAN_ICD_DIR/radeon_icd.json|0"
	# The emulator's Qt window needs XWayland on a Wayland session.
	grep -qx 'qt=xcb' "$MOCK_EMULATOR_LOG" || fail 'the emulator window must use the xcb platform'
	# A private session and no terminal streams keep the emulator alive after the wrapper and its terminal exit.
	assert_contains "$MOCK_EMULATOR_LOG" 'session_leader=yes'
	assert_contains "$MOCK_EMULATOR_LOG" 'stdin=/dev/null'
	assert_contains "$MOCK_EMULATOR_LOG" "stdout=$XDG_STATE_HOME/agent-android/emulator.log"
	# Started from a working directory on a small tmpfs such as /tmp, QEMU exits during boot.
	assert_contains "$MOCK_EMULATOR_LOG" "cwd=$XDG_STATE_HOME/agent-android"
	# The emulator window is the view, so no scrcpy mirror runs beside it.
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_contains "$MOCK_FORWARD_STATE" 'emulator-5554 tcp:9233 localabstract:chrome_devtools_remote'
	# Agents get Brave on the emulator; Chrome is removed there.
	assert_contains "$CASE_DIR/stderr" 'Brave DevTools for agents on tcp:9233. Agents first read: agent-android help'
	assert_not_contains "$MOCK_ADB_LOG" 'com.android.chrome'
	# A boot opens only the browser; the wallets are opt-in (agent-android emulator unlock metamask).
	assert_not_contains "$MOCK_ADB_LOG" 'io.metamask'
	# The phone's screen-off helper must not run; without Hyprland it would ask for Alt+O.
	assert_not_contains "$CASE_DIR/stderr" 'Alt+O'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'
	assert_contains "$CASE_DIR/stderr" 'Closing it shuts the emulator down'
	[[ ! -e "$XDG_CONFIG_HOME/agent-android/config" ]] || fail 'emulator start must not write the phone configuration'
	assert_empty "$MOCK_FORBIDDEN_LOG"
}

# Requirement: the AMD-iGPU workaround applies only to a host with both an AMD and an NVIDIA GPU and the
# Radeon Vulkan driver; any other host launches the emulator with plain -gpu host and its own drivers.
test_emulator_gpu_env_by_hardware() {
	local hardware
	for hardware in 'intel:0x8086 -- intel_icd.json' 'amd:0x1002 -- radeon_icd.json' \
		'nvidia:0x10de -- nvidia_icd.json' 'intel-nvidia:0x8086 0x10de -- intel_icd.json nvidia_icd.json' \
		'amd-nvidia-no-radeon:0x10de 0x1002 -- nvidia_icd.json'; do
		new_case "emulator-gpu-${hardware%%:*}"
		enable_emulator_cdp
		# shellcheck disable=SC2086
		fake_gpus ${hardware#*:}
		run_script emulator headless
		stop_mock_emulator
		assert_eq 0 "$LAST_RC" "the emulator should boot on ${hardware%%:*} hardware"
		grep -qx 'gpu_env=|' "$MOCK_EMULATOR_LOG" || fail "no GPU override expected on ${hardware%%:*} hardware: $(cat "$MOCK_EMULATOR_LOG")"
		assert_contains "$MOCK_EMULATOR_LOG" '-gpu host'
	done
	# Without the Radeon driver the owner's crash returns, so the launch names the missing driver.
	assert_contains "$CASE_DIR/stderr" 'radeon_icd.json'
}

# Requirement: on a fresh AVD without Brave, the emulator still shows in a window for the user's setup:
# no wait for DevTools, no browser launch, and the hint to install Brave.
test_emulator_window_without_browser() {
	new_case emulator-window-no-browser-off
	export MOCK_EMULATOR_BROWSER_MODE=uninstalled MOCK_FAST_SLEEP=0
	start_time="$(/usr/bin/date +%s)"
	run_script emulator window
	end_time="$(/usr/bin/date +%s)"
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'emulator window must boot a fresh AVD without Brave'
	assert_contains "$MOCK_EMULATOR_LOG" 'qt=xcb'
	assert_contains "$CASE_DIR/stderr" 'Brave (com.brave.browser) is not installed on the emulator; agent-android emulator update-browser installs it.'
	assert_contains "$CASE_DIR/stderr" 'runs in its own window'
	assert_empty "$MOCK_AM_START_LOG"
	(( end_time - start_time < 15 )) || fail "emulator window waited $((end_time - start_time)) s for a browser that is not installed"

	new_case emulator-window-no-browser-mirror
	export MOCK_EMULATOR_BROWSER_MODE=uninstalled MOCK_SCRCPY_MODE=long
	export MOCK_PGREP_SCRCPY_FILE="$CASE_DIR/pgrep-scrcpy"
	: > "$MOCK_PGREP_SCRCPY_FILE"
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf '/x/Sdk/emulator/qemu/linux-x86_64/qemu-system-x86_64-headless -avd daily -port 5554 -no-window\n' > "$MOCK_PS_ARGS_FILE"
	run_script emulator window
	/usr/bin/kill "$(sed -n 's/^pid=//p' "$MOCK_SCRCPY_LOG" | head -1)" 2>/dev/null || true
	assert_eq 0 "$LAST_RC" 'a headless emulator without Brave must still be mirrored'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '
	assert_contains "$CASE_DIR/stderr" 'is not installed on the emulator'
	assert_empty "$MOCK_AM_START_LOG"
}

test_emulator_window_opens_on_next_empty_workspace() {
	new_case emulator-workspace-lua
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=2
	printf '[{"id":1,"windows":1},{"id":2,"windows":1},{"id":3,"windows":2},{"id":4,"windows":1}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'the emulator window should open on the next empty workspace'
	# Both emulator windows open on the active workspace, so the switch must happen before the launch.
	assert_contains "$MOCK_EMULATOR_LOG" 'hypr_dispatch_before_launch=dispatch hl.dsp.focus({ workspace = 5 });'

	new_case emulator-workspace-legacy-gap
	enable_emulator_cdp
	export MOCK_HYPR_MODE=legacy HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=1
	printf '[{"id":1,"windows":2},{"id":2,"windows":0},{"id":3,"windows":1}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'an existing empty workspace should be reused'
	assert_contains "$MOCK_EMULATOR_LOG" 'hypr_dispatch_before_launch=dispatch workspace 2;'

	new_case emulator-workspace-dispatch-rejected
	enable_emulator_cdp
	export MOCK_HYPR_MODE=legacy_invalid HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=1
	printf '[{"id":1,"windows":1}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'a rejected workspace switch must not block the emulator window'
	# hyprctl exits 0 when it rejects a dispatcher, so only its reply shows the failure.
	assert_contains "$CASE_DIR/stderr" 'opens on the current workspace'

	# An empty active workspace is the nearest empty one, so the emulator opens there without a switch.
	new_case emulator-workspace-active-empty
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=3 MOCK_HYPR_ACTIVE_WINDOWS=0
	printf '[{"id":1,"windows":1},{"id":2,"windows":1},{"id":3,"windows":0}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'an empty active workspace should be used'
	assert_empty "$MOCK_HYPR_DISPATCH_LOG"
	assert_contains "$MOCK_EMULATOR_LOG" 'args=-avd daily'

	# The same holds for an empty named workspace, whose id is negative.
	new_case emulator-workspace-active-empty-named
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=-1337 MOCK_HYPR_ACTIVE_WINDOWS=0
	printf '[{"id":1,"windows":1}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'an empty named active workspace should be used'
	assert_empty "$MOCK_HYPR_DISPATCH_LOG"

	# The workspace list can be older than the active reply: a window that just opened there counts.
	new_case emulator-workspace-active-stale-list
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=3 MOCK_HYPR_ACTIVE_WINDOWS=1
	printf '[{"id":1,"windows":1},{"id":2,"windows":1},{"id":3,"windows":0}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'an occupied active workspace must be skipped'
	assert_contains "$MOCK_EMULATOR_LOG" 'hypr_dispatch_before_launch=dispatch hl.dsp.focus({ workspace = 4 });'

	new_case emulator-workspace-from-named
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=-1337
	printf '[{"id":-1337,"windows":1},{"id":1,"windows":1},{"id":2,"windows":1}]\n' > "$MOCK_HYPR_WORKSPACES_FILE"
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'a named active workspace should count from workspace 1'
	assert_contains "$MOCK_EMULATOR_LOG" 'hypr_dispatch_before_launch=dispatch hl.dsp.focus({ workspace = 3 });'

	new_case emulator-workspace-unavailable
	enable_emulator_cdp
	run_script emulator
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'missing Hyprland must not block the emulator window'
	assert_contains "$CASE_DIR/stderr" 'opens on the current workspace'
	assert_empty "$MOCK_HYPR_DISPATCH_LOG"
	assert_contains "$MOCK_EMULATOR_LOG" 'args=-avd daily'
}

test_emulator_headless_boot() {
	new_case emulator-headless
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=1
	run_script emulator headless
	stop_mock_emulator
	assert_eq 0 "$LAST_RC" 'a headless start should boot the emulator without a window'
	assert_contains "$MOCK_EMULATOR_LOG" 'args=-avd daily -port 5554 -no-snapshot -no-audio -no-boot-anim -gpu host -no-window'
	grep -qx 'qt=' "$MOCK_EMULATOR_LOG" || fail 'a headless emulator needs no window platform'
	assert_contains "$MOCK_EMULATOR_LOG" 'session_leader=yes'
	assert_contains "$MOCK_FORWARD_STATE" 'emulator-5554 tcp:9233 localabstract:chrome_devtools_remote'
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_contains "$CASE_DIR/stderr" 'without a window'
	assert_empty "$MOCK_HYPR_DISPATCH_LOG"
}

test_emulator_window_already_open() {
	new_case emulator-window-open
	enable_emulator_cdp
	export MOCK_HYPR_MODE=lua HYPRLAND_INSTANCE_SIGNATURE=mock MOCK_HYPR_ACTIVE_WORKSPACE=1
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf '/home/user/Android/Sdk/emulator/qemu/linux-x86_64/qemu-system-x86_64 -avd daily -port 5554 -no-snapshot -gpu host\n' > "$MOCK_PS_ARGS_FILE"
	run_script emulator
	assert_eq 0 "$LAST_RC" 'an open emulator window should be reused'
	assert_empty "$MOCK_EMULATOR_LOG"
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_contains "$CASE_DIR/stderr" 'window is open'
	assert_empty "$MOCK_HYPR_DISPATCH_LOG"

	new_case emulator-headless-running
	enable_emulator_cdp
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf '/home/user/Android/Sdk/emulator/qemu/linux-x86_64/qemu-system-x86_64-headless -avd daily -port 5554 -no-snapshot -gpu host -no-window\n' > "$MOCK_PS_ARGS_FILE"
	run_script emulator
	assert_eq 0 "$LAST_RC" 'a windowless emulator should be mirrored'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '
}

test_emulator_reuses_running_instance() {
	new_case emulator-running
	enable_emulator_cdp
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator start
	assert_eq 0 "$LAST_RC" 'a running emulator without a window should be mirrored'
	assert_empty "$MOCK_EMULATOR_LOG"
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '
	# The emulator encodes the mirror in software: full resolution delivers about 9 frames per second.
	assert_contains "$MOCK_SCRCPY_LOG" '--max-size 1024'
	assert_contains "$MOCK_SCRCPY_LOG" '--window-title Android emulator (daily)'
	# The phone's screen-off helper must not run beside the emulator mirror.
	assert_not_contains "$CASE_DIR/stderr" 'Alt+O'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'
	assert_contains "$CASE_DIR/stderr" 'agent-android emulator stop'
}

test_emulator_rejects_other_avd() {
	new_case emulator-other-avd
	enable_emulator_cdp
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	export MOCK_EMULATOR_AVD=work
	run_script emulator
	assert_eq 1 "$LAST_RC" 'another AVD on the emulator serial must be refused'
	assert_contains "$CASE_DIR/stderr" 'work'
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_empty "$MOCK_EMULATOR_LOG"
	run_script emulator stop
	assert_eq 1 "$LAST_RC" 'stop must refuse another AVD'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'
}

test_emulator_launch_and_serial_races() {
	new_case emulator-launch-collision
	enable_emulator_cdp
	export MOCK_EMULATOR_MODE=collision
	run_script emulator
	assert_eq 1 "$LAST_RC" 'a dead launch must fail even when the serial reports booted'
	assert_contains "$CASE_DIR/stderr" 'exited during boot'
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_empty "$MOCK_AM_START_LOG"
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:9233'

	new_case emulator-launch-impostor
	enable_emulator_cdp
	export MOCK_EMULATOR_AVD=work
	run_script emulator
	stop_mock_emulator
	assert_eq 1 "$LAST_RC" 'a booted serial that runs another AVD must be refused'
	assert_contains "$CASE_DIR/stderr" 'work'
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_empty "$MOCK_AM_START_LOG"
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:9233'

	new_case emulator-swap-before-mirror
	enable_emulator_cdp
	export MOCK_EMULATOR_SWAP_AFTER_DEVTOOLS=1
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator
	assert_eq 1 "$LAST_RC" 'another AVD on the serial before mirroring must be refused'
	assert_contains "$CASE_DIR/stderr" 'work'
	assert_empty "$MOCK_SCRCPY_LOG"
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:9233'

	new_case emulator-cleanup-keeps-unrelated-forward
	enable_emulator_cdp
	export MOCK_EMULATOR_SWAP_AFTER_DEVTOOLS=1
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf 'emulator-5554 tcp:9233 localabstract:unrelated_service\n' > "$MOCK_FORWARD_STATE"
	run_script emulator
	assert_eq 1 "$LAST_RC" 'a failed final AVD check must refuse to mirror'
	assert_contains "$CASE_DIR/stderr" 'occupied by an unrelated ADB forward'
	assert_eq 'emulator-5554 tcp:9233 localabstract:unrelated_service' "$(cat "$MOCK_FORWARD_STATE")" 'cleanup must keep a forward that this run did not verify'
	assert_empty "$MOCK_SCRCPY_LOG"
}

test_emulator_boot_failure_shows_log() {
	new_case emulator-crash
	export MOCK_EMULATOR_MODE=crash
	run_script emulator
	assert_eq 1 "$LAST_RC" 'an emulator crash during boot must fail'
	assert_contains "$CASE_DIR/stderr" 'mock emulator crashed'
	assert_empty "$MOCK_SCRCPY_LOG"
}

test_emulator_devtools_optional() {
	new_case emulator-first-run
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator
	assert_eq 0 "$LAST_RC" 'a missing DevTools socket must not block mirroring'
	# The first-run blocker is the user's to clear; agents report it instead of tapping through.
	assert_contains "$CASE_DIR/stderr" 'the user finishes them in the emulator window (agent-android emulator window). An agent stops here and reports this line.'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '
	assert_not_contains "$MOCK_FORWARD_STATE" 'tcp:9233'

	new_case emulator-browser-never-starts
	export MOCK_EMULATOR_BROWSER_MODE=absent
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator
	assert_eq 0 "$LAST_RC" 'a browser that never starts must not block mirroring'
	assert_contains "$MOCK_AM_START_LOG" 'am start -n com.brave.browser/com.google.android.apps.chrome.Main'
	assert_contains "$CASE_DIR/stderr" 'Brave did not start on the emulator'
	assert_not_contains "$CASE_DIR/stderr" 'first-run'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '
}

test_emulator_retries_early_browser_launch() {
	new_case emulator-browser-late
	enable_emulator_cdp
	export MOCK_EMULATOR_BROWSER_MODE=late
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator
	assert_eq 0 "$LAST_RC" 'a refused first Brave launch should be retried'
	count="$(grep -c 'com.brave.browser' "$MOCK_AM_START_LOG" || true)"
	assert_eq 2 "$count" 'Brave launches until it runs'
	assert_contains "$MOCK_FORWARD_STATE" 'emulator-5554 tcp:9233 localabstract:chrome_devtools_remote'
	assert_contains "$CASE_DIR/stderr" 'Agents first read: agent-android help'
}

test_emulator_stop() {
	new_case emulator-stop
	printf 'emulator-5554 device\n10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'stop should shut the emulator down'
	# Android powers itself off; emu kill makes the emulator flash a "Snapshots have been disabled"
	# window on the active workspace.
	assert_contains "$MOCK_ADB_SERIAL_LOG" 'emulator-5554|shell reboot -p'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'
	assert_not_contains "$MOCK_DEVICES_FILE" 'emulator-5554'
	assert_contains "$MOCK_DEVICES_FILE" '10.0.0.2:5555'

	# When Android refuses to power off, the emulator is stopped directly.
	new_case emulator-stop-falls-back-to-kill
	export MOCK_ADB_MODE=reboot_refused
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'stop should still shut the emulator down'
	assert_contains "$MOCK_ADB_SERIAL_LOG" 'emulator-5554|emu kill'
	assert_contains "$CASE_DIR/stderr" 'did not power off'
	assert_not_contains "$MOCK_DEVICES_FILE" 'emulator-5554'

	# ADB drops the serial seconds before the emulator process exits; a start in that gap would fail.
	# Real sleeps: the poll budget must outlast the process's 1 s exit.
	new_case emulator-stop-waits-for-process
	export MOCK_FAST_SLEEP=0
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf '/home/user/Android/Sdk/emulator/qemu/linux-x86_64/qemu-system-x86_64 -avd daily -port 5554 -no-snapshot -gpu host\n' > "$MOCK_PS_ARGS_FILE"
	( while /usr/bin/grep -q '^emulator-5554 ' "$MOCK_DEVICES_FILE"; do /usr/bin/sleep 0.1; done
	  /usr/bin/sleep 1; : > "$MOCK_PS_ARGS_FILE" ) &
	exit_pid=$!
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'stop should shut the emulator down'
	if [[ -s "$MOCK_PS_ARGS_FILE" ]]; then
		kill "$exit_pid" 2>/dev/null || true
		wait "$exit_pid" 2>/dev/null || true
		fail 'stop returned while the emulator process still ran'
	fi
	wait "$exit_pid" 2>/dev/null || true

	# A start right after stop must not find the mirror's workspace still used.
	# Real sleeps: the poll budget (6 s) must outlast the mirror's 1 s linger. The fake pgrep lists only
	# this mirror, so a scrcpy on the host cannot change the result.
	new_case emulator-stop-waits-for-mirror
	export MOCK_FAST_SLEEP=0 MOCK_PGREP_SCRCPY_FILE="$CASE_DIR/scrcpy-pids"
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	MOCK_SCRCPY_MODE=linger "$MOCK_BIN/scrcpy" --serial emulator-5554 --no-audio &
	mirror_pid=$!
	printf '%s\n' "$mirror_pid" > "$MOCK_PGREP_SCRCPY_FILE"
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'stop should shut the emulator down'
	if kill -0 "$mirror_pid" 2>/dev/null; then
		kill "$mirror_pid" 2>/dev/null || true
		wait "$mirror_pid" 2>/dev/null || true
		fail 'stop returned while the emulator mirror was still open'
	fi
	wait "$mirror_pid" 2>/dev/null || true

	# A stop after the emulator went away by itself still waits for its closing mirror.
	# A serial that changes hands during the power-off is never killed.
	new_case emulator-stop-serial-reused
	export MOCK_ADB_MODE=reboot_swap
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator stop
	assert_eq 1 "$LAST_RC" 'stop must refuse a serial that another AVD took over'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'
	assert_contains "$CASE_DIR/stderr" 'now runs AVD work'

	# A transport that drops during the power-off still ends in a confirmed exit.
	new_case emulator-stop-transport-drops
	export MOCK_ADB_MODE=reboot_drop_fail MOCK_FAST_SLEEP=0
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf '/home/user/Android/Sdk/emulator/qemu/linux-x86_64/qemu-system-x86_64 -avd daily -port 5554 -no-snapshot -gpu host\n' > "$MOCK_PS_ARGS_FILE"
	( /usr/bin/sleep 1; : > "$MOCK_PS_ARGS_FILE" ) &
	exit_pid=$!
	run_script emulator stop
	still_running=0; [[ -s "$MOCK_PS_ARGS_FILE" ]] && still_running=1
	kill "$exit_pid" 2>/dev/null || true; wait "$exit_pid" 2>/dev/null || true
	assert_eq 0 "$still_running" 'stop returned while the emulator process still ran after a dropped transport'
	assert_eq 0 "$LAST_RC" 'stop should confirm the exit after a dropped transport'

	# The serial can be gone while the process still runs: stop waits for the process.
	new_case emulator-stop-absent-waits-for-process
	export MOCK_FAST_SLEEP=0
	printf '/home/user/Android/Sdk/emulator/qemu/linux-x86_64/qemu-system-x86_64 -avd daily -port 5554 -no-snapshot -gpu host\n' > "$MOCK_PS_ARGS_FILE"
	( /usr/bin/sleep 1; : > "$MOCK_PS_ARGS_FILE" ) &
	exit_pid=$!
	run_script emulator stop
	still_running=0; [[ -s "$MOCK_PS_ARGS_FILE" ]] && still_running=1
	kill "$exit_pid" 2>/dev/null || true; wait "$exit_pid" 2>/dev/null || true
	assert_eq 0 "$still_running" 'stop returned while the process of an absent emulator still ran'
	assert_eq 0 "$LAST_RC" 'stopping an absent emulator is not an error'

	# Only an emulator program counts: another command with the same words is no emulator.
	new_case emulator-stop-ignores-lookalike
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	printf '/usr/bin/bash -c watch adb -avd daily -port 5554\n' > "$MOCK_PS_ARGS_FILE"
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'a lookalike command must not block the stop'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'

	# An unreadable process list is no proof that the emulator exited.
	new_case emulator-stop-ps-fails
	export MOCK_PS_MODE=fail
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script emulator stop
	assert_eq 1 "$LAST_RC" 'stop must not claim success without a readable process list'
	assert_not_contains "$CASE_DIR/stdout" 'Emulator stopped.'

	new_case emulator-stop-absent-waits-for-mirror
	export MOCK_FAST_SLEEP=0 MOCK_PGREP_SCRCPY_FILE="$CASE_DIR/scrcpy-pids"
	MOCK_SCRCPY_MODE=linger "$MOCK_BIN/scrcpy" --serial emulator-5554 --no-audio &
	mirror_pid=$!
	printf '%s\n' "$mirror_pid" > "$MOCK_PGREP_SCRCPY_FILE"
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'stopping an absent emulator is not an error'
	if kill -0 "$mirror_pid" 2>/dev/null; then
		kill "$mirror_pid" 2>/dev/null || true
		wait "$mirror_pid" 2>/dev/null || true
		fail 'stop returned while the mirror of an absent emulator was still open'
	fi
	wait "$mirror_pid" 2>/dev/null || true

	new_case emulator-stop-absent
	run_script emulator stop
	assert_eq 0 "$LAST_RC" 'stopping an absent emulator is not an error'
	assert_contains "$CASE_DIR/stdout" 'not running'
	assert_not_contains "$MOCK_ADB_LOG" 'emu kill'

	new_case emulator-unknown-action
	run_script emulator reboot
	assert_eq 2 "$LAST_RC" 'an unknown emulator action is a usage error'
	assert_empty "$MOCK_EMULATOR_LOG"
}

test_bare_command_asks_in_terminal() {
	new_case bare-tty-emulator
	enable_emulator_cdp
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script_tty $'2\n'
	assert_eq 0 "$LAST_RC" 'choosing the emulator should mirror it'
	assert_contains "$CASE_DIR/stdout" 'Emulator'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '

	new_case bare-tty-phone
	enable_cdp_package
	write_pinned_config
	printf '10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	run_script_tty $'1\n'
	assert_eq 0 "$LAST_RC" 'choosing the phone should mirror it'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial 10.0.0.2:5555 '
	assert_empty "$MOCK_EMULATOR_LOG"
}

test_bare_command_without_terminal_keeps_phone() {
	new_case bare-no-tty
	run_script
	assert_eq 4 "$LAST_RC" 'the bare command without a terminal must keep the phone default'
	assert_contains "$CASE_DIR/stderr" 'Automatic discovery is disabled until this phone is pinned'
	assert_empty "$MOCK_EMULATOR_LOG"
	assert_empty "$MOCK_SCRCPY_LOG"
}

test_menu_emulator_actions() {
	new_case menu-emulator-start
	enable_emulator_cdp
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script_input $'6\n' menu
	assert_eq 0 "$LAST_RC" 'the menu should start the emulator'
	assert_contains "$MOCK_SCRCPY_LOG" 'args=--serial emulator-5554 '

	new_case menu-emulator-stop
	printf 'emulator-5554 device\n' > "$MOCK_DEVICES_FILE"
	run_script_input $'7\n' menu
	assert_eq 0 "$LAST_RC" 'the menu should stop the emulator'
	assert_contains "$MOCK_ADB_SERIAL_LOG" 'emulator-5554|shell reboot -p'
}

test_phone_connect_ignores_emulator() {
	new_case phone-ignores-emulator
	enable_cdp_package
	write_pinned_config
	printf 'emulator-5554 device\n10.0.0.2:5555 device\n' > "$MOCK_DEVICES_FILE"
	run_script connect
	assert_eq 0 "$LAST_RC" 'phone auto-connect should succeed beside a running emulator'
	assert_contains "$CASE_DIR/stdout" 'Ready: 10.0.0.2:5555'
	assert_not_contains "$MOCK_ADB_SERIAL_LOG" 'emulator-5554|'
}

run_all_tests() {
	test_bootstrap_required
	test_explicit_bootstrap_and_atomic_config
	test_cdp_occupied_unrelated
	test_cdp_fixed_port_owned_by_other_serial
	test_cdp_existing_correct_and_mismatch
	test_cdp_fallback_after_created_shared
	test_cdp_inaccessible_optional
	test_cdp_delayed_readiness_after_launch
	test_ephemeral_forward_failure_cleanup
	test_identity_preexisting_and_new_transport
	test_identity_changes_before_save
	test_tailscale_metadata_identity
	test_cached_lan_reconnect_before_discovery
	test_mdns_changed_address_and_port
	test_local_route_rejects_other_phone_and_tailscale
	test_tailscale_route_skips_local
	test_route_option_validation_and_reconnect
	test_route_survives_opposite_transport_on_reconnect
	test_mdns_protocol
	test_pinned_lan_preserves_tailscale_metadata
	test_titanium_absent_present_transport
	test_config_write_failure
	test_status_forward_failure
	test_status_separates_unverified_addresses
	test_pair_bootstrap_instructions
	test_phone_only_audio
	test_exactly_twelve_reconnect_attempts
	test_normal_exit_descendant_cleanup
	test_child_cleanup_and_unrelated_process
	test_helper_descendant_cleanup
	test_hyprland_screen_off
	test_icon_default_and_override
	test_bounded_adb_and_hyprland_failures
	test_emulator_boot_opens_window
	test_emulator_window_opens_on_next_empty_workspace
	test_emulator_gpu_env_by_hardware
	test_emulator_window_without_browser
	test_emulator_headless_boot
	test_emulator_window_already_open
	test_emulator_reuses_running_instance
	test_emulator_rejects_other_avd
	test_emulator_launch_and_serial_races
	test_emulator_boot_failure_shows_log
	test_emulator_devtools_optional
	test_emulator_retries_early_browser_launch
	test_emulator_stop
	test_bare_command_asks_in_terminal
	test_bare_command_without_terminal_keeps_phone
	test_menu_emulator_actions
	test_phone_connect_ignores_emulator
}

if (( $# == 0 )); then
	run_all_tests
else
	while (( $# > 0 )); do
		"$1"
		shift
	done
fi
printf 'PASS: agent-android isolated regression tests\n'
