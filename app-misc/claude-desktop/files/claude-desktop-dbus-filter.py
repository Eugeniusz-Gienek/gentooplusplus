#!/usr/bin/env python3
# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2
"""D-Bus filter between the sandboxed Claude app and xdg-dbus-proxy.

The app shows its notifications by calling the desktop's notification
service (org.freedesktop.Notifications) itself. That service takes more
from a program than a text: paths of image files, which the desktop shell
then opens and decodes, the name and icon of any other program, markup, a
reply field, and the ids of other programs' notifications to replace or
close. Its signals go to every program that listens, so a program also
learns which buttons were pressed on other programs' notifications and
what was typed into their reply fields. xdg-dbus-proxy cannot look at
arguments; this filter does.

Every message passes unchanged, except:

- Notify: the program name, icon and desktop entry are Claude's own; the
  summary is plain text and the body is shown as text (markup in it is
  escaped); at most 8 buttons, without the inline reply field; of the
  hints only urgency, suppress-sound, transient and resident stay. A
  replaces_id counts only for one of the app's own notifications. At most
  30 notifications a minute.
- CloseNotification: only for the app's own notifications.
- The service's signals reach the app only for its own notifications.

A call the filter refuses goes on renamed and without arguments, so
xdg-dbus-proxy answers it with AccessDenied.

Usage: dbus-filter [--fd=N] [--app-name=N] [--icon=I] [--desktop-entry=D]
                   UPSTREAM_SOCKET LISTEN_SOCKET
With --fd, the filter writes "y" to file descriptor N once it listens and
exits when the other end of N is closed (the launcher ends).
"""

import argparse
import array
import collections
import html
import os
import re
import select
import socket
import struct
import sys
import threading
import time

from jeepney.low_level import HeaderFields, Parser

NOTIFY_IFACE = "org.freedesktop.Notifications"
NOTIFY_MEMBERS = ("Notify", "CloseNotification", "GetCapabilities", "GetServerInformation")
NOTIFY_SIGNATURE = "susssasa{sv}i"
NOTIFY_SIGNALS = ("NotificationClosed", "ActionInvoked", "ActivationToken", "NotificationReplied")
REFUSED_MEMBER = "RefusedByClaudeSandbox"

MAX_MESSAGE = 128 * 1024 * 1024      # the D-Bus limit
MAX_AUTH = 16 * 1024
MAX_FDS = 253                        # SCM_MAX_FD
NOTIFY_PER_MINUTE = 30
MAX_OWN_IDS = 512
SUMMARY_MAX = 300
BODY_MAX = 2000
ACTIONS_MAX = 8
ACTION_KEY_MAX = 200
ACTION_LABEL_MAX = 100
TIMEOUT_MAX = 3600 * 1000

# Header field codes, message types and flags (D-Bus specification).
F_PATH, F_INTERFACE, F_MEMBER, F_REPLY_SERIAL, F_SIGNATURE, F_UNIX_FDS = 1, 2, 3, 5, 8, 9
T_CALL, T_RETURN, T_ERROR, T_SIGNAL = 1, 2, 3, 4
NO_REPLY_EXPECTED = 0x1

CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
CONTROL_ALL = re.compile(r"[\x00-\x1f\x7f-\x9f]")


def log(text):
    print(f"dbus-filter: {text}", file=sys.stderr, flush=True)


class ProtocolError(Exception):
    pass


class State:
    """What all connections of the app share: the ids of its notifications
    (as the notification service returned them) and the rate limit."""

    def __init__(self, cfg):
        self.cfg = cfg
        self.lock = threading.Lock()
        self.own = collections.OrderedDict()
        self.shown = collections.deque()

    def add(self, nid):
        with self.lock:
            self.own[nid] = True
            self.own.move_to_end(nid)
            while len(self.own) > MAX_OWN_IDS:
                self.own.popitem(last=False)

    def owns(self, nid):
        with self.lock:
            return nid in self.own

    def may_show(self):
        now = time.monotonic()
        with self.lock:
            while self.shown and now - self.shown[0] > 60:
                self.shown.popleft()
            if len(self.shown) >= NOTIFY_PER_MINUTE:
                return False
            self.shown.append(now)
            return True


