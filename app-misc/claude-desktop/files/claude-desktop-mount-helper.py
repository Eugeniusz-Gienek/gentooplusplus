#!/usr/bin/env python3
# mount-helper - part of app-misc/claude-desktop[hardened]. EXPERIMENTAL.
#
# Live program control (CLAUDE_PROGRAMS_LIVE=1). The launcher starts this
# helper inside a user and mount namespace of its own (unshare --user
# --map-current-user --mount --keep-caps). The helper builds the program
# directories the sandbox sees on a shared staging tmpfs, keeps running with
# the namespace's capabilities and serves the sandbox manager, then runs the
# next command (pasta or bubblewrap) without capabilities. bubblewrap's mount
# namespace is a child of this one, so mounts made here later propagate into
# the running sandbox: a program allowed while Claude runs appears in its
# /usr/bin at once, and a revoked one disappears for new commands.
#
# Mode "allow": the staging directories contain only the allowed programs.
# Mode "deny":  the staging directories are bind mounts of the real ones with
#               /dev/null mounted over each blocked program.
#
# Usage: mount-helper STAGE SOCKET MODE NAMES -- COMMAND [ARGS...]
#   NAMES is a comma-separated list (allowed or blocked programs).
#
# Distributed under the terms of the GNU General Public License v2

import ctypes
import json
import os
import re
import signal
import socket
import sys
import threading

MS_BIND = 4096
MS_REC = 16384
MS_SHARED = 1 << 20
MNT_DETACH = 2
PR_SET_PDEATHSIG = 1
NAME = re.compile(r"^[][A-Za-z0-9._+-]{1,64}$")

libc = ctypes.CDLL(None, use_errno=True)


def die(message):
    print("claude-desktop: " + message, file=sys.stderr)
    sys.exit(1)


def _enc(value):
    return value.encode() if value is not None else None


def mount(src, dst, fstype=None, flags=0, data=None):
    if libc.mount(_enc(src), _enc(dst), _enc(fstype), flags, _enc(data)) != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), dst)


def umount(dst):
    if libc.umount2(_enc(dst), MNT_DETACH) != 0:
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err), dst)


def program_dirs():
    """Real program directories (merged-usr symlinks are skipped)."""
    dirs = []
    for d in ("/usr/bin", "/usr/sbin", "/bin", "/sbin"):
        if os.path.isdir(d) and not os.path.islink(d):
            dirs.append(d)
    return dirs


def stage_dir(stage, real):
    return os.path.join(stage, real.strip("/").replace("/", "_"))


class Helper:
    def __init__(self, stage, mode, names):
        self.stage, self.mode = stage, mode
        self.names = set(names)
        self.lock = threading.Lock()

    def setup(self):
        mount("tmpfs", self.stage, "tmpfs", 0, "mode=0755")
        mount(None, self.stage, None, MS_SHARED)
        for real in program_dirs():
            target = stage_dir(self.stage, real)
            os.mkdir(target)
            if self.mode == "deny":
                mount(real, target, None, MS_BIND)
        for name in sorted(self.names):
            self.apply(name, allowed=(self.mode == "allow"), quiet=True)

    def apply(self, name, allowed, quiet=False):
        if not NAME.match(name) or name in (".", ".."):
            raise ValueError(f"invalid program name {name!r}")
        found = False
        for real in program_dirs():
            src = os.path.join(real, name)
            if not os.path.lexists(src):
                continue
            found = True
            dst = os.path.join(stage_dir(self.stage, real), name)
            if self.mode == "allow":
                mounted = os.path.lexists(dst)
                if allowed and not mounted:
                    if os.path.islink(src):
                        # Links stay links (see bind_prog in the launcher); a
                        # target inside a program directory is allowed by
                        # its own name.
                        os.symlink(os.readlink(src), dst)
                    else:
                        open(dst, "w").close()
                        mount(src, dst, None, MS_BIND)
                elif not allowed and mounted:
                    if not os.path.islink(dst):
                        umount(dst)
                    os.unlink(dst)
            else:
                blocked = os.path.ismount(dst)
                if not allowed and not blocked:
                    mount("/dev/null", dst, None, MS_BIND)
                elif allowed and blocked:
                    umount(dst)
        if not found and not quiet:
            raise ValueError(f"program {name!r} not found")

    def handle(self, req):
        op = req.get("op")
        if op == "ping":
            return {"ok": True, "mode": self.mode}
        if op in ("allow", "block"):
            name = str(req.get("name", ""))
            with self.lock:
                self.apply(name, allowed=(op == "allow"))
            return {"ok": True}
        raise ValueError(f"unknown op {op!r}")

    def serve(self, conn):
        buf = b""
        with conn:
            while True:
                chunk = conn.recv(65536)
                if not chunk:
                    return
                buf += chunk
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    req = {}
                    try:
                        req = json.loads(line)
                        reply = self.handle(req)
                    except Exception as exc:
                        req = req if isinstance(req, dict) else {}
                        reply = {"ok": False, "error": str(exc)}
                    reply["re"] = req.get("req")
                    conn.sendall((json.dumps(reply) + "\n").encode())

    def run_server(self, path):
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        old = os.umask(0o177)
        srv.bind(path)
        os.umask(old)
        srv.listen(4)
        while True:
            conn, _ = srv.accept()
            threading.Thread(target=self.serve, args=(conn,), daemon=True).start()


def main():
    try:
        sep = sys.argv.index("--")
    except ValueError:
        die("usage: mount-helper STAGE SOCKET MODE NAMES -- COMMAND [ARGS...]")
    if sep != 5 or len(sys.argv) <= sep + 1:
        die("usage: mount-helper STAGE SOCKET MODE NAMES -- COMMAND [ARGS...]")
    stage, sock, mode, names = sys.argv[1:5]
    command = sys.argv[sep + 1:]
    if mode not in ("allow", "deny"):
        die(f"invalid mode {mode!r}")
    helper = Helper(stage, mode, [n for n in names.split(",") if n])
    try:
        helper.setup()
    except OSError as exc:
        die(f"live program control is not available here ({exc}). "
            "Set CLAUDE_PROGRAMS_LIVE=0 to apply program lists at start instead.")

    parent = os.getpid()
    if os.fork() == 0:
        try:
            ctypes.CDLL(None).prctl(PR_SET_PDEATHSIG, signal.SIGTERM)
            if os.getppid() != parent:
                os._exit(0)
            signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
            os.setsid()
            helper.run_server(sock)
        finally:
            os._exit(0)
    os.execvp(command[0], command)


if __name__ == "__main__":
    main()
