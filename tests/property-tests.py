# /// script
# requires-python = ">=3.10"
# dependencies = ["hypothesis>=6.100,<7"]
# ///
"""Property-based tests for the agent commands of agent-android.

Run:  uv run ~/projects/agent-android/tests/property-tests.py              (about 4 minutes)
      uv run ~/projects/agent-android/tests/property-tests.py --selftest
      uv run ~/projects/agent-android/tests/property-tests.py addresses    (one rule)

They drive the real script with the fake adb, curl and agent-browser of this folder and a temporary
HOME, so they touch no device. --selftest runs each rule against a deliberately broken copy of the
script and passes only when every rule fails there.

Rules:
  1. Addresses: open links the port of every local address with a port, loads 10.0.2.2 as localhost,
     and links nothing for any other address.
  2. Command filter: a command line that the contract refuses reaches agent-browser in no form, and an
     allowed one reaches it unchanged.
  3. Ownership: over sequences of open, close, commands and agents that end, no running agent loses a
     tab or a phone port link, and nothing of an ended agent survives the next open on that device.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

from hypothesis import HealthCheck, Phase, assume, given, settings
from hypothesis.database import DirectoryBasedExampleDatabase
from hypothesis import strategies as st
from hypothesis.stateful import RuleBasedStateMachine, initialize, invariant, rule, run_state_machine_as_test

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("AGENT_ANDROID_SCRIPT", os.path.normpath(os.path.join(HERE, "..", "bin", "agent-android")))
PHONE = "phoneB"
LOCAL_HOSTS = {"localhost", "127.0.0.1", "10.0.2.2"}
# The browser commands that the contract passes on (AB_VERBS in the script, the list its error prints).
ALLOWED = (
    "open front close tab click dblclick type fill press keyboard hover focus check uncheck select drag "
    "upload download scroll scrollintoview wait screenshot pdf snapshot eval back forward reload get is "
    "find mouse set network cookies storage diff trace profiler record console errors highlight clipboard"
).split()
REFUSED_OPTIONS = (
    "session session-name cdp pin-tab no-pin-tab restore profile provider auto-connect namespace new-tab"
).split()


def comm_of(pid):
    with open(f"/proc/{pid}/comm") as f:
        return f.read().strip()


class Env:
    """A temporary HOME with the fakes first on PATH."""

    def __init__(self, script=SCRIPT):
        self.script = script
        self.tmp = tempfile.mkdtemp(prefix="agent-android-pbt.")
        self.fake = os.path.join(self.tmp, "fake")
        self.home = os.path.join(self.tmp, "home")
        self.state = os.path.join(self.home, ".local/state/agent-android")
        bindir = os.path.join(self.tmp, "bin")
        os.makedirs(bindir)
        for src, dst in (("fake-adb", "adb"), ("fake-curl", "curl"), ("fake-agent-browser", "agent-browser")):
            shutil.copy(os.path.join(HERE, src), os.path.join(bindir, dst))
            os.chmod(os.path.join(bindir, dst), 0o755)
        config = os.path.join(self.tmp, "config/agent-android")
        os.makedirs(config)
        with open(os.path.join(config, "config"), "w") as f:
            f.write(f"PHONE_ANDROID_SERIAL={PHONE}\n")
        self.env = {
            "PATH": bindir + ":" + os.environ["PATH"],
            "HOME": self.home,
            "FAKE_DIR": self.fake,
            "XDG_CONFIG_HOME": os.path.join(self.tmp, "config"),
            # The agent is the nearest python process: this test, or an agent process that it starts.
            "AGENT_ANDROID_AGENT_COMMANDS": comm_of(os.getpid()),
        }
        for name in ("adb", "curl", "agent-browser"):
            found = shutil.which(name, path=self.env["PATH"])
            assert found == os.path.join(bindir, name), f"{name} resolves to {found}, not the fake"
        self.reset()

    def reset(self):
        shutil.rmtree(self.fake, ignore_errors=True)
        shutil.rmtree(self.home, ignore_errors=True)
        os.makedirs(self.fake)
        os.makedirs(self.home)
        self.write("night", "no\n")
        self.write("phone_forward", f"{PHONE} tcp:9223 localabstract:chrome_devtools_remote\n")
        self.write("devices", f"List of devices attached\n{PHONE}\tdevice\nemulator-5554\tdevice\n")

    def write(self, name, text):
        with open(os.path.join(self.fake, name), "w") as f:
            f.write(text)

    def lines(self, name):
        try:
            with open(os.path.join(self.fake, name)) as f:
                return f.read().splitlines()
        except FileNotFoundError:
            return []

    def run(self, *args):
        p = subprocess.run([self.script, *args], env=self.env, capture_output=True, text=True, timeout=120)
        return p.returncode, p.stdout + p.stderr

    def snapshot(self):
        self.snap = os.path.join(self.tmp, "snapshot")
        shutil.rmtree(self.snap, ignore_errors=True)
        shutil.copytree(self.fake, os.path.join(self.snap, "fake"))
        shutil.copytree(self.home, os.path.join(self.snap, "home"))

    def restore(self):
        shutil.rmtree(self.fake)
        shutil.rmtree(self.home)
        shutil.copytree(os.path.join(self.snap, "fake"), self.fake)
        shutil.copytree(os.path.join(self.snap, "home"), self.home)

    def close(self):
        shutil.rmtree(self.tmp, ignore_errors=True)


def forwarded(env):
    """The command lines that reached agent-browser, without the fixed session, port and pin options."""
    out = []
    for line in env.lines("ab_calls"):
        parts = line.split(" ")
        if parts[:1] == ["--session"] and parts[2:3] == ["--cdp"] and parts[4:5] == ["--pin-tab"]:
            out.append(" ".join(parts[5:]))
        else:
            out.append(line)
    return out


# ---------------------------------------------------------------------------------------------------
# Rule 1: addresses
# ---------------------------------------------------------------------------------------------------
schemes = st.sampled_from(["http", "https", "HTTP", "Https", "ftp", "file", "ws"])
hosts = st.sampled_from([
    "localhost", "LocalHost", "LOCALHOST", "127.0.0.1", "10.0.2.2",
    "example.com", "localhost.example.com", "notlocalhost", "10.0.2.20", "127.0.0.10", "127.0.0.1.nip.io",
    "192.168.1.5",
])
ports = st.one_of(st.none(), st.sampled_from([1, 80, 443, 3000, 8080, 65535]), st.integers(1, 65535))
tail_text = st.text(alphabet="abcXYZ019-._~%=&+ '\"$;()!@:", max_size=12)
tails = st.one_of(
    st.sampled_from(["", "/", "?x=1", "#top", "/a/b?x=1#y", "?", "#", "/?#"]),
    st.builds(lambda lead, t: lead + t, st.sampled_from(["/", "?", "#"]), tail_text),
)
# A port that is followed by another authority: the real host is the last one.
hostile = st.sampled_from(["", "", "", "@example.com", "@10.0.2.2"])


@given(scheme=schemes, host=hosts, port=ports, tail=tails, trap=hostile)
def addresses(scheme, host, port, tail, trap):
    env = ENV
    authority = host if port is None else f"{host}:{port}"
    url = f"{scheme}://{authority}{trap}{tail}"
    # Oracle: Python's URL parser, not the script's pattern.
    try:
        parts = urlsplit(url)
        real_host, real_port = parts.hostname, parts.port
    except ValueError:
        assume(False)
    # Credentials in a development address are outside the documented contract (http://localhost:<port>).
    assume(parts.username is None or trap)
    local = parts.scheme.lower() in ("http", "https") and real_host in LOCAL_HOSTS and real_port is not None and not trap
    if trap:
        # "localhost:4000@example.com" names example.com; nothing local may be linked for it.
        local = False
    env.reset()
    rc, out = env.run("open", url)
    links = [c for c in env.lines("calls") if "reverse --no-rebind" in c]
    opened = [c for c in forwarded(env) if c.startswith("open ")]
    if local:
        want = f"reverse --no-rebind tcp:{real_port} tcp:{real_port}"
        assert len(links) == 1 and links[0].endswith(want), (url, links, out)
        assert "ARGS=-s emulator-5554 " in links[0], (url, links)
        shown = url
        if real_host == "10.0.2.2":
            shown = f"{parts.scheme.lower()}://localhost:{real_port}{tail}"
        assert opened == [f"open {shown}"], (url, opened, out)
    else:
        assert links == [], (url, links)
        assert opened == [f"open {url}"], (url, opened, out)
    assert rc == 0, (url, rc, out)


# ---------------------------------------------------------------------------------------------------
# Rule 2: command filter
# ---------------------------------------------------------------------------------------------------
# Verbs that neither take a turn nor end the session, so that an example costs one short process.
QUIET = [v for v in ALLOWED if v not in ("open", "close", "tab", "screenshot", "pdf", "record", "front")]
verbs = st.one_of(
    st.sampled_from(QUIET),
    st.sampled_from(["tab", "close", "batch", "read", "session", "install", "frobnicate", "tabs", "Eval", "sessions"]),
)
option_values = st.sampled_from(["", "=x", "=9223", "=other"])
refused_options = st.builds(lambda o, v: f"--{o}{v}", st.sampled_from(REFUSED_OPTIONS), option_values)
plain = st.sampled_from([
    "a", "#id", "1", "--json", "--full", "-i", "x=1", "--sessions", "--cdpx", "--pin", "list", "close",
    "new", "t1", "--all", "session", "--new-tabs", "-session", "other",
])
arguments = st.lists(st.one_of(plain, plain, refused_options), max_size=4)


def is_refused(verb, args):
    """The contract, from the guide, the README and the script's refusal messages."""
    if verb not in ALLOWED:
        return True
    for a in args:
        name = a[2:].split("=", 1)[0] if a.startswith("--") else None
        if name in REFUSED_OPTIONS:
            return True
    if verb == "tab":
        return args != ["close"]
    if verb == "close":
        return args != []
    return False


