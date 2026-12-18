#!/usr/bin/env python3
# claude-sandbox - live permissions for the hardened Claude Desktop sandbox.
# Part of app-misc/claude-desktop[hardened] (gentooplusplus overlay).
#
#   claude-sandbox manager --instance FILE   (started by claude-desktop)
#   claude-sandbox status [--json]
#   claude-sandbox show                      (open the status window)
#   claude-sandbox allow host NAME|IP[:PORT] [--for 1h | --until-quit | --always]
#   claude-sandbox allow mic [--for 15m | --until-quit]
#   claude-sandbox revoke host NAME|IP[:PORT] | mic | all | ID
#   claude-sandbox programs allow|block NAME [--always]   (live mode only)
#   claude-sandbox restart                   (Claude, its sandbox and this manager)
#   claude-sandbox config                    (complete and open your configuration)
#   claude-sandbox about
#
# The manager runs outside the sandbox while Claude runs. It shows a tray icon
# with the current permissions, asks with a desktop notification when Claude
# tries to reach a local address or use the microphone, and changes the
# sandbox's permissions without restarting the app:
#   - network: grants in the sandbox firewall through the network agent
#     (netns-init); names get one line in the sandbox's own /etc/hosts
#   - microphone: an audio broker between the app and PulseAudio/PipeWire;
#     playback works, recording needs a grant, revoking cuts recording
#   - programs (experimental live mode): bind mounts through mount-helper
#   - keyring: a Secret Service bridge; the app keeps its sign-in in your
#     keyring (KDE Wallet, GNOME Keyring, KeePassXC) and sees only its own
#     entries there
# Every decision is logged to the journal (journalctl -t claude-sandbox).
#
# Distributed under the terms of the GNU General Public License v2

import argparse
import collections
import ipaddress
import itertools
import json
import logging
import os
import queue
import re
import shlex
import signal
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.parse
from logging.handlers import SysLogHandler

RUNTIME = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
RT = os.path.join(RUNTIME, "claude-desktop-hardened")
CONTROL_SOCKET = os.path.join(RT, "control.sock")
CONFIG_HOME = os.environ.get("XDG_CONFIG_HOME") or os.path.expanduser("~/.config")
USER_CONF = os.path.join(CONFIG_HOME, "claude-desktop", "hardened.conf")
SYS_CONF = "/etc/claude-desktop/hardened.conf"
ABOUT_PAGE = "/usr/share/claude-desktop/hardened.html"
DESKTOP_ENTRY = "com.anthropic.Claude"
DATA_HOME = os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")
SYSTEM_DESKTOP_FILE = f"/usr/share/applications/{DESKTOP_ENTRY}.desktop"
USER_DESKTOP_FILE = os.path.join(DATA_HOME, "applications", f"{DESKTOP_ENTRY}.desktop")
APP_BIN = "/usr/lib/claude-desktop/claude-desktop"
SANDBOX_INIT = "/usr/libexec/claude-desktop/sandbox-init"
LAUNCHER_NAME = "claude-desktop"

FOREVER = float("inf")
HOSTNAME = re.compile(r"^(?=.{1,253}$)[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?"
                      r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?)*$")
PROGRAM = re.compile(r"^(?!\.{1,2}$)[A-Za-z0-9._+-]{1,64}$")

log = logging.getLogger("claude-sandbox")


def setup_logging(to_journal):
    log.setLevel(logging.INFO)
    if to_journal and os.path.exists("/dev/log"):
        handler = SysLogHandler(address="/dev/log")
        handler.setFormatter(logging.Formatter("claude-sandbox: %(message)s"))
        log.addHandler(handler)
    stderr = logging.StreamHandler()
    stderr.setFormatter(logging.Formatter("claude-sandbox: %(message)s"))
    log.addHandler(stderr)


# --------------------------------------------------------------- helpers ---

def parse_duration(text):
    """'15m', '1h', '90s', '2d' -> seconds; 'quit' -> FOREVER."""
    if text in ("quit", "until-quit"):
        return FOREVER
    m = re.fullmatch(r"(\d+)\s*([smhd]?)", str(text).strip())
    if not m:
        raise ValueError(f"invalid duration {text!r} (use e.g. 15m, 1h, 8h)")
    value = int(m.group(1)) * {"": 60, "s": 1, "m": 60, "h": 3600, "d": 86400}[m.group(2)]
    if not 0 < value <= 31 * 86400:
        raise ValueError("duration must be between 1 second and 31 days")
    return value


def remaining(expires):
    if expires == FOREVER or expires is None:
        return "until Claude quits"
    left = max(0, int(expires - time.time()))
    if left >= 3600:
        return f"{left // 3600} h {left % 3600 // 60} min left"
    if left >= 60:
        return f"{left // 60} min left"
    return f"{left} s left"


def parse_target(text):
    """'nas.local:8080' -> ('nas.local', 8080); '192.168.1.5' -> (..., None)."""
    text = text.strip()
    port = None
    if text.count(":") == 1:
        text, p = text.split(":")
        port = int(p)
        if not 0 < port < 65536:
            raise ValueError("port must be 1-65535")
    try:
        ipaddress.IPv4Address(text)
    except ValueError:
        if not HOSTNAME.match(text):
            raise ValueError(f"{text!r} is neither an IPv4 address nor a host name") from None
    return text, port


def resolve(name, timeout=5):
    """IPv4 addresses of a name, resolved on this computer (not in the sandbox)."""
    try:
        return [str(ipaddress.IPv4Address(name))]
    except ValueError:
        pass
    result = {}

    def work():
        try:
            infos = socket.getaddrinfo(name, None, socket.AF_INET, socket.SOCK_STREAM)
            result["ips"] = sorted({i[4][0] for i in infos})
        except OSError as exc:
            result["error"] = exc
    t = threading.Thread(target=work, daemon=True)
    t.start()
    t.join(timeout)
    if "ips" not in result:
        raise ValueError(f"cannot resolve {name!r}")
    return result["ips"]


HOST_NAME = re.compile(r"^[A-Za-z0-9._-]{1,253}$")


def reverse_name(ip, timeout=2):
    result = {}

    def work():
        try:
            # Shown in notifications and windows, which render markup. Some
            # name services (mDNS) return what another device chose.
            name = socket.gethostbyaddr(ip)[0]
            if HOST_NAME.match(name):
                result["name"] = name
        except OSError:
            pass
    t = threading.Thread(target=work, daemon=True)
    t.start()
    t.join(timeout)
    return result.get("name")


def is_local(ip):
    a = ipaddress.IPv4Address(ip)
    return a.is_private or a.is_link_local or a.is_loopback or a.is_multicast or a in \
        ipaddress.IPv4Network("100.64.0.0/10")


# ---------------------------------------------------------- configuration ---

CONF_REFERENCE = "# === All settings with their defaults ==="
CONF_YOURS = "# === Your settings ==="
CONF_VAR = re.compile(r"^\s*#?\s*(CLAUDE_[A-Z_]+)\+?=", re.M)
CONF_HEADER = f"""\
# Hardened Claude Desktop - your settings (bash syntax)
#
# Read after the system defaults in {SYS_CONF}.
# The app never sees this file, so it cannot widen its own access.
# Lines starting with # have no effect: remove the # in front of a setting
# to change it. Changes apply at the next start - use "Restart Claude" in
# the Claude sandbox icon menu. Full description: man claude-desktop
#
# Below are all settings with their defaults, then your own settings.
# "Always" answers in the sandbox prompts are added at the end.
"""


def conf_template_blocks():
    """The settings part of the system configuration as blocks (separated by
    blank lines), every setting commented out, so they show the defaults."""
    try:
        with open(SYS_CONF) as f:
            text = f.read()
    except OSError:
        return []
    start = text.find("\n# ---")
    body = text[start + 1:] if start >= 0 else text
    blocks = []
    for raw in re.split(r"\n\s*\n", body.strip("\n")):
        lines = [ln if ln.lstrip().startswith("#") or not ln.strip() or ln.startswith(("\t", " "))
                 else "#" + ln for ln in raw.split("\n")]
        blocks.append("\n".join(lines))
    return blocks


def ensure_user_conf():
    """Your configuration lists all settings (commented, with defaults) above
    your own settings. Settings added by a later package version are added in
    the same way. Your own lines are never changed."""
    blocks = conf_template_blocks()
    try:
        with open(USER_CONF) as f:
            current = f.read()
    except FileNotFoundError:
        current = None
    if current is not None and CONF_REFERENCE in current and CONF_YOURS in current:
        known = set(CONF_VAR.findall(current))
        new = [b for b in blocks if CONF_VAR.findall(b) and not set(CONF_VAR.findall(b)) & known]
        if not new:
            return False
        stamp = time.strftime("%Y-%m-%d")
        added = f"# --- Added by a package update ({stamp}) ---\n\n" + "\n\n".join(new) + "\n\n"
        i = current.index(CONF_YOURS)
        text = current[:i] + added + current[i:]
    else:
        text = CONF_HEADER + "\n" + CONF_REFERENCE + "\n\n" + "\n\n".join(blocks) + "\n\n" + CONF_YOURS + "\n"
        if current:
            backup = USER_CONF + ".orig"
            if not os.path.exists(backup):
                with open(backup, "w") as f:
                    f.write(current)
                os.chmod(backup, 0o600)
            text += "\n" + current.rstrip("\n") + "\n"
    os.makedirs(os.path.dirname(USER_CONF), exist_ok=True)
    tmp = USER_CONF + ".tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, USER_CONF)
    return True


def append_user_conf(line, comment):
    """'Always' decisions are written to your configuration, where you can see
    and edit them. The sandbox never sees this file."""
    try:
        ensure_user_conf()
    except OSError as exc:
        log.info("cannot complete %s: %s", USER_CONF, exc)
    with open(USER_CONF, "a") as f:
        f.write(f"# {comment} ({time.strftime('%Y-%m-%d %H:%M')})\n{line}\n")
    os.chmod(USER_CONF, 0o600)


# ------------------------------------------------------------ desktop entry ---

def desktop_sections(text):
    """[(header, lines)] of a .desktop file; the first item has header None."""
    out = [(None, [])]
    for line in text.splitlines():
        m = re.fullmatch(r"\[(.+)\]\s*", line)
        if m:
            out.append((m.group(1), []))
        else:
            out[-1][1].append(line)
    return out


def fix_user_desktop_entry():
    """When Claude Desktop ran unconfined, it wrote its own copy of the desktop
    entry to your applications folder (marked X-Claude-Generated). That copy
    hides the sandbox items of the system entry in the icon's menu. Missing
    actions are added to it; nothing else changes."""
    try:
        with open(USER_DESKTOP_FILE) as f:
            user = f.read()
        with open(SYSTEM_DESKTOP_FILE) as f:
            system = f.read()
    except OSError:
        return False
    if "X-Claude-Generated=true" not in user:
        return False
    have = {h for h, _ in desktop_sections(user)}
    missing = [(h, lines) for h, lines in desktop_sections(system)
               if h and h.startswith("Desktop Action ") and h not in have]
    if not missing:
        return False
    ids = [h.split(" ", 2)[2] for h, _ in missing]
    out, in_entry, done = [], False, False
    for line in user.splitlines():
        if re.fullmatch(r"\[(.+)\]\s*", line):
            in_entry = line.strip() == "[Desktop Entry]"
        if in_entry and line.startswith("Actions=") and not done:
            cur = [a for a in line[8:].split(";") if a]
            line = "Actions=" + ";".join(cur + [i for i in ids if i not in cur]) + ";"
            done = True
        out.append(line)
    text = "\n".join(out).rstrip("\n") + "\n"
    for h, lines in missing:
        body = "\n".join(lines).strip("\n")
        text += f"\n[{h}]\n{body}\n"
    tmp = USER_DESKTOP_FILE + ".tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, USER_DESKTOP_FILE)
    log.info("added %s to %s", ", ".join(ids), USER_DESKTOP_FILE)
    return True


# ----------------------------------------------------------------- restart ---

def descendants(root):
    children = collections.defaultdict(list)
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            with open(f"/proc/{d}/stat") as f:
                stat = f.read()
            ppid = int(stat[stat.rindex(")") + 2:].split()[1])
        except (OSError, ValueError, IndexError):
            continue
        children[ppid].append(int(d))
    out, todo = [], [root]
    while todo:
        for c in children.get(todo.pop(), []):
            out.append(c)
            todo.append(c)
    return out