# ------------------------------------------------------------- messages ---
def message_length(buf):
    """Total length of the message at the start of buf (needs 16 bytes)."""
    if buf[0:1] == b"l":
        e = "<"
    elif buf[0:1] == b"B":
        e = ">"
    else:
        raise ProtocolError("not a D-Bus message")
    if buf[3] != 1:
        raise ProtocolError("unknown protocol version")
    body_len, _serial, fields_len = struct.unpack_from(e + "III", buf, 4)
    end = 16 + fields_len
    total = end + (-end % 8) + body_len
    if total > MAX_MESSAGE:
        raise ProtocolError("message too large")
    return total


def header_fields(msg):
    """(type, flags, serial, {code: value}) of a complete message."""
    e = "<" if msg[0:1] == b"l" else ">"
    _body_len, serial, fields_len = struct.unpack_from(e + "III", msg, 4)
    end = 16 + fields_len
    fields = {}
    pos = 16
    try:
        while True:
            pos += -pos % 8
            if pos >= end:
                break
            code = msg[pos]
            n = msg[pos + 1]
            sig = msg[pos + 2:pos + 2 + n]
            pos += n + 3
            if sig in (b"s", b"o"):
                pos += -pos % 4
                (size,) = struct.unpack_from(e + "I", msg, pos)
                value = msg[pos + 4:pos + 4 + size].decode("utf-8")
                pos += size + 5
            elif sig == b"g":
                size = msg[pos]
                value = msg[pos + 1:pos + 1 + size].decode("ascii")
                pos += size + 2
            elif sig == b"u":
                pos += -pos % 4
                (value,) = struct.unpack_from(e + "I", msg, pos)
                pos += 4
            elif sig == b"y":
                value = msg[pos]
                pos += 1
            else:
                raise ProtocolError("unexpected header field")
            if pos > end:
                raise ProtocolError("malformed header")
            fields[code] = value
    except (IndexError, struct.error, UnicodeDecodeError) as err:
        raise ProtocolError("malformed header") from err
    return msg[1], msg[2], serial, fields


def parse(msg):
    parser = Parser()
    parser.add_data(msg)
    m = parser.get_next_message()
    if m is None:
        raise ProtocolError("incomplete message")
    return m


def refused(msg, serial):
    """The call renamed and without arguments; the proxy refuses it."""
    m = parse(msg)
    m.header.fields[HeaderFields.member] = REFUSED_MEMBER
    m.header.fields.pop(HeaderFields.signature, None)
    m.header.fields.pop(HeaderFields.unix_fds, None)
    m.body = ()
    return m.serialise(serial=serial)


def plain(text, limit):
    return CONTROL_ALL.sub(" ", str(text))[:limit]


def as_text(body):
    """Body text with any markup shown as text. Entities the app wrote
    (it escapes &, < and >) keep their meaning."""
    text = CONTROL.sub("", html.unescape(str(body)))[:BODY_MAX]
    return html.escape(text, quote=False)


def clean_actions(actions):
    out = []
    pairs = list(zip(actions[0::2], actions[1::2]))
    for key, label in pairs:
        key = plain(key, ACTION_KEY_MAX)
        if key == "inline-reply" or not key:
            continue
        out += [key, plain(label, ACTION_LABEL_MAX)]
        if len(out) >= 2 * ACTIONS_MAX:
            break
    return out


def clean_hints(hints, cfg):
    out = {"desktop-entry": ("s", cfg.desktop_entry)}
    sig, value = hints.get("urgency", ("", None))
    if sig in ("y", "n", "q", "i", "u", "x", "t") and isinstance(value, int):
        out["urgency"] = ("y", max(0, min(2, value)))
    for key in ("suppress-sound", "transient", "resident"):
        sig, value = hints.get(key, ("", None))
        if sig == "b":
            out[key] = ("b", bool(value))
    return out