@given(verb=verbs, args=arguments)
def command_filter(verb, args):
    env = ENV
    assume(not (verb == "close" and args == []))  # ends the session; rule 3 covers it
    env.restore()
    before = forwarded(env)
    rc, out = env.run(verb, *args)
    new = forwarded(env)[len(before):]
    if is_refused(verb, args):
        assert rc == 2, (verb, args, rc, out)
        assert new == [], (verb, args, new)
    else:
        assert rc != 2, (verb, args, rc, out)
        assert new == [" ".join([verb, *args])], (verb, args, new)


# ---------------------------------------------------------------------------------------------------
# Rule 3: ownership
# ---------------------------------------------------------------------------------------------------
AGENT_SERVER = r'''
import json, subprocess, sys
for line in sys.stdin:
    req = json.loads(line)
    p = subprocess.run(req["argv"], capture_output=True, text=True)
    print(json.dumps({"rc": p.returncode, "out": p.stdout + p.stderr}), flush=True)
'''
TARGETS = ("emulator", "phone")
slots = st.integers(0, 2)
targets = st.sampled_from(TARGETS)
urls = st.sampled_from(["http://localhost:4000/", "http://localhost:4001/", "http://example.test/"])


class Agent:
    """A process that plays one agent: agent-android finds it as the caller's agent program."""

    def __init__(self, env):
        self.env = env
        self.proc = subprocess.Popen([sys.executable, "-c", AGENT_SERVER], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, text=True, env=env.env)
        self.tabs = {t: set() for t in TARGETS}   # target -> tab ids this agent opened
        self.ports = set()                        # phone ports of its open local pages

    def run(self, *args):
        self.proc.stdin.write(json.dumps({"argv": [self.env.script, *args]}) + "\n")
        self.proc.stdin.flush()
        reply = json.loads(self.proc.stdout.readline())
        return reply["rc"], reply["out"]

    def end(self):
        self.proc.kill()
        self.proc.wait()