def cmdline(pid):
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            return [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
    except OSError:
        return []


def quit_app(watch_pid):
    """Asks the app to quit, as closing it would (SIGTERM to sandbox-init,
    which passes it on to the app). Returns False if it was not found."""
    procs = descendants(watch_pid)
    targets = [p for p in procs if cmdline(p)[:1] == [SANDBOX_INIT]] or \
        [p for p in procs if cmdline(p)[:1] == [APP_BIN] and
         not any(a.startswith("--type=") for a in cmdline(p))]
    for p in targets:
        try:
            os.kill(p, signal.SIGTERM)
        except OSError:
            pass
    return bool(targets)


def kill_sandbox(launcher_pid):
    """Ends a sandbox at once: SIGKILL to every process below its launcher,
    which is the network helper, bubblewrap and with it everything inside the
    sandbox, and the launcher's helpers. Unlike a request to quit, this is not
    left to the app. The launcher itself then ends and tidies up."""
    killed = 0
    for p in descendants(launcher_pid):
        if p == os.getpid():
            continue
        try:
            os.kill(p, signal.SIGKILL)
            killed += 1
        except OSError:
            pass
    return killed


def sandbox_roots():
    """Where this user's Claude sandboxes hang in the process tree, seen from
    outside: the launchers (bash running the claude-desktop script), and
    bubblewrap or pasta started for the sandbox whose launcher is gone. These
    run outside the sandbox, where the app cannot start or alter a process."""
    launchers, orphans = [], []
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        try:
            if os.stat(f"/proc/{d}").st_uid != os.getuid():
                continue
        except OSError:
            continue
        cl = cmdline(int(d))
        name = os.path.basename(cl[0]) if cl else ""
        if len(cl) >= 2 and name == "bash" and os.path.basename(cl[1]) == LAUNCHER_NAME:
            launchers.append(int(d))
        elif (name == "bwrap" or name.startswith("pasta")) and SANDBOX_INIT in cl:
            orphans.append(int(d))
    return launchers, orphans


def stop_all():
    """Ends every Claude sandbox of this user at once. Returns the number of
    sandboxes found and of processes killed."""
    launchers, orphans = sandbox_roots()
    targets = set(orphans)
    for root in launchers + orphans:
        targets.update(descendants(root))
    targets.discard(os.getpid())
    killed = 0
    for p in targets:
        try:
            os.kill(p, signal.SIGKILL)
            killed += 1
        except OSError:
            pass
    # The launchers themselves end with SIGTERM, which lets them tidy up. This
    # also ends a second start that is waiting for the sandbox lock: it would
    # otherwise set up a new sandbox as soon as the lock comes free.
    for p in launchers:
        try:
            os.kill(p, signal.SIGTERM)
        except OSError:
            pass
    return len(launchers) or (1 if orphans else 0), killed


def restart_helper(wait_pids, launcher, args, timeout=300):
    """Runs detached from the manager: waits until the previous launcher and
    manager have ended (the app may first ask about running work), then
    starts Claude again, which also starts a new manager."""
    end = time.time() + timeout
    while time.time() < end:
        alive = 0
        for pid in wait_pids:
            try:
                os.kill(pid, 0)
                alive += 1
            except ProcessLookupError:
                pass
        if not alive:
            break
        time.sleep(0.2)
    else:
        log.info("restart cancelled: Claude did not quit within %d s", timeout)
        return 1
    time.sleep(0.5)
    log.info("starting Claude again")
    # The launcher's messages go to a log file: nothing else would show them.
    state = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"),
                         "claude-desktop-hardened")
    try:
        fd = os.open(os.path.join(state, "restart.log"), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        os.dup2(fd, 1)
        os.dup2(fd, 2)
        os.close(fd)
    except OSError:
        pass
    os.execvp(launcher, [launcher, *args])


class JsonClient:
    """Persistent JSON-lines client with request/reply matching and events."""

    def __init__(self, path, on_event=None):
        self.path, self.on_event = path, on_event
        self.sock = None
        self.lock = threading.Lock()
        self.pending = {}
        self.counter = itertools.count(1)

    def connect(self, wait=0.0):
        deadline = time.monotonic() + wait
        while True:
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(self.path)
                self.sock = s
                threading.Thread(target=self._reader, daemon=True).start()
                return True
            except OSError:
                if time.monotonic() >= deadline:
                    return False
                time.sleep(0.25)

    def _reader(self):
        buf = b""
        while True:
            try:
                chunk = self.sock.recv(65536)
            except OSError:
                chunk = b""
            if not chunk:
                self.sock = None
                for slot in self.pending.values():
                    slot["reply"] = {"ok": False, "error": "connection closed"}
                    slot["event"].set()
                return
            buf += chunk
            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                try:
                    msg = json.loads(line)
                except ValueError:
                    continue
                if "event" in msg:
                    if self.on_event:
                        self.on_event(msg)
                elif msg.get("re") in self.pending:
                    slot = self.pending[msg["re"]]
                    slot["reply"] = msg
                    slot["event"].set()

    def request(self, obj, timeout=10):
        if self.sock is None and not self.connect():
            return {"ok": False, "error": "not available"}
        rid = next(self.counter)
        slot = {"event": threading.Event(), "reply": None}
        self.pending[rid] = slot
        try:
            with self.lock:
                self.sock.sendall((json.dumps(dict(obj, req=rid)) + "\n").encode())
            if not slot["event"].wait(timeout):
                return {"ok": False, "error": "timeout"}
            return slot["reply"]
        except OSError as exc:
            return {"ok": False, "error": str(exc)}
        finally:
            self.pending.pop(rid, None)


# ----------------------------------------------------------- audio broker ---
# PulseAudio native protocol: every packet starts with a 20-byte descriptor
# (length, channel, offset hi/lo, flags; big-endian). Channel 0xffffffff
# carries commands as a tagstruct starting with 'L' command, 'L' tag.

PA_CHANNEL_COMMAND = 0xFFFFFFFF
PA_CMD_ERROR, PA_CMD_CREATE_PLAYBACK_STREAM, PA_CMD_CREATE_RECORD_STREAM, PA_CMD_AUTH = 0, 3, 5, 8
PA_ERR_ACCESS = 1
# Shared-memory transport: flags in the packet descriptor and in the version
# field of the AUTH command. Blocks would be attached by the sound server
# outside the sandbox, by an ID the app chooses.
PA_FLAG_SHM_MASK = 0xFF800000
PA_VERSION_MASK = 0x0000FFFF
# Commands that change the audio system or reveal other programs' streams.
PA_BLOCKED = {
    15, 16, 17, 18, 19,          # sample cache: upload, play, remove
    25, 26, 27, 28,              # module and client lists
    29, 30, 31, 32, 33, 34,      # other programs' streams, samples
    36, 38, 39, 40,              # device volume and mute
    44, 45,                      # default sink and source
    7,                           # ask the sound server to exit
    37, 69, 98, 99,              # volume and mute of streams, by index: also other programs' streams
    48, 49, 50,                  # kill clients and streams
    51, 52, 53, 54, 55, 56,      # load and unload modules, autoload
    67, 68,                      # move streams between devices
    70, 71,                      # suspend devices
    87,                          # module extensions (stream restore database)
    90, 96, 97, 100,             # card profile, ports, latency offset
    103, 104,                    # memfd registration, object messages
}


# The highest command number of the protocol (SEND_OBJECT_MESSAGE). Anything
# above is newer than this list and refused.
PA_CMD_MAX = 104
PA_CMD_REPLY = 2
PA_CMD_DELETE_RECORD_STREAM = 6
PA_CMD_KILL_SOURCE_OUTPUT = 50
PA_CMD_RECORD_STREAM_KILLED = 65
PA_CMD_GET_SERVER_INFO = 20
PA_CMD_SUBSCRIBE = 35
# Commands whose content is read here: they create streams or carry properties.
PA_INSPECTED = {3, 5, 9, 35, 80, 81, 82}
PA_INVALID = 0xFFFFFFFF
# Events about devices and the sound server. Not: streams, clients and
# modules, which tell when other programs play or record.
PA_SUBSCRIBE_ALLOWED = 0x0001 | 0x0002 | 0x0080 | 0x0200
PA_FRAME_MAX = 16 * 1024 * 1024
PA_MAX_CONNECTIONS = 32
# Properties a client may set: a description of itself and of what it plays.
# Everything else is dropped. With PipeWire, a stream's properties are the
# properties of its node: they choose what a recording stream is connected to
# (target.object, stream.capture.sink) and can declare the stream a device
# (media.class). PulseAudio loads filter modules on request (filter.want) and
# pauses other programs' streams for some roles (media.role).
PA_PROP_KEEP = re.compile(
    r"^(application\.(name|id|version|icon_name|language|process\.(id|binary|user|host|machine_id|session_id))"
    r"|media\.(name|title|artist|language|icon_name|software|filename)"
    r"|window\.[A-Za-z0-9_.]{1,40}|event\.[A-Za-z0-9_.]{1,40})$")


class PaFormat(Exception):
    """A packet that is not built as the protocol says."""


_PA_FIXED = {b"L": 4, b"V": 4, b"B": 1, b"R": 8, b"r": 8, b"U": 8, b"T": 8, b"a": 6,
             b"1": 0, b"0": 0, b"N": 0}


def _pa_proplist(buf, pos):
    """A property list that starts at pos, after its 'P': the entries as
    (key, raw bytes of the entry), and the position after the list."""
    entries, n = [], len(buf)
    while True:
        if pos >= n:
            raise PaFormat("property list")
        if buf[pos:pos + 1] == b"N":
            return entries, pos + 1
        start = pos
        end = buf.find(b"\0", pos + 1)
        if buf[pos:pos + 1] != b"t" or end < 0:
            raise PaFormat("property key")
        key = buf[pos + 1:end].decode("utf-8", "replace")
        pos = end + 1
        # length as a number, then the value as bytes with the same length
        if buf[pos:pos + 1] != b"L" or buf[pos + 5:pos + 6] != b"x" or pos + 10 > n:
            raise PaFormat("property value")
        length = struct.unpack(">I", buf[pos + 1:pos + 5])[0]
        if struct.unpack(">I", buf[pos + 6:pos + 10])[0] != length or pos + 10 + length > n:
            raise PaFormat("property value")
        pos += 10 + length
        entries.append((key, buf[start:pos]))


def pa_split(buf):
    """The elements of a packet as (tag, raw bytes, value). The value is the
    number for 'L', the text for 't', the entries for a property list 'P',
    and None otherwise."""
    out, pos, n = [], 0, len(buf)
    while pos < n:
        start, tag, value = pos, buf[pos:pos + 1], None
        pos += 1
        if tag in _PA_FIXED:
            if tag == b"L" and pos + 4 <= n:
                value = struct.unpack(">I", buf[pos:pos + 4])[0]
            pos += _PA_FIXED[tag]
        elif tag == b"t":
            end = buf.find(b"\0", pos)
            if end < 0:
                raise PaFormat("string")
            value = buf[pos:end].decode("utf-8", "replace")
            pos = end + 1
        elif tag == b"x":
            if pos + 4 > n:
                raise PaFormat("bytes")
            pos += 4 + struct.unpack(">I", buf[pos:pos + 4])[0]
        elif tag in (b"m", b"v"):
            if pos >= n:
                raise PaFormat("channels")
            pos += 1 + buf[pos] * (1 if tag == b"m" else 4)
        elif tag == b"P":
            value, pos = _pa_proplist(buf, pos)
        elif tag == b"f":
            # a format: its encoding ('B') and a property list of its own
            if buf[pos:pos + 1] != b"B" or buf[pos + 2:pos + 3] != b"P":
                raise PaFormat("format")
            _, pos = _pa_proplist(buf, pos + 3)
        else:
            raise PaFormat(f"unknown element {tag!r}")
        if pos > n:
            raise PaFormat("truncated")
        out.append((tag, buf[start:pos], value))
    return out


def pa_filter_props(elements):
    """The packet again, with its property lists reduced to PA_PROP_KEEP."""
    out = []
    for tag, raw, value in elements:
        if tag == b"P":
            raw = b"P" + b"".join(r for key, r in value if PA_PROP_KEEP.match(key)) + b"N"
        out.append(raw)
    return b"".join(out)


def pa_record_target(elements):
    """What a recording stream asks to be connected to, or None for a
    microphone or the sound server's own choice. The microphone permission
    covers microphones: not what the computer plays (a monitor source), not a
    source chosen by number, and not a single stream of another program."""
    i = next((k for k, e in enumerate(elements) if e[0] == b"a"), None)
    if i is None or i > 3 or len(elements) < i + 4 or elements[i + 1][0] != b"m":
        return "an unreadable request"
    index, name = elements[i + 2], elements[i + 3]
    if index[0] != b"L" or index[2] != PA_INVALID:
        return "a source chosen by number"
    # The sound server reads a name made of digits as a number.
    if name[0] == b"t" and name[2].strip().isdigit():
        return "a source chosen by number"
    if name[0] == b"t" and (name[2].endswith(".monitor") or name[2] == "@DEFAULT_MONITOR@"):
        return f"the monitor source {name[2]}"
    if name[0] not in (b"t", b"N"):
        return "an unreadable request"
    for k, e in enumerate(elements):
        if e[0] == b"P":
            # the number after the property list: a stream of another program
            if k + 1 < len(elements) and (elements[k + 1][0] != b"L" or elements[k + 1][2] != PA_INVALID):
                return "a stream of another program"
            break
    return None


def pa_record_reply_source(payload):
    """The channel, the stream's index on the server and the source name in
    the sound server's reply to CREATE_RECORD_STREAM: channel, stream index,
    buffer sizes, sample spec, channel map, source index, source name, ...
    (None, None, None) if unreadable."""
    try:
        e = pa_split(payload)
    except (PaFormat, struct.error, IndexError):
        return None, None, None
    if len(e) < 4 or e[2][0] != b"L" or e[3][0] != b"L":
        return None, None, None
    name = next((x[2] for x in e[4:] if x[0] == b"t"), None)
    return e[2][2], e[3][2], name


def pa_set_host_name(payload, host):
    """A GET_SERVER_INFO reply with the sandbox's host name in place of this
    computer's: the reply holds package name, version, user name, host name."""
    try:
        e = pa_split(payload)
    except (PaFormat, struct.error, IndexError):
        return payload
    if len(e) < 6 or any(x[0] != b"t" for x in e[2:6]):
        return payload
    raw = [x[1] for x in e]
    raw[5] = b"t" + host.encode() + b"\0"
    return b"".join(raw)


def pa_error_packet(tag):
    payload = b"L" + struct.pack(">I", PA_CMD_ERROR) + b"L" + struct.pack(">I", tag) + \
        b"L" + struct.pack(">I", PA_ERR_ACCESS)
    return struct.pack(">IIIII", len(payload), PA_CHANNEL_COMMAND, 0, 0, 0) + payload


def recv_exact(sock, n):
    data = b""
    while len(data) < n:
        chunk = sock.recv(n - len(data))
        if not chunk:
            raise ConnectionError("closed")
        data += chunk
    return data


class AudioConnection:
    def __init__(self, broker, client):
        self.broker, self.client = broker, client
        self.server = None
        self.recording = False
        self.closed = False
        self.info_tags = set()
        # Recording streams the sound server has yet to confirm, streams this
        # broker deleted again, and the tags of its own delete requests.
        self.record_tags = set()
        # Recording streams the server confirmed: channel -> the stream's index
        # on the server. A revoke ends these streams one by one; the
        # connection stays, so the app can ask for the microphone again
        # (Chromium does not reconnect to the sound server).
        self.record_streams = {}
        self.dead_channels = set()
        # tag of this broker's own request -> (channel, free on reply). The
        # channel of an ended stream is free again once the stream is surely
        # gone (PipeWire reuses the number for the next stream): after the
        # answer to a delete, or after the "stream killed" notice that follows
        # a kill (PipeWire answers a kill before the stream has ended).
        self.own_tags = {}
        self.next_own_tag = 0
        # Both directions write to both sockets: whole packets only.
        self.client_lock = threading.Lock()
        self.server_lock = threading.Lock()

    def to_client(self, data):
        with self.client_lock:
            self.client.sendall(data)

    def to_server(self, data):
        with self.server_lock:
            self.server.sendall(data)

    def refuse_record_reply(self, tag, payload):
        """The reply to CREATE_RECORD_STREAM names the source the stream is
        connected to. A monitor source (what the computer plays) is refused
        even when the request did not name it: the default source is a monitor
        where no microphone is present, and names can be numbers. Returns True
        if the stream was deleted again and the app got an error."""
        channel, index, source = pa_record_reply_source(payload)
        if channel is None:
            # The stream exists on the server, but its channel is unknown here.
            raise ConnectionError("unreadable reply to a recording request")
        if source is not None and not source.endswith(".monitor"):
            if self.broker.core.mic_allowed():
                self.record_streams[channel] = index
                self.update_recording()
                return False
            log.info("audio: recording refused: the microphone was turned off meanwhile")
        else:
            log.info("audio: recording from %s refused: the microphone permission covers "
                     "microphones only", f"the monitor source {source}" if source else "an unreadable reply")
        self.dead_channels.add(channel)
        self.own_request(PA_CMD_DELETE_RECORD_STREAM, channel, channel, True)
        self.to_client(pa_error_packet(tag))
        self.update_recording()
        return True

    def own_request(self, cmd, value, channel, free_on_reply):
        """A request of this broker on the app's connection; the server's
        answer is not passed on."""
        own = 0xF0000000 | (self.next_own_tag & 0x0FFFFFFF)
        self.next_own_tag += 1
        self.own_tags[own] = (channel, free_on_reply)
        body = b"L" + struct.pack(">I", cmd) + b"L" + struct.pack(">I", own) + b"L" + struct.pack(">I", value)
        self.to_server(struct.pack(">IIIII", len(body), PA_CHANNEL_COMMAND, 0, 0, 0) + body)

    def update_recording(self):
        now = bool(self.record_streams or self.record_tags)
        if now != self.recording:
            self.recording = now
            self.broker.core.audio_recording_changed()

    def end_recordings(self):
        """Microphone turned off: the server ends each recording stream and
        tells the app so (RECORD_STREAM_KILLED). Returns how many."""
        streams = list(self.record_streams.items())
        self.record_streams.clear()
        for channel, index in streams:
            self.dead_channels.add(channel)
            self.own_request(PA_CMD_KILL_SOURCE_OUTPUT, index, channel, False)
        self.update_recording()
        return len(streams)

    def close(self):
        self.closed = True
        for s in (self.client, self.server):
            if s is not None:
                try:
                    s.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
                s.close()

    def run(self):
        try:
            self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            self.server.connect(self.broker.real)
        except OSError:
            log.info("audio: %s is not reachable", self.broker.real)
            self.close()
            return
        threading.Thread(target=self.server_to_client, daemon=True).start()
        try:
            self.client_to_server()
        except (OSError, ConnectionError):
            pass
        finally:
            self.broker.forget(self)
            self.close()

    def server_to_client(self):
        try:
            while True:
                desc = recv_exact(self.server, 20)
                length, channel = struct.unpack(">II", desc[:8])
                if length > PA_FRAME_MAX:
                    raise ConnectionError("oversized packet")
                payload = recv_exact(self.server, length)
                # Data of a recording stream this broker deleted again.
                if channel != PA_CHANNEL_COMMAND and channel in self.dead_channels:
                    continue
                if channel == PA_CHANNEL_COMMAND and len(payload) >= 10 \
                        and payload[0:1] == b"L" and payload[5:6] == b"L":
                    cmd, tag = struct.unpack(">I", payload[1:5])[0], struct.unpack(">I", payload[6:10])[0]
                    # Answers to this broker's own requests.
                    if tag in self.own_tags and cmd in (PA_CMD_REPLY, PA_CMD_ERROR):
                        ended, free_on_reply = self.own_tags.pop(tag)
                        # An error: the stream had ended already.
                        if free_on_reply or cmd == PA_CMD_ERROR:
                            self.dead_channels.discard(ended)
                        continue
                    # The server ended a recording stream (also after a revoke);
                    # all of its data came before this notice.
                    if cmd == PA_CMD_RECORD_STREAM_KILLED and len(payload) >= 15 and payload[10:11] == b"L":
                        killed = struct.unpack(">I", payload[11:15])[0]
                        self.dead_channels.discard(killed)
                        self.record_streams.pop(killed, None)
                        self.update_recording()
                    if cmd == PA_CMD_REPLY and tag in self.record_tags:
                        self.record_tags.discard(tag)
                        if self.refuse_record_reply(tag, payload):
                            continue
                    elif cmd == PA_CMD_ERROR and tag in self.record_tags:
                        self.record_tags.discard(tag)
                        self.update_recording()
                    # The reply to GET_SERVER_INFO names this computer.
                    if cmd == PA_CMD_REPLY and tag in self.info_tags:
                        self.info_tags.discard(tag)
                        payload = pa_set_host_name(payload, self.broker.host_name)
                        desc = struct.pack(">I", len(payload)) + desc[4:]
                self.to_client(desc + payload)
        except (OSError, ConnectionError):
            pass
        finally:
            self.close()

    def client_to_server(self):
        while not self.closed:
            desc = recv_exact(self.client, 20)
            length, channel = struct.unpack(">II", desc[:8])
            if length > PA_FRAME_MAX:
                raise ConnectionError("oversized packet")
            if struct.unpack(">I", desc[16:20])[0] & PA_FLAG_SHM_MASK:
                raise ConnectionError("shared memory packet")
            payload = recv_exact(self.client, length)
            if channel == PA_CHANNEL_COMMAND and len(payload) >= 10 and payload[0:1] == b"L" \
                    and payload[5:6] == b"L":
                cmd, tag = struct.unpack(">I", payload[1:5])[0], struct.unpack(">I", payload[6:10])[0]
                if cmd in PA_BLOCKED or cmd > PA_CMD_MAX:
                    self.to_client(pa_error_packet(tag))
                    continue
                if cmd == PA_CMD_CREATE_PLAYBACK_STREAM and not self.broker.speakers:
                    self.to_client(pa_error_packet(tag))
                    continue
                if cmd in PA_INSPECTED:
                    try:
                        elements = pa_split(payload)
                        target = pa_record_target(elements) if cmd == PA_CMD_CREATE_RECORD_STREAM else None
                        if cmd == PA_CMD_SUBSCRIBE:
                            if len(elements) < 3 or elements[2][0] != b"L":
                                raise PaFormat("subscription")
                            mask = struct.pack(">I", elements[2][2] & PA_SUBSCRIBE_ALLOWED)
                            payload = b"".join([elements[0][1], elements[1][1], b"L" + mask]
                                               + [e[1] for e in elements[3:]])
                        else:
                            payload = pa_filter_props(elements)
                    except (PaFormat, struct.error, IndexError) as exc:
                        log.info("audio: command %d refused (%s)", cmd, exc)
                        self.to_client(pa_error_packet(tag))
                        continue
                    if target:
                        log.info("audio: recording from %s refused: the microphone permission "
                                 "covers microphones only", target)
                        self.to_client(pa_error_packet(tag))
                        continue
                    desc = struct.pack(">I", len(payload)) + desc[4:]
                if cmd == PA_CMD_GET_SERVER_INFO:
                    if len(self.info_tags) > 64:
                        self.info_tags.clear()
                    self.info_tags.add(tag)
                if cmd == PA_CMD_CREATE_RECORD_STREAM:
                    if not self.broker.core.mic_request():
                        self.to_client(pa_error_packet(tag))
                        continue
                    # The reply tells which source the server chose.
                    if len(self.record_tags) > 64:
                        self.record_tags.clear()
                    self.record_tags.add(tag)
                    self.update_recording()
                if cmd == PA_CMD_DELETE_RECORD_STREAM and len(payload) >= 15 and payload[10:11] == b"L":
                    self.record_streams.pop(struct.unpack(">I", payload[11:15])[0], None)
                    self.update_recording()
                if cmd == PA_CMD_AUTH:
                    # No shared memory or memfd: the client configuration in
                    # the sandbox asks for that, this enforces it.
                    if len(payload) >= 15 and payload[10:11] == b"L":
                        version = struct.unpack(">I", payload[11:15])[0] & PA_VERSION_MASK
                        payload = payload[:11] + struct.pack(">I", version) + payload[15:]
                    # Credentials let the sound server accept us like any of
                    # your programs; the sandbox's own cookie is not used.
                    creds = struct.pack("iII", os.getpid(), os.getuid(), os.getgid())
                    with self.server_lock:
                        self.server.sendmsg([desc + payload],
                                            [(socket.SOL_SOCKET, socket.SCM_CREDENTIALS, creds)])
                    continue
            self.to_server(desc + payload)


class AudioBroker:
    def __init__(self, core, listen, real, speakers=True, host_name="claude-sandbox"):
        self.core, self.listen, self.real, self.speakers = core, listen, real, speakers
        self.host_name = host_name
        self.conns = set()
        self.lock = threading.Lock()

    def start(self):
        os.makedirs(os.path.dirname(self.listen), exist_ok=True)
        try:
            os.unlink(self.listen)
        except FileNotFoundError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(self.listen)
        os.chmod(self.listen, 0o600)
        srv.listen(16)
        threading.Thread(target=self._accept, args=(srv,), daemon=True).start()

    def _accept(self, srv):
        while True:
            client, _ = srv.accept()
            conn = AudioConnection(self, client)
            with self.lock:
                # Each one is a client of the real sound server, which has a
                # limit for all programs together.
                if len(self.conns) >= PA_MAX_CONNECTIONS:
                    client.close()
                    continue
                self.conns.add(conn)
            threading.Thread(target=conn.run, daemon=True).start()

    def forget(self, conn):
        with self.lock:
            self.conns.discard(conn)
        if conn.recording:
            self.core.audio_recording_changed()

    def recording_active(self):
        with self.lock:
            return any(c.recording and not c.closed for c in self.conns)

    def cut_recording(self):
        with self.lock:
            conns = [c for c in self.conns if c.recording]
        ended = 0
        for c in conns:
            try:
                ended += c.end_recordings()
            except OSError:
                c.close()
        return ended


# ------------------------------------------------------------------- core ---

# ---------------------------------------------------------- keyring bridge ---

SECRETS_NAME = "org.gentooplusplus.ClaudeSandbox.Secrets"
SECRETS_MARK = "claude-desktop-sandbox"
# The names of the attributes the app gives its entries get this prefix in the
# keyring, so the app cannot make an entry that another program's search would
# find (that program would then use a value the app chose). The app sees the
# names without it. libsecret's own schema attribute stays as it is.
SECRETS_PREFIX = SECRETS_MARK + ":"
SECRETS_UNPREFIXED = ("xdg:schema",)
# How long an entry found to carry the mark stays accepted without asking the
# keyring again. Short: keyrings reuse entry paths (KDE Wallet numbers its
# entries anew whenever its service starts).
SECRETS_ITEM_TTL = 30
SECRETS_UPSTREAMS = ("org.freedesktop.secrets", "org.kde.secretservicecompat")
SS = "org.freedesktop.Secret."
SS_ROOT = "/org/freedesktop/secrets"
SS_COLLECTION = re.compile(r"^/org/freedesktop/secrets/(collection|aliases)/[A-Za-z0-9_]+$")
SS_ITEM = re.compile(r"^/org/freedesktop/secrets/(collection|aliases)/[A-Za-z0-9_]+/[A-Za-z0-9_]+$")
SS_SESSION = re.compile(r"^/org/freedesktop/secrets/session/[A-Za-z0-9_]+$")
SS_PROMPT = re.compile(r"^/org/freedesktop/secrets/prompt/[A-Za-z0-9_]+$")
PROVIDERS = {"ksecretd": "KDE Wallet", "kwalletd6": "KDE Wallet", "kwalletd5": "KDE Wallet",
             "gnome-keyring-d": "GNOME Keyring", "keepassxc": "KeePassXC"}


class Denied(Exception):
    pass


class SecretBroker:
    """A Secret Service for the sandbox that keeps the app's secrets in your
    real keyring but shows it only its own entries.

    The app (libsecret, told by SECRET_SERVICE_BUS_NAME to use this bus name)
    talks to this bridge; the bridge passes the calls on to your keyring and
    marks every entry the app creates with the attribute SECRETS_MARK.
    Searches always include the mark, and only marked entries can be read,
    changed or deleted. The app's attribute names get SECRETS_PREFIX in the
    keyring; entries made by earlier versions, without it, are still found. Locking, creating or deleting collections and setting
    aliases are refused. Secrets travel end to end between libsecret and your
    keyring (the session encryption is negotiated between the two); the
    bridge does not decrypt them."""

    def __init__(self):
        self.router = None
        self.upstream = None
        self.provider = None
        self.reason = ""
        self.items, self.sessions, self.prompts = {}, set(), set()
        self.lock = threading.Lock()

    # -------------------------------------------------------------- setup ---
    def start(self):
        try:
            from jeepney import DBusAddress, HeaderFields, MatchRule, MessageType, message_bus
            from jeepney.io.threading import DBusRouter, Proxy, open_dbus_connection
        except ImportError:
            self.reason = "the jeepney module is missing"
            return False
        self.j = sys.modules["jeepney"]
        self.HF, self.MT = HeaderFields, MessageType
        try:
            self.router = DBusRouter(open_dbus_connection(bus="SESSION"))
            self.bus = Proxy(message_bus, self.router)
            owned = set(self.bus.ListNames()[0])
            activatable = set(self.bus.ListActivatableNames()[0])
        except Exception as exc:
            self.reason = f"no session bus ({exc})"
            return False
        self.upstream = next((n for n in SECRETS_UPSTREAMS if n in owned), None) or \
            next((n for n in SECRETS_UPSTREAMS if n in activatable), None)
        if not self.upstream:
            self.reason = "no Secret Service (keyring) on this desktop"
            return False
        self.provider = self._provider_name(self.upstream in owned)
        if self.bus.RequestName(SECRETS_NAME, 4)[0] != 1:  # DO_NOT_QUEUE; 1 = primary owner
            self.reason = "the keyring bridge name is taken (another Claude session?)"
            return False
        self.calls = self.router.filter(MatchRule(type="method_call"), queue=queue.Queue())
        self.signals = self.router.filter(MatchRule(type="signal", interface=SS + "Prompt", member="Completed"),
                                          queue=queue.Queue())
        self.bus.AddMatch(MatchRule(type="signal", sender=self.upstream, interface=SS + "Prompt",
                                    member="Completed"))
        self.DBusAddress = DBusAddress
        threading.Thread(target=self._calls_loop, daemon=True).start()
        threading.Thread(target=self._signals_loop, daemon=True).start()
        log.info("keyring bridge ready: %s (%s)", self.provider, self.upstream)
        return True

    def _provider_name(self, running):
        if running:
            try:
                pid = self.bus.GetConnectionUnixProcessID(self.upstream)[0]
                with open(f"/proc/{pid}/comm") as f:
                    comm = f.read().strip()
                return PROVIDERS.get(comm, comm)
            except Exception:
                pass
        return "KDE Wallet" if "kde" in self.upstream else "your keyring"

    # ------------------------------------------------------------ helpers ---
    def _upstream_call(self, path, iface, member, sig, body, timeout=120):
        m = self.j.new_method_call(self.DBusAddress(path, bus_name=self.upstream, interface=iface),
                                   member, sig or None, tuple(body))
        reply = self.router.send_and_get_reply(m, timeout=timeout)
        if reply.header.message_type == self.MT.error:
            err = reply.header.fields.get(self.HF.error_name, "org.freedesktop.DBus.Error.Failed")
            raise _UpstreamError(err, reply)
        return reply

    @staticmethod
    def _to_keyring(attrs):
        """The app's attributes as stored: prefixed names, plus the mark."""
        out = {(k if k in SECRETS_UNPREFIXED else SECRETS_PREFIX + k): v
               for k, v in dict(attrs).items()}
        out[SECRETS_MARK] = "1"
        return out

    @staticmethod
    def _to_app(attrs):
        """Stored attributes as the app sees them: names without the prefix."""
        return {(k[len(SECRETS_PREFIX):] if k.startswith(SECRETS_PREFIX) else k): v
                for k, v in dict(attrs).items()}

    def _marked_search(self, attrs):
        unlocked, locked = [], []
        legacy = dict(attrs)
        legacy[SECRETS_MARK] = "1"
        # Entries stored with the prefix first, then entries from versions
        # without it (the same search, unprefixed). The app cannot add
        # unprefixed entries any more.
        for query in (self._to_keyring(attrs), legacy):
            r = self._upstream_call(SS_ROOT, SS + "Service", "SearchItems", "a{ss}", (query,))
            unlocked += [i for i in r.body[0] if i not in unlocked]
            locked += [i for i in r.body[1] if i not in locked]
            if not attrs:
                break
        self._remember(*unlocked, *locked)
        return unlocked, locked

    def _remember(self, *paths):
        """Entries the keyring itself reported as carrying the mark."""
        until = time.monotonic() + SECRETS_ITEM_TTL
        with self.lock:
            for k in [k for k, t in self.items.items() if t <= time.monotonic()]:
                del self.items[k]
            for path in paths:
                self.items[path] = until

    def _allowed_item(self, path):
        """True if the entry carries the mark. The keyring is the only source
        for that: a marked search, an entry created through this bridge, or
        the entry's attributes read here. Nothing the app sends counts."""
        if not SS_ITEM.match(path or ""):
            return False
        with self.lock:
            if self.items.get(path, 0) > time.monotonic():
                return True
        try:
            r = self._upstream_call(path, "org.freedesktop.DBus.Properties", "Get", "ss",
                                    (SS + "Item", "Attributes"))
            attrs = r.body[0][1]
        except Exception:
            return False
        if attrs.get(SECRETS_MARK) == "1":
            self._remember(path)
            return True
        return False

    def _upstream_owner(self):
        """The keyring's connection name on the bus, as the bus reports it."""
        try:
            return self.bus.GetNameOwner(self.upstream)[0]
        except Exception:
            return None

    def _note_prompt(self, path):
        if path and path != "/":
            with self.lock:
                self.prompts.add(path)

    # ----------------------------------------------------------- dispatch ---
    def _calls_loop(self):
        while True:
            msg = self.calls.queue.get()
            threading.Thread(target=self._handle, args=(msg,), daemon=True).start()

    def _handle(self, msg):
        f = msg.header.fields
        path, iface, member = f.get(self.HF.path), f.get(self.HF.interface), f.get(self.HF.member)
        sig = f.get(self.HF.signature, "")
        try:
            out_sig, out_body = self._dispatch(path, iface, member, sig, msg.body)
            reply = self.j.new_method_return(msg, out_sig or None, out_body)
        except Denied as exc:
            reply = self.j.new_error(msg, "org.freedesktop.DBus.Error.AccessDenied", "s",
                                     (f"Claude sandbox keyring bridge: {exc}",))
        except _UpstreamError as exc:
            r = exc.reply
            reply = self.j.new_error(msg, exc.name, r.header.fields.get(self.HF.signature), r.body)
        except Exception as exc:
            reply = self.j.new_error(msg, "org.freedesktop.DBus.Error.Failed", "s", (str(exc),))
        if not msg.header.flags & 1:  # NO_REPLY_EXPECTED
            self.router.send(reply)

    def _forward(self, path, iface, member, sig, body):
        r = self._upstream_call(path, iface, member, sig, body)
        return r.header.fields.get(self.HF.signature, ""), r.body

    def _dispatch(self, path, iface, member, sig, body):
        if iface == "org.freedesktop.DBus.Peer" and member == "Ping":
            return "", ()
        if iface == "org.freedesktop.DBus.Properties":
            return self._properties(path, member, sig, body)

        if path == SS_ROOT and iface == SS + "Service":
            if member == "OpenSession":
                out_sig, out = self._forward(path, iface, member, sig, body)
                with self.lock:
                    self.sessions.add(out[1])
                return out_sig, out
            if member == "SearchItems":
                return "aoao", self._marked_search(body[0])
            if member == "ReadAlias":
                return self._forward(path, iface, member, sig, body)
            if member == "Unlock":
                objs = [o for o in body[0] if SS_COLLECTION.match(o) or self._allowed_item(o)]
                out_sig, out = self._forward(path, iface, member, "ao", (objs,))
                self._note_prompt(out[1])
                return out_sig, out
            if member == "GetSecrets":
                items = [o for o in body[0] if self._allowed_item(o)]
                return self._forward(path, iface, member, "aoo", (items, body[1]))
            raise Denied(f"{member} is not allowed")

        if SS_COLLECTION.match(path or "") and iface == SS + "Collection":
            if member == "SearchItems":
                unlocked, locked = self._marked_search(body[0])
                return "ao", (sorted(i for i in unlocked + locked if i.startswith(path + "/")),)
            if member == "CreateItem":
                props, secret, replace = body
                props = dict(props)
                _, attrs = props.get(SS + "Item.Attributes", ("a{ss}", {}))
                props[SS + "Item.Attributes"] = ("a{ss}", self._to_keyring(attrs))
                out_sig, out = self._forward(path, iface, member, sig, (props, secret, replace))
                if out[0] and out[0] != "/":
                    self._remember(out[0])
                self._note_prompt(out[1])
                return out_sig, out
            raise Denied(f"{member} on collections is not allowed")

        if SS_ITEM.match(path or "") and iface == SS + "Item":
            if not self._allowed_item(path):
                raise Denied("this entry does not belong to Claude")
            if member in ("GetSecret", "SetSecret"):
                return self._forward(path, iface, member, sig, body)
            if member == "Delete":
                out_sig, out = self._forward(path, iface, member, sig, body)
                self._note_prompt(out[0])
                with self.lock:
                    self.items.pop(path, None)
                return out_sig, out
            raise Denied(f"{member} is not allowed")

        if SS_SESSION.match(path or "") and iface == SS + "Session" and member == "Close":
            with self.lock:
                known = path in self.sessions
                self.sessions.discard(path)
            if known:
                return self._forward(path, iface, member, sig, body)
            raise Denied("unknown session")

        if SS_PROMPT.match(path or "") and iface == SS + "Prompt" and member in ("Prompt", "Dismiss"):
            with self.lock:
                known = path in self.prompts
            if known:
                return self._forward(path, iface, member, sig, body)
            raise Denied("unknown prompt")
        raise Denied(f"{iface}.{member} is not allowed")

    def _properties(self, path, member, sig, body):
        path = path or ""
        if member not in ("Get", "GetAll", "Set"):
            raise Denied(f"Properties.{member} is not allowed")
        if path == SS_ROOT or SS_COLLECTION.match(path):
            if member == "Set":
                raise Denied("changing the keyring is not allowed")
            out_sig, out = self._forward(path, "org.freedesktop.DBus.Properties", member, sig, body)
            if SS_COLLECTION.match(path):
                mine = self._marked_search({})
                mine = {i for i in mine[0] + mine[1] if i.startswith(path + "/")}
                if member == "GetAll":
                    props = dict(out[0])
                    if "Items" in props:
                        props["Items"] = ("ao", sorted(mine))
                    out = (props,)
                elif body[1] == "Items":
                    out = (("ao", sorted(mine)),)
            return out_sig, out
        if SS_ITEM.match(path):
            if not self._allowed_item(path):
                raise Denied("this entry does not belong to Claude")
            if member == "Set":
                if body[1] == "Attributes":
                    body = (body[0], body[1], ("a{ss}", self._to_keyring(body[2][1])))
                elif body[1] != "Label":
                    raise Denied(f"changing {body[1]} is not allowed")
                return self._forward(path, "org.freedesktop.DBus.Properties", member, sig, body)
            out_sig, out = self._forward(path, "org.freedesktop.DBus.Properties", member, sig, body)
            if member == "GetAll" and "Attributes" in out[0]:
                props = dict(out[0])
                props["Attributes"] = ("a{ss}", self._to_app(props["Attributes"][1]))
                out = (props,)
            elif member == "Get" and body[1] == "Attributes":
                out = (("a{ss}", self._to_app(out[0][1])),)
            return out_sig, out
        raise Denied("no such object")

    # ------------------------------------------------------------ signals ---
    def _signals_loop(self):
        while True:
            msg = self.signals.queue.get()
            path = msg.header.fields.get(self.HF.path)
            # Only the keyring reports the end of a prompt. The app can address
            # signals to this bridge as well; one of its own must not count.
            # The bus fills in the sender, so it cannot be made up.
            sender = msg.header.fields.get(self.HF.sender)
            if not sender or sender != self._upstream_owner():
                log.warning("keyring bridge: ignored a Prompt.Completed signal that did not come "
                            "from the keyring (sender %s)", sender)
                continue
            with self.lock:
                if path not in self.prompts:
                    continue
                self.prompts.discard(path)
            # Entries named in the signal are not taken over: an entry created
            # through this bridge carries the mark and is recognized by it.
            self.router.send(self.j.new_signal(self.DBusAddress(path, interface=SS + "Prompt"),
                                               "Completed", "bv", msg.body))


class _UpstreamError(Exception):
    def __init__(self, name, reply):
        super().__init__(name)
        self.name, self.reply = name, reply


def keyring_advice():
    desktop = os.environ.get("XDG_CURRENT_DESKTOP", "").upper()
    if "KDE" in desktop:
        return ("Turn on KDE Wallet in System Settings > KDE Wallet (package kde-frameworks/kwallet), "
                "then use Restart Claude in the sandbox icon menu.")
    return ("Install GNOME Keyring (app-crypt/gnome-keyring) and have it unlocked at login, or turn on "
            "the Secret Service integration of KeePassXC. Then use Restart Claude in the sandbox icon menu.")


class Grant:
    ids = itertools.count(1)

    def __init__(self, kind, label, expires, **data):
        self.id = f"g{next(Grant.ids)}"
        self.kind, self.label, self.expires, self.data = kind, label, expires, data
        self.created = time.time()

    def as_dict(self):
        return {"id": self.id, "kind": self.kind, "label": self.label,
                "expires": None if self.expires == FOREVER else self.expires,
                "remaining": remaining(self.expires), **self.data}


# ------------------------------------------------------------- link bridge ---

LINKS_NAME = "org.gentooplusplus.ClaudeSandbox.Links"
LINKS_PATH = "/org/gentooplusplus/ClaudeSandbox/Links"
LINK_SCHEMES = ("http", "https", "mailto", "claude")
# Parameters of a mail link that only fill in the message. Others, such as
# "attach", make some mail clients attach local files.
MAILTO_KEEP = ("to", "cc", "bcc", "subject", "body")
LINKS_PER_MINUTE = 20


def checked_link(uri):
    """The link to open, or ValueError. Web, mail and claude:// links only."""
    if not isinstance(uri, str) or not 0 < len(uri) <= 8192 \
            or any(ord(c) < 0x21 or ord(c) == 0x7f for c in uri):
        raise ValueError("not a link")
    parts = urllib.parse.urlsplit(uri)
    scheme = parts.scheme.lower()
    if scheme not in LINK_SCHEMES:
        raise ValueError(f"links of the kind '{scheme or '?'}' are not opened from the sandbox")
    if scheme in ("http", "https") and not parts.hostname:
        raise ValueError("a web link without a host")
    if scheme == "mailto":
        query = [(k, v) for k, v in urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
                 if k.lower() in MAILTO_KEEP]
        uri = urllib.parse.urlunsplit(("mailto", "", parts.path,
                                       urllib.parse.urlencode(query, quote_via=urllib.parse.quote), ""))
    return uri


class LinkBroker:
    """Opens links for the app. The OpenURI portal would also open local files
    and links of every other kind (steam://, vscode://, ...) with programs
    outside the sandbox, often without asking: it opens without a question
    whenever only one program handles a kind of link or file. So the app does
    not reach the portal; its xdg-open asks this service, which passes on web,
    mail and claude:// links only."""

    def __init__(self):
        self.reason = ""
        self.recent = collections.deque()

    def start(self):
        try:
            from jeepney import MatchRule, message_bus
            from jeepney.io.threading import DBusRouter, Proxy, open_dbus_connection
        except ImportError:
            self.reason = "the jeepney module is missing"
            return False
        self.j = sys.modules["jeepney"]
        try:
            self.router = DBusRouter(open_dbus_connection(bus="SESSION"))
            bus = Proxy(message_bus, self.router)
            if bus.RequestName(LINKS_NAME, 4)[0] != 1:  # DO_NOT_QUEUE; 1 = primary owner
                self.reason = "the link service name is taken (another Claude session?)"
                return False
        except Exception as exc:
            self.reason = f"no session bus ({exc})"
            return False
        self.calls = self.router.filter(MatchRule(type="method_call"), queue=queue.Queue())
        threading.Thread(target=self._loop, daemon=True).start()
        log.info("link service ready")
        return True

    def _loop(self):
        HF = self.j.HeaderFields
        while True:
            msg = self.calls.queue.get()
            f = msg.header.fields
            try:
                if (f.get(HF.path), f.get(HF.interface), f.get(HF.member)) != (LINKS_PATH, LINKS_NAME, "Open") \
                        or f.get(HF.signature) != "s":
                    raise ValueError("unknown method")
                self.open(msg.body[0])
                reply = self.j.new_method_return(msg)
            except ValueError as exc:
                reply = self.j.new_error(msg, "org.freedesktop.DBus.Error.AccessDenied", "s",
                                         (f"Claude sandbox: {exc}",))
            except Exception as exc:
                reply = self.j.new_error(msg, "org.freedesktop.DBus.Error.Failed", "s", (str(exc),))
            if not msg.header.flags & 1:  # NO_REPLY_EXPECTED
                self.router.send(reply)

    def open(self, uri):
        try:
            uri = checked_link(uri)
        except ValueError as exc:
            log.info("link refused: %s", exc)
            raise
        now = time.monotonic()
        while self.recent and now - self.recent[0] > 60:
            self.recent.popleft()
        if len(self.recent) >= LINKS_PER_MINUTE:
            log.info("link refused: more than %d links in a minute", LINKS_PER_MINUTE)
            raise ValueError("too many links in a short time")
        self.recent.append(now)
        log.info("opening link (%s)", urllib.parse.urlsplit(uri).scheme)
        m = self.j.new_method_call(self.j.DBusAddress("/org/freedesktop/portal/desktop",
                                                      bus_name="org.freedesktop.portal.Desktop",
                                                      interface="org.freedesktop.portal.OpenURI"),
                                   "OpenURI", "ssa{sv}", ("", uri, {}))
        try:
            reply = self.router.send_and_get_reply(m, timeout=30)
            if reply.header.message_type != self.j.MessageType.error:
                return
        except Exception:
            pass
        # No portal on this desktop: its own opener, outside the sandbox.
        subprocess.Popen(["xdg-open", uri], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL, start_new_session=True)


class Core:
    """Permission state and mechanics; the Qt layer only displays and asks."""

    def __init__(self, inst, ui):
        self.inst, self.ui = inst, ui
        self.lock = threading.RLock()
        self.grants = {}
        self.blocked = collections.deque(maxlen=50)
        self.denied_until = {}
        self.pending_prompts = {}
        self.mic_policy = inst.get("MIC", "ask")
        self.mic_until = FOREVER if self.mic_policy == "allow" else 0.0
        self.hosts_extra = {}
        self.programs_mode = inst.get("PROGRAMS", "all")
        self.programs_live = inst.get("PROGRAMS_LIVE") == "1"
        self.programs_list = [n for n in inst.get("PROGRAMS_LIST", "").split() if n]
        self.program_changes = {}
        self.events = queue.Queue(maxsize=256)
        self.agent = None
        if inst.get("AGENT_SOCKET"):
            self.agent = JsonClient(inst["AGENT_SOCKET"], on_event=self._agent_event)
        self.mounter = JsonClient(inst["MOUNT_SOCKET"]) if inst.get("MOUNT_SOCKET") else None
        self.secrets = SecretBroker() if inst.get("KEYRING") == "own" else None
        self.links = LinkBroker()
        self.keyring = "basic"
        self.keyring_reason = "set to basic in the configuration" if inst.get("KEYRING") == "basic" else ""
        self.audio = None
        if inst.get("AUDIO_SOCKET") and inst.get("PULSE_REAL"):
            self.audio = AudioBroker(self, inst["AUDIO_SOCKET"], inst["PULSE_REAL"],
                                     speakers=inst.get("SPEAKERS", "1") == "1",
                                     host_name=inst.get("SANDBOX_HOSTNAME") or "claude-sandbox")

    def start(self):
        if not self.links.start():
            log.info("link service not available: %s", self.links.reason)
        if self.secrets:
            if self.secrets.start():
                self.keyring = "own"
            else:
                self.keyring_reason = self.secrets.reason
                log.info("keyring bridge not available: %s", self.secrets.reason)
                self.secrets = None
        if self.audio:
            self.audio.start()
        if self.agent:
            threading.Thread(target=self._events_loop, daemon=True).start()
            threading.Thread(target=lambda: self.agent.connect(wait=60), daemon=True).start()

    # ---------------------------------------------------------- status ---
    def status(self):
        with self.lock:
            mic = "on, " + remaining(self.mic_until) if self.mic_until > time.time() else \
                ("off (asks when used)" if self.mic_policy == "ask" else "off")
            return {
                "running": True,
                "network": self.inst.get("NETWORK", "internet"),
                "microphone": mic,
                "recording": bool(self.audio and self.audio.recording_active()),
                "speakers": self.inst.get("SPEAKERS", "1") == "1" and self.audio is not None,
                "programs": {"mode": self.programs_mode, "live": self.programs_live,
                             "list": self.programs_list, "changes": self.program_changes},
                "workspaces": [w for w in self.inst.get("WORKSPACES", "").split("\x1f") if w],
                "grants": [g.as_dict() for g in self.grants.values()],
                "keyring": self.keyring_label(),
                "blocked": list(self.blocked),
            }

    def keyring_label(self):
        if self.keyring == "own":
            return f"own entries in {self.secrets.provider}"
        return "none, sign-in kept in Claude's home folder" + \
            (f" ({self.keyring_reason})" if self.keyring_reason else "")

    def network_label(self):
        return {"internet": "Internet only, local network blocked",
                "lan": "Internet and local network",
                "host": "No network isolation",
                "none": "No network"}.get(self.inst.get("NETWORK"), "unknown")

    # --------------------------------------------------------- network ---
    def _agent_event(self, msg):
        # Called on the thread that also reads the agent's replies: nothing
        # slow here, or grants and revocations time out while the app keeps
        # trying blocked addresses.
        if msg.get("event") == "blocked":
            try:
                self.events.put_nowait(msg)
            except queue.Full:
                pass

    def _events_loop(self):
        while True:
            try:
                self._blocked(self.events.get())
            except Exception as exc:
                log.info("blocked attempt not shown: %s", exc)

    def _blocked(self, msg):
        ip, port, proto = msg.get("ip"), msg.get("port"), msg.get("proto")
        name = reverse_name(ip)
        entry = {"time": time.time(), "ip": ip, "port": port, "proto": proto, "name": name}
        with self.lock:
            self.blocked.appendleft(entry)
            key = ("host", ip, port)
            for k in [k for k, t in self.denied_until.items() if t <= time.time()]:
                del self.denied_until[k]
            # At most three questions at a time; further attempts are listed
            # under "Recently blocked" only.
            asking = sum(1 for k in self.pending_prompts if k[0] == "host")
            if key in self.denied_until or key in self.pending_prompts or asking >= 3:
                self.ui.changed()
                return
            self.pending_prompts[key] = True
        log.info("blocked: %s%s%s", ip, f":{port}" if port else "", f" ({name})" if name else "")
        self.ui.changed()
        self.ui.prompt_network(entry)

    def answer_network(self, entry, decision):
        key = ("host", entry["ip"], entry["port"])
        with self.lock:
            self.pending_prompts.pop(key, None)
        target = entry["ip"] + (f":{entry['port']}" if entry.get("port") else "")
        if decision in ("deny", "dismiss"):
            # Deny: no new question for this address for 5 minutes; a closed
            # notification: for 1 minute.
            with self.lock:
                self.denied_until[key] = time.time() + (300 if decision == "deny" else 60)
            log.info("%s: %s", "denied" if decision == "deny" else "not answered", target)
            self.ui.changed()
            return
        duration = {"allow-1h": 3600, "allow-quit": FOREVER, "allow-always": FOREVER}[decision]
        self.allow_host(entry["ip"], entry.get("port"), duration,
                        always=(decision == "allow-always"), name=entry.get("name"),
                        proto=entry.get("proto") if entry.get("proto") in ("tcp", "udp") else None)

    def allow_host(self, target, port=None, duration=3600, always=False, name=None, proto=None):
        if self.agent is None:
            raise RuntimeError("live network grants need network mode 'internet'")
        host, tport = parse_target(target) if port is None else (target, port)
        port = tport if port is None else port
        ips = resolve(host)
        for ip in ips:
            if not is_local(ip):
                raise ValueError(f"{host} ({ip}) is not a local address; internet "
                                 "addresses are already reachable")
        display_name = name if name else (host if host not in ips else None)
        expires = FOREVER if duration == FOREVER else time.time() + duration
        timeout = None if duration == FOREVER else int(duration)
        for ip in ips:
            r = self.agent.request({"op": "grant", "ip": ip, "port": port, "proto": proto,
                                    "timeout": timeout})
            if not r.get("ok"):
                # The firewall may have accepted it although the reply was
                # lost: take everything back, so that no permission exists
                # that is not shown here.
                for done in ips:
                    self.agent.request({"op": "revoke", "ip": done, "port": port, "proto": proto}, timeout=2)
                raise RuntimeError(f"grant failed: {r.get('error')}")
        label = f"{host}{':' + str(port) if port else ''}"
        if display_name and display_name != host:
            label += f" ({display_name})"
        elif host not in ips:
            label += f" ({', '.join(ips)})"
        with self.lock:
            for g in list(self.grants.values()):
                if g.kind == "host" and g.data.get("ips") == ips and g.data.get("port") == port:
                    del self.grants[g.id]
            grant = Grant("host", label, expires, ips=ips, port=port, proto=proto,
                          host=host, always=always)
            self.grants[grant.id] = grant
            if host not in ips:
                self.hosts_extra[grant.id] = (ips, host)
                self._write_hosts()
            for ip in ips:
                self.denied_until.pop(("host", ip, port), None)
        if always:
            append_user_conf(f'CLAUDE_LAN_ALLOW+=( "{host}{":" + str(port) if port else ""}" )',
                             "added by claude-sandbox (Always)")
        log.info("allowed: %s, %s%s", label, remaining(expires), ", saved to config" if always else "")
        self.ui.changed()
        return grant

    def _write_hosts(self):
        path = self.inst.get("HOSTS_FILE")
        if not path:
            return
        lines = [f"127.0.0.1\tlocalhost {self.inst.get('SANDBOX_HOSTNAME', 'claude-sandbox')}",
                 "::1\tlocalhost"]
        for ips, host in self.hosts_extra.values():
            lines += [f"{ip}\t{host}" for ip in ips]
        # Rewritten in place: the sandbox has this file bind-mounted.
        with open(path, "r+") as f:
            f.seek(0)
            f.write("\n".join(lines) + "\n")
            f.truncate()

    def revoke(self, gid):
        with self.lock:
            grant = self.grants.pop(gid, None)
        if grant is None:
            raise ValueError(f"no grant {gid}")
        if grant.kind == "host":
            for ip in grant.data["ips"]:
                self.agent.request({"op": "revoke", "ip": ip, "port": grant.data.get("port"),
                                    "proto": grant.data.get("proto")})
            with self.lock:
                if self.hosts_extra.pop(gid, None):
                    self._write_hosts()
        elif grant.kind == "mic":
            self.revoke_mic(quiet=True)
        elif grant.kind == "program":
            self.program(grant.data["name"], allow=False, record=False)
        log.info("revoked: %s", grant.label)
        self.ui.changed()

    def revoke_matching(self, text):
        host, port = parse_target(text)
        ips = resolve(host)
        found = [g.id for g in list(self.grants.values()) if g.kind == "host" and
                 (g.data.get("host") == host or set(g.data["ips"]) & set(ips)) and
                 (port is None or g.data.get("port") == port)]
        if not found:
            raise ValueError(f"no grant for {text}")
        for gid in found:
            self.revoke(gid)
        return found

    # ------------------------------------------------------ microphone ---
    def mic_allowed(self):
        return self.mic_until > time.time()

    def mic_request(self, timeout=60):
        """Called by the audio broker when the app opens a recording stream."""
        if self.mic_allowed():
            return True
        if self.mic_policy == "deny":
            return False
        with self.lock:
            if self.denied_until.get(("mic",), 0) > time.time():
                return False
            waiter = self.pending_prompts.get(("mic",))
            if waiter is None:
                waiter = threading.Event()
                self.pending_prompts[("mic",)] = waiter
                ask = True
            else:
                ask = False
        if ask:
            log.info("microphone requested")
            self.ui.prompt_mic()
        waiter.wait(timeout)
        with self.lock:
            if self.pending_prompts.get(("mic",)) is waiter and not waiter.is_set():
                self.pending_prompts.pop(("mic",), None)
                self.denied_until[("mic",)] = time.time() + 60
        return self.mic_allowed()

    def answer_mic(self, decision):
        if decision == "deny":
            with self.lock:
                self.denied_until[("mic",)] = time.time() + 120
            log.info("microphone denied")
        else:
            self.allow_mic({"mic-15m": 900, "mic-1h": 3600, "mic-quit": FOREVER}[decision])
        with self.lock:
            waiter = self.pending_prompts.pop(("mic",), None)
        if waiter:
            waiter.set()
        self.ui.changed()

    def allow_mic(self, duration):
        with self.lock:
            self.mic_until = FOREVER if duration == FOREVER else time.time() + duration
            for g in [g for g in self.grants.values() if g.kind == "mic"]:
                del self.grants[g.id]
            grant = Grant("mic", "Microphone", self.mic_until)
            self.grants[grant.id] = grant
            self.denied_until.pop(("mic",), None)
            waiter = self.pending_prompts.pop(("mic",), None)
        if waiter:
            waiter.set()
        log.info("microphone allowed, %s", remaining(self.mic_until))
        self.ui.changed()

    def revoke_mic(self, quiet=False):
        with self.lock:
            self.mic_until = 0.0
            for g in [g for g in self.grants.values() if g.kind == "mic"]:
                del self.grants[g.id]
        cut = self.audio.cut_recording() if self.audio else 0
        if not quiet:
            log.info("microphone revoked%s", f", {cut} recording stream(s) stopped" if cut else "")
        self.ui.changed()

    def audio_recording_changed(self):
        self.ui.changed()

    # -------------------------------------------------------- programs ---
    def program(self, name, allow, always=False, record=True):
        if not PROGRAM.match(name):
            raise ValueError(f"invalid program name {name!r}")
        if not (self.programs_live and self.mounter):
            raise RuntimeError("program lists apply at start; set CLAUDE_PROGRAMS_LIVE=1 "
                               "for live changes (experimental)")
        r = self.mounter.request({"op": "allow" if allow else "block", "name": name})
        if not r.get("ok"):
            raise RuntimeError(r.get("error", "failed"))
        with self.lock:
            self.program_changes[name] = "allowed" if allow else "blocked"
        if always:
            var = "CLAUDE_PROGRAMS_ALLOW" if (allow and self.programs_mode == "allow") else \
                "CLAUDE_PROGRAMS_DENY" if (not allow and self.programs_mode == "deny") else None
            if var:
                append_user_conf(f'{var}+=( "{name}" )', "added by claude-sandbox (Always)")
        log.info("program %s: %s", name, "allowed" if allow else "blocked")
        self.ui.changed()

    # ----------------------------------------------------------- timer ---
    def tick(self):
        now = time.time()
        expired = []
        with self.lock:
            for g in list(self.grants.values()):
                if g.expires != FOREVER and g.expires <= now:
                    expired.append(g)
        for g in expired:
            if g.kind == "mic":
                self.revoke_mic(quiet=True)
                log.info("microphone grant expired")
            elif g.kind == "host":
                # The kernel already dropped the firewall element (timeout).
                with self.lock:
                    self.grants.pop(g.id, None)
                    if self.hosts_extra.pop(g.id, None):
                        self._write_hosts()
                log.info("expired: %s", g.label)
            self.ui.changed()

    # --------------------------------------------------------- restart ---
    def restart_all(self):
        """Claude, its sandbox and this manager start again and read the
        configuration again. Temporary permissions end with the old sandbox."""
        watch = int(self.inst.get("WATCH_PID") or 0)
        launcher = self.inst.get("LAUNCHER") or "claude-desktop"
        if not watch:
            raise RuntimeError("restart is not available for this session")
        helper = [sys.executable, os.path.abspath(sys.argv[0]), "_restart",
                  "--wait", str(watch), "--wait", str(os.getpid()), "--", launcher, *shlex.split(self.inst.get("LAUNCH_ARGS", ""))]
        subprocess.Popen(helper, start_new_session=True, stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if not quit_app(watch):
            raise RuntimeError("Claude's process was not found")
        log.info("restart requested")

    def stop_now(self):
        """Ends Claude and its sandbox without asking the app."""
        watch = int(self.inst.get("WATCH_PID") or 0)
        if not watch:
            raise RuntimeError("stop is not available for this session")
        log.warning("sandbox stopped at once (%d processes)", kill_sandbox(watch))

    # ------------------------------------------------- control socket ---
    def handle_cli(self, req):
        cmd = req.get("cmd")
        if cmd == "status":
            return {"ok": True, "status": self.status()}
        if cmd == "allow" and req.get("kind") == "host":
            dur = FOREVER if req.get("duration") in ("quit", "always") else \
                parse_duration(req.get("duration", "1h"))
            g = self.allow_host(req["target"], duration=dur, always=req.get("duration") == "always")
            return {"ok": True, "grant": g.as_dict()}
        if cmd == "allow" and req.get("kind") == "mic":
            self.allow_mic(parse_duration(req.get("duration", "15m")))
            return {"ok": True}
        if cmd == "revoke":
            what = req.get("what", "")
            if what == "mic":
                self.revoke_mic()
            elif what == "all":
                for gid in list(self.grants):
                    self.revoke(gid)
                self.revoke_mic(quiet=True)
            elif re.fullmatch(r"g\d+", what):
                self.revoke(what)
            else:
                return {"ok": True, "revoked": self.revoke_matching(what)}
            return {"ok": True}
        if cmd == "program":
            self.program(req["name"], req.get("action") == "allow", always=req.get("always", False))
            return {"ok": True}
        if cmd == "show":
            self.ui.request_show()
            return {"ok": True}
        if cmd == "restart":
            self.restart_all()
            return {"ok": True}
        if cmd == "ping":
            return {"ok": True}
        raise ValueError(f"unknown command {cmd!r}")

    def serve_control(self, path):
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        old = os.umask(0o177)
        srv.bind(path)
        os.umask(old)
        srv.listen(8)

        def serve(conn):
            with conn:
                buf = b""
                while b"\n" not in buf:
                    chunk = conn.recv(65536)
                    if not chunk:
                        return
                    buf += chunk
                try:
                    reply = self.handle_cli(json.loads(buf.split(b"\n", 1)[0]))
                except Exception as exc:
                    reply = {"ok": False, "error": str(exc)}
                conn.sendall((json.dumps(reply) + "\n").encode())

        def loop():
            while True:
                conn, _ = srv.accept()
                threading.Thread(target=serve, args=(conn,), daemon=True).start()
        threading.Thread(target=loop, daemon=True).start()


# ---------------------------------------------------------------- manager ---

def read_instance(path):
    inst = {}
    with open(path) as f:
        for line in f:
            if "=" in line:
                k, v = line.rstrip("\n").split("=", 1)
                inst[k] = v
    return inst


def control_alive():
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(1)
        s.connect(CONTROL_SOCKET)
        s.close()
        return True
    except OSError:
        return False


class PendingUI:
    """Stands in for the Qt interface while it loads, so the brokers can start
    first (the launcher waits for them); questions asked meanwhile are shown
    once the interface is there."""

    def __init__(self):
        self.calls = []

    def __getattr__(self, name):
        def record(*args):
            if name in ("prompt_network", "prompt_mic"):
                self.calls.append((name, args))
        return record

    def replay(self, ui):
        for name, args in self.calls:
            getattr(ui, name)(*args)


def write_ready(instance_file, core):
    path = os.path.join(os.path.dirname(instance_file), "ready")
    with open(path + ".tmp", "w") as f:
        f.write(f"KEYRING={core.keyring}\n")
    os.replace(path + ".tmp", path)


def run_manager(args):
    setup_logging(to_journal=True)
    inst = read_instance(args.instance)
    # A manager that is just shutting down (after a restart) still answers for
    # a moment.
    for _ in range(20):
        if not control_alive():
            break
        time.sleep(0.25)
    else:
        log.info("a sandbox manager is already running")
        return 0

    pending = PendingUI()
    core = Core(inst, pending)
    core.start()
    write_ready(args.instance, core)

    from PyQt6.QtCore import QMetaType, QObject, QTimer, QUrl, pyqtSignal, pyqtSlot, Qt
    from PyQt6.QtDBus import QDBusArgument, QDBusConnection, QDBusMessage, QDBusVariant
    from PyQt6.QtGui import QDesktopServices, QIcon
    from PyQt6.QtWidgets import (QApplication, QComboBox, QDialog, QDialogButtonBox,
                                 QFormLayout, QHBoxLayout, QHeaderView, QInputDialog, QLabel,
                                 QLineEdit, QListWidget, QMenu, QMessageBox, QPushButton,
                                 QSystemTrayIcon, QTableWidget, QTableWidgetItem, QVBoxLayout,
                                 QWidget)

    app = QApplication(sys.argv[:1])
    app.setApplicationName("claude-sandbox")
    # Window titles equal the display name, so Qt does not append it to them.
    TITLE = "Claude Desktop sandbox"
    app.setApplicationDisplayName(TITLE)
    app.setDesktopFileName(DESKTOP_ENTRY)
    app.setQuitOnLastWindowClosed(False)

    def icon(name):
        fallback = QIcon("/usr/share/icons/hicolor/48x48/apps/claude-desktop.png")
        return QIcon.fromTheme(name, fallback)

    def open_about():
        QDesktopServices.openUrl(QUrl.fromLocalFile(ABOUT_PAGE))

    def open_config():
        try:
            ensure_user_conf()
        except OSError as exc:
            log.info("cannot complete %s: %s", USER_CONF, exc)
        QDesktopServices.openUrl(QUrl.fromLocalFile(USER_CONF))

    def open_home():
        home = inst.get("HOME_DIR")
        if home and os.path.isdir(home):
            QDesktopServices.openUrl(QUrl.fromLocalFile(home))

    class Notifier(QObject):
        """Desktop notifications with buttons (org.freedesktop.Notifications)."""

        def __init__(self):
            super().__init__()
            self.bus = QDBusConnection.sessionBus()
            self.callbacks = {}
            for sig, slot in (("ActionInvoked", self.on_action), ("NotificationClosed", self.on_closed)):
                self.bus.connect("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                                 "org.freedesktop.Notifications", sig, slot)

        @staticmethod
        def _u32(v):
            a = QDBusArgument()
            a.add(v, QMetaType.Type.UInt.value)
            return a

        @staticmethod
        def _strings(v):
            a = QDBusArgument()
            a.add(v, QMetaType.Type.QStringList.value)
            return a

        @staticmethod
        def _hints(d):
            a = QDBusArgument()
            a.beginMap(QMetaType.Type.QString.value, QMetaType.fromName(b"QDBusVariant").id())
            for k, v in d.items():
                a.beginMapEntry()
                a.add(k)
                a.add(QDBusVariant(v))
                a.endMapEntry()
            a.endMap()
            return a

        def show(self, summary, body, actions, callback, icon_name="security-medium"):
            flat = [x for pair in actions for x in pair]
            msg = QDBusMessage.createMethodCall("org.freedesktop.Notifications",
                                                "/org/freedesktop/Notifications",
                                                "org.freedesktop.Notifications", "Notify")
            msg.setArguments(["Claude Desktop sandbox", self._u32(0), icon_name, summary, body,
                              self._strings(flat),
                              self._hints({"desktop-entry": DESKTOP_ENTRY, "urgency": 1,
                                           "resident": True}), 0])
            reply = self.bus.call(msg)
            if reply.type() == QDBusMessage.MessageType.ReplyMessage and reply.arguments():
                self.callbacks[int(reply.arguments()[0])] = callback
                return True
            log.info("notification failed: %s", reply.errorMessage())
            return False

        def plain(self, summary, body):
            self.show(summary, body, [], None, "security-high")

        @pyqtSlot(QDBusMessage)
        def on_action(self, msg):
            nid, key = msg.arguments()[0], msg.arguments()[1]
            cb = self.callbacks.pop(int(nid), None)
            if cb:
                cb(str(key))

        @pyqtSlot(QDBusMessage)
        def on_closed(self, msg):
            cb = self.callbacks.pop(int(msg.arguments()[0]), None)
            if cb:
                cb("closed")

    class UI(QObject):
        sig_changed = pyqtSignal()
        sig_prompt_network = pyqtSignal(dict)
        sig_prompt_mic = pyqtSignal()
        sig_show = pyqtSignal()

        def __init__(self):
            super().__init__()
            self.core = None
            self.notifier = Notifier()
            self.status_window = None
            self.review_dialogs = set()
            self.sig_changed.connect(self.refresh, Qt.ConnectionType.QueuedConnection)
            self.sig_prompt_network.connect(self.do_prompt_network, Qt.ConnectionType.QueuedConnection)
            self.sig_prompt_mic.connect(self.do_prompt_mic, Qt.ConnectionType.QueuedConnection)
            self.sig_show.connect(self.show_status, Qt.ConnectionType.QueuedConnection)
            self.tray = QSystemTrayIcon(icon("security-high"))
            self.menu = QMenu()
            self.tray.setContextMenu(self.menu)
            # Rebuilt when opened, so the remaining times are current.
            self.menu.aboutToShow.connect(lambda: self.build_menu(self.core.status()))
            self.tray.activated.connect(self.on_tray_activated)

        # thread-safe entry points used by Core
        def changed(self):
            self.sig_changed.emit()

        def prompt_network(self, entry):
            self.sig_prompt_network.emit(entry)

        def prompt_mic(self):
            self.sig_prompt_mic.emit()

        def request_show(self):
            self.sig_show.emit()

        def on_tray_activated(self, reason):
            if reason == QSystemTrayIcon.ActivationReason.Trigger:
                self.show_status()

        @pyqtSlot(dict)
        def do_prompt_network(self, entry):
            target = entry["ip"] + (f":{entry['port']}" if entry.get("port") else "")
            name = f" ({entry['name']})" if entry.get("name") else ""

            # The app can talk to the notification service too and may
            # replace the text and the buttons of this notification. So no
            # button here grants anything: "Review" opens the status window,
            # which belongs to this manager, and access is allowed there.
            def answer(key):
                self.core.answer_network(entry, "deny" if key == "deny" else "dismiss")
                if key in ("default", "review"):
                    # The request, filled in, in a window of this manager:
                    # the duration (up to Always) is chosen there.
                    self.show_status()
                    self.review_host(target, f"Claude tried to reach {target}{name}.")
            self.notifier.show(
                "Claude wants to reach a local address",
                f"{target}{name}\nThis address is on your local network or this computer. "
                "Review... lets you allow it in a window of the sandbox manager.",
                [("review", "Review..."), ("deny", "Deny")], answer)

        @pyqtSlot()
        def do_prompt_mic(self):
            # As for network prompts: no button here turns the microphone on.
            def answer(key):
                if key in ("default", "review"):
                    # The request keeps waiting; the status window has buttons.
                    self.show_status()
                elif key in ("deny", "closed"):
                    self.core.answer_mic("deny")
            self.notifier.show(
                "Claude wants to use the microphone",
                "Recording starts only if you allow it in the sandbox window (Review). "
                "You can turn it off any time from the Claude sandbox icon.",
                [("review", "Review..."), ("deny", "Deny")], answer,
                "audio-input-microphone")

        # ------------------------------------------------------- tray ---
        def guarded(self, fn, *a, **kw):
            try:
                return fn(*a, **kw)
            except Exception as exc:
                QMessageBox.warning(None, TITLE, str(exc))
                return None

        @pyqtSlot()
        def refresh(self):
            st = self.core.status()
            extra = bool(st["grants"]) or st["network"] in ("lan", "host")
            self.tray.setIcon(icon("security-medium" if extra else "security-high"))
            n = len(st["grants"])
            self.tray.setToolTip(
                f"Claude sandbox\n{self.core.network_label()}\nMicrophone: {st['microphone']}"
                + (f"\n{n} active permission{'s' if n != 1 else ''}" if n else ""))
            self.build_menu(st)
            if self.status_window and self.status_window.isVisible():
                self.status_window.update_view(st)

        def build_menu(self, st):
            m = self.menu
            m.clear()
            title = m.addAction("Claude sandbox: " + self.core.network_label())
            title.setEnabled(False)
            m.addAction("Status and permissions...", self.show_status)
            m.addSeparator()

            net = m.addMenu("Network")
            if st["network"] == "internet":
                net.addAction("Allow a local server...", self.ask_allow_host)
                hosts = [g for g in st["grants"] if g["kind"] == "host"]
                if hosts:
                    net.addSeparator()
                for g in hosts:
                    sub = net.addMenu(f"{g['label']}: {g['remaining']}")
                    sub.addAction("Revoke now", lambda gid=g["id"]: self.guarded(self.core.revoke, gid))
                if st["blocked"]:
                    net.addSeparator()
                    recent = net.addMenu("Recently blocked")
                    seen = set()
                    for b in st["blocked"]:
                        key = (b["ip"], b["port"])
                        if key in seen or len(seen) >= 8:
                            continue
                        seen.add(key)
                        t = b["ip"] + (f":{b['port']}" if b["port"] else "")
                        recent.addAction(f"Allow {t}{' (' + b['name'] + ')' if b['name'] else ''} for 1 hour",
                                         lambda b=b: self.guarded(self.core.allow_host, b["ip"], b["port"], 3600,
                                                                  name=b["name"]))
            else:
                a = net.addAction("Live grants need network mode 'internet'")
                a.setEnabled(False)

            mic = m.addMenu("Microphone")
            state = mic.addAction("Now: " + st["microphone"] + (" (recording)" if st["recording"] else ""))
            state.setEnabled(False)
            if self.core.audio:
                mic.addAction("Allow for 15 minutes", lambda: self.core.allow_mic(900))
                mic.addAction("Allow for 1 hour", lambda: self.core.allow_mic(3600))
                mic.addAction("Allow until Claude quits", lambda: self.core.allow_mic(FOREVER))
                mic.addAction("Turn off now", self.core.revoke_mic)

            prog = m.addMenu("Programs")
            p = st["programs"]
            label = {"all": "All system programs", "allow": "Only allowed programs",
                     "deny": "All except blocked programs"}[p["mode"]]
            a = prog.addAction(label + (" (live)" if p["live"] else ""))
            a.setEnabled(False)
            if p["live"] and p["mode"] != "all":
                prog.addAction("Allow a program...", lambda: self.ask_program(True))
                prog.addAction("Block a program...", lambda: self.ask_program(False))
            else:
                prog.addAction("Edit lists (apply at next start)...", open_config)

            m.addSeparator()
            m.addAction("Open Claude's home folder", open_home)
            m.addAction("Open my configuration", open_config)
            m.addAction("About hardened mode", open_about)
            m.addSeparator()
            m.addAction("Restart Claude", self.confirm_restart)
            m.addAction("Stop Claude now", self.confirm_stop)
            m.addSeparator()
            # What this icon is, for anyone who does not know it yet.
            who = m.addAction("Claude Desktop sandbox manager (hardened mode)")
            who.setEnabled(False)

        def confirm_restart(self):
            box = QMessageBox(QMessageBox.Icon.Question, TITLE,
                              "Restart Claude?",
                              QMessageBox.StandardButton.Cancel)
            box.setInformativeText("Claude, its sandbox and this manager start again and read your "
                                   "configuration again. Permissions granted for this session end; "
                                   "\"Always\" permissions stay.")
            restart = box.addButton("Restart", QMessageBox.ButtonRole.AcceptRole)
            box.setDefaultButton(restart)
            box.exec()
            if box.clickedButton() is restart:
                self.guarded(self.core.restart_all)

        def confirm_stop(self):
            box = QMessageBox(QMessageBox.Icon.Warning, TITLE,
                              "Stop Claude now?",
                              QMessageBox.StandardButton.Cancel)
            box.setInformativeText("Claude and everything in its sandbox end at once. The app is not "
                                   "asked, so work it has not saved is lost. Use this if Claude does "
                                   "not react or does something you did not ask for.")
            stop = box.addButton("Stop now", QMessageBox.ButtonRole.DestructiveRole)
            # Unsaved work is lost: Enter must not stop Claude by accident.
            box.setDefaultButton(QMessageBox.StandardButton.Cancel)
            box.exec()
            if box.clickedButton() is stop:
                self.guarded(self.core.stop_now)

        def ask_program(self, allow):
            name, ok = QInputDialog.getText(None, TITLE,
                                            "Program name (as in /usr/bin):")
            if ok and name.strip():
                self.guarded(self.core.program, name.strip(), allow)

        def ask_allow_host(self, target="", note=""):
            dlg = AllowDialog(self.core, target, note)
            dlg.exec()

        def review_host(self, target, note):
            # One independent window per request, so several can be open.
            dlg = AllowDialog(self.core, target, note)
            # Kept until closed: without a parent, Python would delete it now.
            self.review_dialogs.add(dlg)
            dlg.finished.connect(lambda _result, d=dlg: self.review_dialogs.discard(d))
            dlg.show()
            dlg.raise_()
            dlg.activateWindow()

        def show_status(self):
            if self.status_window is None:
                self.status_window = StatusWindow(self)
            self.status_window.update_view(self.core.status())
            self.status_window.show()
            self.status_window.raise_()
            self.status_window.activateWindow()

    class AllowDialog(QDialog):
        def __init__(self, core, target="", note=""):
            super().__init__()
            self.core = core
            self.setWindowTitle(TITLE)
            form = QFormLayout(self)
            self.target = QLineEdit()
            self.target.setPlaceholderText("nas.local, 192.168.1.50 or 192.168.1.50:8080")
            self.duration = QComboBox()
            self.durations = [("15 minutes", 900), ("1 hour", 3600), ("8 hours", 28800),
                              ("Until Claude quits", FOREVER), ("Always (saved to my configuration)", "always")]
            for label, _ in self.durations:
                self.duration.addItem(label)
            self.duration.setCurrentIndex(1)
            form.addRow(QLabel("<b>Allow a local server</b>"))
            form.addRow(QLabel("Claude will be able to reach this address. Names are resolved "
                               "on this computer; the sandbox only gets this one entry."))
            if note:
                form.addRow(QLabel(note))
            self.target.setText(target)
            form.addRow("Address or name:", self.target)
            form.addRow("For:", self.duration)
            box = QDialogButtonBox(QDialogButtonBox.StandardButton.Ok | QDialogButtonBox.StandardButton.Cancel)
            box.accepted.connect(self.do_accept)
            box.rejected.connect(self.reject)
            form.addRow(box)

        def do_accept(self):
            value = self.durations[self.duration.currentIndex()][1]
            try:
                self.core.allow_host(self.target.text(), duration=FOREVER if value == "always" else value,
                                     always=(value == "always"))
            except Exception as exc:
                QMessageBox.warning(self, TITLE, str(exc))
                return
            self.accept()

    class StatusWindow(QWidget):
        def __init__(self, ui):
            super().__init__()
            self.ui, self.core = ui, ui.core
            self.setWindowTitle(TITLE)
            self.resize(640, 560)
            lay = QVBoxLayout(self)
            self.summary = QLabel()
            self.summary.setTextFormat(Qt.TextFormat.RichText)
            self.summary.setWordWrap(True)
            lay.addWidget(self.summary)

            row = QHBoxLayout()
            row.addWidget(QLabel("Microphone:"))
            for text, dur in (("15 min", 900), ("1 hour", 3600), ("Until quit", FOREVER)):
                b = QPushButton(text)
                b.clicked.connect(lambda _=False, d=dur: self.core.allow_mic(d))
                row.addWidget(b)
            off = QPushButton("Off")
            off.clicked.connect(lambda: self.core.revoke_mic())
            row.addWidget(off)
            row.addStretch()
            self.mic_row = QWidget()
            self.mic_row.setLayout(row)
            lay.addWidget(self.mic_row)

            lay.addWidget(QLabel("<b>Active permissions</b>"))
            self.table = QTableWidget(0, 3)
            self.table.setHorizontalHeaderLabels(["Permission", "Time", ""])
            self.table.horizontalHeader().setSectionResizeMode(0, QHeaderView.ResizeMode.Stretch)
            self.table.verticalHeader().setVisible(False)
            lay.addWidget(self.table)

            lay.addWidget(QLabel("<b>Recently blocked</b> (double-click to allow for 1 hour)"))
            self.blocked = QListWidget()
            self.blocked.itemDoubleClicked.connect(self.allow_blocked)
            lay.addWidget(self.blocked)

            buttons = QHBoxLayout()
            for text, fn in (("Allow a local server...", ui.ask_allow_host),
                             ("Revoke all", self.revoke_all),
                             ("About hardened mode", open_about),
                             ("My configuration", open_config),
                             ("Restart Claude", ui.confirm_restart)):
                b = QPushButton(text)
                b.clicked.connect(fn)
                buttons.addWidget(b)
            buttons.addStretch()
            close = QPushButton("Close")
            close.clicked.connect(self.hide)
            buttons.addWidget(close)
            lay.addLayout(buttons)

            self.timer = QTimer(self)
            self.timer.timeout.connect(lambda: self.update_view(self.core.status()))
            self.timer.start(1000)

        def revoke_all(self):
            for g in self.core.status()["grants"]:
                self.ui.guarded(self.core.revoke, g["id"])
            self.core.revoke_mic(quiet=True)

        def allow_blocked(self, item):
            b = item.data(Qt.ItemDataRole.UserRole)
            self.ui.guarded(self.core.allow_host, b["ip"], b["port"], 3600, name=b["name"])

        def update_view(self, st):
            if not self.isVisible() and self.table.rowCount():
                return
            p = st["programs"]
            prog = {"all": "all system programs", "allow": "only allowed programs",
                    "deny": "all except blocked programs"}[p["mode"]]
            ws = "".join(f"<br>&nbsp;&nbsp;{w}" for w in st["workspaces"]) or " none"
            self.summary.setText(
                f"<b>Network:</b> {self.core.network_label()}<br>"
                f"<b>Microphone:</b> {st['microphone']}{' (recording now)' if st['recording'] else ''}<br>"
                f"<b>Speakers:</b> {'on' if st['speakers'] else 'off'}<br>"
                f"<b>Programs:</b> {prog}{' (live changes on)' if p['live'] else ''}<br>"
                f"<b>Keyring:</b> {st['keyring']}<br>"
                f"<b>Workspace folders:</b>{ws}")
            self.mic_row.setVisible(self.core.audio is not None)
            self.table.setRowCount(len(st["grants"]))
            for row, g in enumerate(st["grants"]):
                self.table.setItem(row, 0, QTableWidgetItem(
                    {"host": "Network: ", "mic": "", "program": "Program: "}.get(g["kind"], "") + g["label"]))
                self.table.setItem(row, 1, QTableWidgetItem(g["remaining"]))
                b = QPushButton("Revoke")
                b.clicked.connect(lambda _=False, gid=g["id"]: self.ui.guarded(self.core.revoke, gid))
                self.table.setCellWidget(row, 2, b)
            self.blocked.clear()
            for b in st["blocked"][:20]:
                t = time.strftime("%H:%M:%S", time.localtime(b["time"]))
                target = b["ip"] + (f":{b['port']}" if b["port"] else "")
                self.blocked.addItem(f"{t}  {target}  {b['proto']}" + (f"  ({b['name']})" if b["name"] else ""))
                self.blocked.item(self.blocked.count() - 1).setData(Qt.ItemDataRole.UserRole, b)

    for fix in (ensure_user_conf, fix_user_desktop_entry):
        try:
            fix()
        except OSError as exc:
            log.info("%s: %s", fix.__name__, exc)

    ui = UI()
    ui.core = core
    core.ui = ui
    pending.replay(ui)
    core.serve_control(CONTROL_SOCKET)
    ui.refresh()
    if QSystemTrayIcon.isSystemTrayAvailable():
        ui.tray.show()
    else:
        log.info("no system tray available; use 'claude-sandbox status'")

    watch = int(inst.get("WATCH_PID", "0") or 0)

    def tick():
        core.tick()
        if watch:
            try:
                os.kill(watch, 0)
            except ProcessLookupError:
                app.quit()
    timer = QTimer()
    timer.timeout.connect(tick)
    timer.start(1000)

    if inst.get("FIRST_START") == "1":
        ui.notifier.show("Claude runs in hardened mode",
                         "It sees only your workspace folders and reaches only the internet. "
                         "The shield icon in the tray shows what is allowed and lets you change it.",
                         [("about", "About hardened mode")],
                         lambda key: open_about() if key == "about" else None, "security-high")
    if inst.get("KEYRING") == "own" and core.keyring != "own":
        state = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"),
                             "claude-desktop-hardened", "keyring-advice-shown")
        if not os.path.exists(state):
            ui.notifier.show("Claude keeps its sign-in without a keyring",
                             f"Reason: {core.keyring_reason}. {keyring_advice()}", [], None, "dialog-password")
            try:
                open(state, "w").close()
            except OSError:
                pass
    elif core.keyring == "own":
        state = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"),
                             "claude-desktop-hardened", "keyring-advice-shown")
        if os.path.exists(state):
            os.unlink(state)
    log.info("manager started (network: %s, microphone: %s, programs: %s%s)",
             inst.get("NETWORK"), core.mic_policy, core.programs_mode,
             ", live" if core.programs_live else "")
    rc = app.exec()
    try:
        os.unlink(CONTROL_SOCKET)
    except OSError:
        pass
    log.info("manager stopped")
    return rc


# -------------------------------------------------------------------- CLI ---

def cli_request(obj):
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(15)
        s.connect(CONTROL_SOCKET)
    except OSError:
        return None
    with s:
        s.sendall((json.dumps(obj) + "\n").encode())
        buf = b""
        while b"\n" not in buf:
            chunk = s.recv(65536)
            if not chunk:
                break
            buf += chunk
    return json.loads(buf.split(b"\n", 1)[0]) if buf else {"ok": False, "error": "no reply"}


def print_status(st):
    labels = {"internet": "internet only (local network and this computer's services blocked)",
              "lan": "internet and local network", "host": "no isolation", "none": "no network"}
    p = st["programs"]
    print("Claude sandbox (hardened): running")
    print(f"  Network:     {labels.get(st['network'], st['network'])}")
    print(f"  Microphone:  {st['microphone']}{' - recording now' if st['recording'] else ''}")
    print(f"  Speakers:    {'on' if st['speakers'] else 'off'}")
    print(f"  Programs:    {p['mode']}{' (live)' if p['live'] else ''}")
    print(f"  Keyring:     {st['keyring']}")
    for w in st["workspaces"]:
        print(f"  Workspace:   {w}")
    print("Active permissions:" if st["grants"] else "Active permissions: none")
    for g in st["grants"]:
        print(f"  {g['id']:<5} {g['kind']:<8} {g['label']:<40} {g['remaining']}")
    if st["blocked"]:
        print("Recently blocked:")
        for b in st["blocked"][:10]:
            t = time.strftime("%H:%M:%S", time.localtime(b["time"]))
            target = b["ip"] + (f":{b['port']}" if b["port"] else "")
            print(f"  {t}  {target:<22} {b['proto']:<4} {b['name'] or ''}")


def main():
    parser = argparse.ArgumentParser(prog="claude-sandbox",
                                     description="Live permissions for the hardened Claude Desktop sandbox.")
    sub = parser.add_subparsers(dest="command", required=True)
    m = sub.add_parser("manager", help="run the tray manager (started by claude-desktop)")
    m.add_argument("--instance", required=True)
    s = sub.add_parser("status", help="show what Claude may access now")
    s.add_argument("--json", action="store_true")
    sub.add_parser("show", help="open the status window")
    a = sub.add_parser("allow", help="allow a local server or the microphone")
    a.add_argument("kind", choices=["host", "mic"])
    a.add_argument("target", nargs="?", help="NAME|IP[:PORT] for host")
    g = a.add_mutually_exclusive_group()
    g.add_argument("--for", dest="duration", help="duration, e.g. 15m, 1h, 8h")
    g.add_argument("--until-quit", action="store_true")
    g.add_argument("--always", action="store_true", help="host only: save to your configuration")
    r = sub.add_parser("revoke", help="withdraw a permission")
    r.add_argument("what", help="mic, all, a grant ID (g3) or NAME|IP[:PORT]")
    p = sub.add_parser("programs", help="live program control (CLAUDE_PROGRAMS_LIVE=1)")
    p.add_argument("action", choices=["allow", "block"])
    p.add_argument("name")
    p.add_argument("--always", action="store_true")
    sub.add_parser("about", help="open the description of hardened mode")
    sub.add_parser("restart", help="restart Claude, its sandbox and this manager")
    sub.add_parser("stop", help="end Claude and its sandbox at once, without asking the app")
    sub.add_parser("config", help="complete your configuration with all settings and open it")
    h = sub.add_parser("_restart", help=argparse.SUPPRESS)
    h.add_argument("--wait", type=int, action="append", required=True)
    h.add_argument("launcher")
    h.add_argument("args", nargs=argparse.REMAINDER)
    args = parser.parse_args()

    if args.command == "manager":
        return run_manager(args)
    if args.command == "about":
        return subprocess.call(["xdg-open", "file://" + ABOUT_PAGE])
    if args.command == "_restart":
        setup_logging(to_journal=True)
        return restart_helper(args.wait, args.launcher, [a for a in args.args if a != "--"])
    if args.command == "stop":
        # Done here, not by the manager: it must work when the manager does not.
        found, killed = stop_all()
        if not found:
            print("Claude (hardened) is not running.", file=sys.stderr)
            return 3
        print(f"Stopped Claude and its sandbox ({killed} processes).")
        return 0
    if args.command == "config":
        ensure_user_conf()
        print(USER_CONF)
        return subprocess.call(["xdg-open", USER_CONF])

    if args.command == "status":
        req = {"cmd": "status"}
    elif args.command == "show":
        req = {"cmd": "show"}
    elif args.command == "allow":
        if args.kind == "host" and not args.target:
            parser.error("allow host needs NAME|IP[:PORT]")
        if args.kind == "mic" and args.always:
            parser.error("--always is not available for the microphone; set CLAUDE_MIC=allow")
        duration = "always" if args.always else "quit" if args.until_quit else \
            (args.duration or ("1h" if args.kind == "host" else "15m"))
        req = {"cmd": "allow", "kind": args.kind, "target": args.target, "duration": duration}
    elif args.command == "revoke":
        req = {"cmd": "revoke", "what": args.what}
    elif args.command == "restart":
        req = {"cmd": "restart"}
    else:
        req = {"cmd": "program", "action": args.action, "name": args.name, "always": args.always}

    reply = cli_request(req)
    if reply is None:
        print("Claude (hardened) is not running, or its sandbox manager is not active.", file=sys.stderr)
        return 3
    if not reply.get("ok"):
        print(f"claude-sandbox: {reply.get('error')}", file=sys.stderr)
        return 1
    if args.command == "status":
        if args.json:
            print(json.dumps(reply["status"], indent=2))
        else:
            print_status(reply["status"])
    elif args.command == "allow" and args.kind == "host":
        print(f"Allowed {reply['grant']['label']}: {reply['grant']['remaining']}")
    else:
        print("Done.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