def sanitized_notify(msg, serial, state):
    """The Notify call with Claude's own name and icon and plain content,
    or None if it cannot be passed on."""
    m = parse(msg)
    if m.header.fields.get(HeaderFields.signature) != NOTIFY_SIGNATURE:
        return None
    _app, replaces, _icon, summary, body, actions, hints, timeout = m.body
    cfg = state.cfg
    m.body = (
        cfg.app_name,
        replaces if replaces and state.owns(replaces) else 0,
        cfg.icon,
        plain(summary, SUMMARY_MAX),
        as_text(body),
        clean_actions(actions),
        clean_hints(hints, cfg),
        max(-1, min(TIMEOUT_MAX, timeout)),
    )
    return m.serialise(serial=serial)


# ----------------------------------------------------------- connection ---
def recv(sock):
    fds = array.array("i")
    data, anc, flags, _ = sock.recvmsg(65536, socket.CMSG_SPACE(MAX_FDS * fds.itemsize),
                                       socket.MSG_CMSG_CLOEXEC)
    for level, kind, cdata in anc:
        if level == socket.SOL_SOCKET and kind == socket.SCM_RIGHTS:
            fds.frombytes(cdata[:len(cdata) - len(cdata) % fds.itemsize])
    if flags & socket.MSG_CTRUNC:
        for fd in fds:
            os.close(fd)
        raise ProtocolError("too many file descriptors")
    return data, list(fds)


def send(sock, data, fds=()):
    try:
        if fds:
            n = sock.sendmsg([data], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))])
            data = data[n:]
        if data:
            sock.sendall(data)
    finally:
        for fd in fds:
            os.close(fd)


class Connection:
    """One D-Bus connection of the app: client <-> filter <-> proxy."""

    def __init__(self, client, upstream, state):
        self.client = client
        self.upstream = upstream
        self.state = state
        self.begun = threading.Event()
        self.lock = threading.Lock()
        self.pending = {}        # serial of the app's Notify calls awaiting a reply
        self.closed = False

    def start(self):
        for target in (self.client_to_bus, self.bus_to_client):
            threading.Thread(target=self.run, args=(target,), daemon=True).start()

    def run(self, target):
        try:
            target()
        except ProtocolError as err:
            log(f"connection closed: {err}")
        except OSError:
            pass
        finally:
            self.close()

    def close(self):
        with self.lock:
            if self.closed:
                return
            self.closed = True
        for s in (self.client, self.upstream):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
            s.close()

    # The authentication lines pass unchanged; messages start after the
    # app's BEGIN line.
    def client_to_bus(self):
        buf = b""
        while not self.begun.is_set():
            data, fds = recv(self.client)
            for fd in fds:
                os.close(fd)
            if not data:
                return
            buf += data
            while b"\r\n" in buf:
                line, rest = buf.split(b"\r\n", 1)
                if line.lstrip(b"\0") == b"BEGIN":
                    self.begun.set()
                    send(self.upstream, buf[:len(buf) - len(rest)])
                    buf = rest
                    break
                send(self.upstream, line + b"\r\n")
                buf = rest
            if len(buf) > MAX_AUTH:
                raise ProtocolError("authentication too long")
        self.messages(self.client, self.upstream, self.from_client, buf)

    def bus_to_client(self):
        # Replies to the app's authentication lines start with a capital
        # letter other than B (OK, REJECTED, DATA, ERROR, AGREE_UNIX_FD);
        # messages, which the bus sends only after BEGIN, with l or B.
        buf = b""
        while True:
            while buf:
                if self.begun.is_set() and buf[0:1] in (b"l", b"B"):
                    self.messages(self.upstream, self.client, self.from_bus, buf)
                    return
                if b"\r\n" not in buf:
                    break
                line, buf = buf.split(b"\r\n", 1)
                send(self.client, line + b"\r\n")
            if len(buf) > MAX_AUTH:
                raise ProtocolError("authentication reply too long")
            data, fds = recv(self.upstream)
            for fd in fds:
                os.close(fd)
            if not data:
                return
            buf += data

    def messages(self, src, dst, handle, buf):
        fds = collections.deque()
        while True:
            while len(buf) >= 16:
                total = message_length(buf)
                if len(buf) < total:
                    break
                msg, buf = buf[:total], buf[total:]
                mtype, flags, serial, fields = header_fields(msg)
                n = fields.get(F_UNIX_FDS, 0)
                if n > len(fds):
                    raise ProtocolError("file descriptors missing")
                mfds = [fds.popleft() for _ in range(n)]
                out = handle(msg, mtype, flags, serial, fields, n)
                if out is None:
                    for fd in mfds:
                        os.close(fd)
                else:
                    send(dst, out, mfds)
            data, new = recv(src)
            fds.extend(new)
            if len(fds) > MAX_FDS:
                raise ProtocolError("too many file descriptors")
            if not data:
                return
            buf += data

    def from_client(self, msg, mtype, flags, serial, fields, n_fds):
        if mtype != T_CALL or fields.get(F_MEMBER) not in NOTIFY_MEMBERS:
            return msg
        iface = fields.get(F_INTERFACE)
        if iface is None:
            log(f"refused {fields.get(F_MEMBER)} without an interface")
            return refused(msg, serial)
        if iface != NOTIFY_IFACE:
            return msg
        member = fields[F_MEMBER]
        if member == "Notify":
            out = None
            if n_fds:
                log("refused a notification with file descriptors")
            elif not self.state.may_show():
                log(f"refused a notification: more than {NOTIFY_PER_MINUTE} a minute")
            else:
                out = sanitized_notify(msg, serial, self.state)
                if out is None:
                    log("refused a notification with unexpected arguments")
            if out is None:
                return refused(msg, serial)
            if not flags & NO_REPLY_EXPECTED:
                with self.lock:
                    self.pending[serial] = True
            return out
        if member == "CloseNotification":
            m = parse(msg)
            if fields.get(F_SIGNATURE) != "u" or n_fds or not self.state.owns(m.body[0]):
                log("refused closing a notification that is not Claude's")
                return refused(msg, serial)
        return msg

    def from_bus(self, msg, mtype, flags, serial, fields, n_fds):
        if mtype in (T_RETURN, T_ERROR):
            reply_to = fields.get(F_REPLY_SERIAL)
            with self.lock:
                notify = self.pending.pop(reply_to, False)
            if notify and mtype == T_RETURN and fields.get(F_SIGNATURE) == "u" and not n_fds:
                self.state.add(parse(msg).body[0])
            return msg
        if mtype == T_SIGNAL and fields.get(F_INTERFACE) == NOTIFY_IFACE:
            if fields.get(F_MEMBER) not in NOTIFY_SIGNALS or n_fds:
                return None
            sig = fields.get(F_SIGNATURE, "")
            if not sig.startswith("u"):
                return None
            # Ids stay known after NotificationClosed: every connection of
            # the app gets the signal, and the service does not reuse ids.
            if not self.state.owns(parse(msg).body[0]):
                return None
            return msg
        return msg