def flag(target):
    return ["--phone"] if target == "phone" else []


class Ownership(RuleBasedStateMachine):
    def __init__(self):
        super().__init__()
        self.env = ENV
        self.env.reset()
        self.agents = [None, None, None]
        self.ghosts = {t: set() for t in TARGETS}   # tab ids of ended agents, per device

    @initialize()
    def start(self):
        self.agents = [Agent(self.env), Agent(self.env), None]

    def browser_tabs(self):
        return set(self.env.lines("cdp_targets"))

    def phone_links(self):
        return {line.split()[1] for line in self.env.lines(f"reverse_{PHONE}")}

    @rule(slot=slots, device=targets, url=urls)
    def open(self, slot, device, url):
        target = device
        agent = self.agents[slot]
        if agent is None:
            return
        before = int((self.env.lines("ab_n") or ["0"])[0])
        rc, out = agent.run(*flag(target), "open", url)
        assert rc == 0, (target, url, rc, out)
        after = int(self.env.lines("ab_n")[0])
        agent.tabs[target] |= {f"TARGET{n}" for n in range(before + 1, after + 1)}
        if target == "phone" and "localhost" in url:
            agent.ports.add("tcp:" + url.split(":")[2].rstrip("/"))
        # Nothing of an agent that ended survives an open on that device.
        left = self.ghosts[target] & self.browser_tabs()
        assert not left, (target, left, out)
        self.ghosts[target] = set()

    @rule(slot=slots)
    def close(self, slot):
        agent = self.agents[slot]
        if agent is None:
            return
        rc, out = agent.run("close")
        assert rc == 0, (rc, out)
        mine = agent.tabs["emulator"] | agent.tabs["phone"]
        assert not (mine & self.browser_tabs()), (mine, out)
        agent.tabs = {t: set() for t in TARGETS}
        agent.ports = set()

    @rule(slot=slots, device=targets)
    def command(self, slot, device):
        target = device
        agent = self.agents[slot]
        if agent is None:
            return
        rc, out = agent.run(*flag(target), "eval", "1")
        assert rc == (0 if agent.tabs[target] else 4), (target, agent.tabs, rc, out)

    @rule(slot=slots)
    def agent_ends(self, slot):
        agent = self.agents[slot]
        if agent is None:
            return
        agent.end()
        for t in TARGETS:
            self.ghosts[t] |= agent.tabs[t]
        self.agents[slot] = None

    @rule(first=slots, second=slots)
    def owner_of_a_shared_link_ends(self, first, second):
        # Random steps rarely line this up: one agent adds a phone link, another uses it, the first ends,
        # and an open on the phone then sweeps the first.
        if first == second or self.agents[first] is None or self.agents[second] is None:
            return
        self.open(first, "phone", "http://localhost:4000/")
        self.open(second, "phone", "http://localhost:4000/")
        self.agent_ends(first)
        # The next open on the phone sweeps the ended agent while the second one still uses the link.
        self.open(second, "phone", "http://example.test/")

    @rule(slot=slots)
    def agent_starts(self, slot):
        if self.agents[slot] is None:
            self.agents[slot] = Agent(self.env)

    @invariant()
    def running_agents_keep_their_tabs_and_links(self):
        tabs, links = self.browser_tabs(), self.phone_links()
        for agent in self.agents:
            if agent is None:
                continue
            for t in TARGETS:
                assert agent.tabs[t] <= tabs, (t, agent.tabs[t] - tabs)
            if agent.tabs["phone"]:
                assert agent.ports <= links, (agent.ports, links)

    def teardown(self):
        # When the last agents close, and one more agent has swept each device, nothing is left.
        try:
            for agent in self.agents:
                if agent is not None:
                    rc, out = agent.run("close")
                    assert rc == 0, (rc, out)
            sweeper = Agent(self.env)
            try:
                for t in TARGETS:
                    rc, out = sweeper.run(*flag(t), "open", "http://example.test/")
                    assert rc == 0, (t, rc, out)
                rc, out = sweeper.run("close")
                assert rc == 0, (rc, out)
            finally:
                sweeper.end()
            assert self.browser_tabs() == set(), self.browser_tabs()
            assert self.phone_links() == set(), self.phone_links()
            left = os.listdir(os.path.join(self.env.state, "tabs"))
            assert left == [], left
        finally:
            for agent in self.agents:
                if agent is not None:
                    agent.end()


# Every example starts processes, so no deadline fits. The counts are Hypothesis' defaults (measured:
# rules 1 and 2 in about 20 s together, rule 3 in about 3 minutes). PBT_EXAMPLES=<n> sets a deeper count
# for one run by hand.
DEEP = {"max_examples": int(os.environ["PBT_EXAMPLES"])} if os.environ.get("PBT_EXAMPLES") else {}
BASE = {"deadline": None, "suppress_health_check": [HealthCheck.too_slow]}
# Failing examples are kept beside the tests and tried first in the next run.
NORMAL = settings(database=DirectoryBasedExampleDatabase(os.path.join(HERE, ".hypothesis")), **BASE, **DEEP)
# --selftest only needs to see a failure on the broken script: it keeps no examples and shrinks none.
SELFTEST = settings(database=None, phases=[Phase.generate], **BASE)


def run_rule(name, script, how):
    """Runs one rule against the script with the settings how; returns None, or the failure text."""
    global ENV
    ENV = Env(script)
    try:
        if name == "addresses":
            how(addresses)()
        elif name == "command_filter":
            rc, out = ENV.run("open", "http://example.test/")
            assert rc == 0, out
            ENV.snapshot()
            how(command_filter)()
        else:
            run_state_machine_as_test(Ownership, settings=how)
        return None
    except AssertionError as e:
        return f"{type(e).__name__}: {str(e)[:600]}"
    finally:
        ENV.close()