# ------------------------------------------------------------------ main ---
def main():
    ap = argparse.ArgumentParser(description="D-Bus filter for the Claude sandbox")
    ap.add_argument("--fd", type=int)
    ap.add_argument("--app-name", default="Claude")
    ap.add_argument("--icon", default="claude-desktop")
    ap.add_argument("--desktop-entry", default="com.anthropic.Claude")
    ap.add_argument("upstream")
    ap.add_argument("listen")
    cfg = ap.parse_args()
    state = State(cfg)

    old = os.umask(0o077)
    try:
        if os.path.exists(cfg.listen):
            os.unlink(cfg.listen)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM | socket.SOCK_CLOEXEC)
        server.bind(cfg.listen)
        server.listen(16)
    finally:
        os.umask(old)

    poller = select.poll()
    poller.register(server, select.POLLIN)
    if cfg.fd is not None:
        os.write(cfg.fd, b"y")
        poller.register(cfg.fd, select.POLLERR | select.POLLHUP)

    while True:
        for fd, _ in poller.poll():
            if fd == cfg.fd:
                try:
                    os.unlink(cfg.listen)
                except OSError:
                    pass
                os._exit(0)
            client, _ = server.accept()
            upstream = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM | socket.SOCK_CLOEXEC)
            try:
                upstream.connect(cfg.upstream)
            except OSError as err:
                log(f"cannot reach the D-Bus proxy: {err}")
                client.close()
                upstream.close()
                continue
            Connection(client, upstream, state).start()


if __name__ == "__main__":
    main()