# A break of the script per rule, for --selftest: each rule must fail on its broken copy.
BREAKS = {
    "addresses": ("([/?#].*)?$ ]]; then", "(/.*)?$ ]]; then"),
    "command_filter": ("|auto-connect|namespace|new-tab)", "|auto-connect)"),
    "ownership": ('cat "$AB_STATE_DIR/$name.links" >> "$AB_STATE_DIR/$mine.links"',
                  'while read -r id; do "$(adb_bin)" -s "$ANDROID_SERIAL" reverse --remove "tcp:$id" >/dev/null 2>&1 || true; done < "$AB_STATE_DIR/$name.links"'),
}
RULES = ["addresses", "command_filter", "ownership"]


def main():
    selftest = "--selftest" in sys.argv
    wanted = [a for a in sys.argv[1:] if not a.startswith("--")] or RULES
    failed = 0
    for name in wanted:
        script = SCRIPT
        if selftest:
            with open(SCRIPT) as f:
                text = f.read()
            old, new = BREAKS[name]
            assert text.count(old) == 1, f"the break for {name} no longer fits the script"
            # The copy keeps the file name agent-android, which the script expects of its own processes.
            broken_dir = tempfile.mkdtemp(prefix="agent-android-broken.")
            script = os.path.join(broken_dir, "agent-android")
            with open(script, "w") as f:
                f.write(text.replace(old, new))
            os.chmod(script, 0o755)
        failure = run_rule(name, script, SELFTEST if selftest else NORMAL)
        if selftest:
            shutil.rmtree(os.path.dirname(script), ignore_errors=True)
            ok = failure is not None
            print(("ok   " if ok else "FAIL ") + f"{name}: the rule " + ("fails on the broken script" if ok else "does not notice the broken script"))
        else:
            ok = failure is None
            print(("ok   " if ok else "FAIL ") + name + ("" if ok else "\n     " + failure))
        failed += not ok
    print(f"passed {len(wanted) - failed}, failed {failed}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
