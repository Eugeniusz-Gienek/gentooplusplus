#!/usr/bin/env python3
# netns-init - part of app-misc/claude-desktop[hardened].
#
# Started by pasta as root of the sandbox's own user and network namespace.
# Loads the nftables rules that keep the app away from this computer's
# localhost services and the local network, starts the network agent and then
# runs the next command (landlock-scope and bubblewrap, which drops back to
# your user). The app ends up in a nested user namespace without capabilities,
# so it cannot change these rules.
#
# The network agent stays in this namespace while the app runs. It listens on
# a socket outside the sandbox for the sandbox manager (claude-sandbox):
# it adds and removes live grants, and reports blocked connection attempts
# (seen through "nft monitor trace") so the manager can ask you.
#
# Usage: netns-init RULES-FILE|- AGENT-SOCKET|- COMMAND [ARGS...]
#
# Distributed under the terms of the GNU General Public License v2

import collections
import ctypes
import ipaddress
import json
import os
import re
import signal
import socket
import subprocess
import sys
import threading
import time

TABLE = ("inet", "claude_sandbox")
PR_SET_PDEATHSIG = 1


def die(message):
    print("claude-desktop: " + message, file=sys.stderr)
    sys.exit(1)


def nft(*args, stdin=None):
    return subprocess.run(["nft", *args], input=stdin, capture_output=True, text=True)


# ------------------------------------------------------------------ agent ---

class Agent:
    def __init__(self, path):
        self.path = path
        self.clients = []
        self.lock = threading.Lock()
        self.recent = {}
        self.window = []
        # Events from before the manager connected are kept and delivered
        # when it does.
        self.backlog = collections.deque(maxlen=20)

    def broadcast(self, obj):
        data = (json.dumps(obj) + "\n").encode()
        with self.lock:
            if not self.clients:
                self.backlog.append(data)
                return
            for conn in list(self.clients):
                try:
                    conn.sendall(data)
                except OSError:
                    self.clients.remove(conn)

    # Only packets to blocked destinations carry nftrace, so every traced
    # packet is a blocked attempt. Repeats within 15 seconds are dropped.
    def trace_loop(self):
        pat_daddr = re.compile(r"\bip daddr (\d+\.\d+\.\d+\.\d+)")
        pat_port = re.compile(r"\b(tcp|udp) dport (\d+)")
        pat_proto = re.compile(r"\bip protocol (\w+)")
        proc = subprocess.Popen(["nft", "monitor", "trace"], stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, text=True)
        for line in proc.stdout:
            if " packet: " not in line:
                continue
            m = pat_daddr.search(line)
            if not m:
                continue
            ip = m.group(1)
            pm = pat_port.search(line)
            proto = pm.group(1) if pm else (pat_proto.search(line).group(1)
                                            if pat_proto.search(line) else "ip")
            port = int(pm.group(2)) if pm else None
            key = (ip, port, proto)
            now = time.monotonic()
            if now - self.recent.get(key, 0) < 15:
                continue
            # A scan of many addresses and ports must not grow this table
            # without limit, nor flood the manager: at most 20 reports in
            # 10 seconds; the attempts stay blocked either way.
            if len(self.recent) > 4096:
                self.recent = {k: t for k, t in self.recent.items() if now - t < 15}
                if len(self.recent) > 4096:
                    self.recent.clear()
            self.recent[key] = now
            self.window = [t for t in self.window if now - t < 10]
            if len(self.window) >= 20:
                continue
            self.window.append(now)
            self.broadcast({"event": "blocked", "ip": ip, "port": port, "proto": proto})

    @staticmethod
    def elements(ip, port, proto, timeout):
        suffix = f" timeout {int(timeout)}s" if timeout else ""
        if port is None:
            return [("grant_hosts", f"{ip}{suffix}")]
        protos = [proto] if proto in ("tcp", "udp") else ["tcp", "udp"]
        return [("grant_ports", f"{ip} . {p} . {int(port)}{suffix}") for p in protos]

    def handle(self, req):
        op = req.get("op")
        if op == "ping":
            return {"ok": True}
        if op in ("grant", "revoke"):
            ip = str(ipaddress.IPv4Address(req["ip"]))
            port = req.get("port")
            if port is not None and not 0 < int(port) < 65536:
                raise ValueError("invalid port")
            proto = req.get("proto")
            timeout = req.get("timeout") if op == "grant" else None
            if timeout is not None and not 0 < int(timeout) <= 31 * 86400:
                raise ValueError("invalid timeout")
            for set_name, elem in self.elements(ip, port, proto, None):
                nft("delete", "element", *TABLE, set_name, "{ " + elem + " }")
            if op == "grant":
                for set_name, elem in self.elements(ip, port, proto, timeout):
                    r = nft("add", "element", *TABLE, set_name, "{ " + elem + " }")
                    if r.returncode != 0:
                        raise RuntimeError(r.stderr.strip() or "nft failed")
            return {"ok": True}
        if op == "list":
            out = {}
            for set_name in ("grant_hosts", "grant_ports"):
                r = nft("-j", "list", "set", *TABLE, set_name)
                out[set_name] = json.loads(r.stdout) if r.returncode == 0 else None
            return {"ok": True, "sets": out}
        raise ValueError(f"unknown op {op!r}")

    def serve(self, conn):
        with self.lock:
            self.clients.append(conn)
            while self.backlog:
                try:
                    conn.sendall(self.backlog.popleft())
                except OSError:
                    break
        buf = b""
        try:
            while True:
                chunk = conn.recv(65536)
                if not chunk:
                    break
                buf += chunk
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    req = {}
                    try:
                        req = json.loads(line)
                        if not isinstance(req, dict):
                            raise ValueError("request must be an object")
                        reply = self.handle(req)
                    except Exception as exc:  # report errors to the manager
                        req = req if isinstance(req, dict) else {}
                        reply = {"ok": False, "error": str(exc)}
                    reply["re"] = req.get("req")
                    with self.lock:
                        conn.sendall((json.dumps(reply) + "\n").encode())
        except OSError:
            pass
        finally:
            with self.lock:
                if conn in self.clients:
                    self.clients.remove(conn)
            conn.close()

    def run(self):
        try:
            os.unlink(self.path)
        except FileNotFoundError:
            pass
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        old = os.umask(0o177)
        srv.bind(self.path)
        os.umask(old)
        srv.listen(4)
        threading.Thread(target=self.trace_loop, daemon=True).start()
        while True:
            conn, _ = srv.accept()
            threading.Thread(target=self.serve, args=(conn,), daemon=True).start()


def start_agent(path):
    parent = os.getpid()
    pid = os.fork()
    if pid:
        return
    try:
        # End together with the sandbox: the parent becomes bubblewrap.
        ctypes.CDLL(None).prctl(PR_SET_PDEATHSIG, signal.SIGTERM)
        if os.getppid() != parent:
            os._exit(0)
        signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
        os.setsid()
        for fd in (0, 1):
            os.dup2(os.open(os.devnull, os.O_RDWR), fd)
        Agent(path).run()
    finally:
        os._exit(0)


def main():
    if len(sys.argv) < 4:
        die("usage: netns-init RULES-FILE|- AGENT-SOCKET|- COMMAND [ARGS...]")
    rules, agent_socket, command = sys.argv[1], sys.argv[2], sys.argv[3:]
    if rules != "-":
        r = nft("-f", rules)
        if r.returncode != 0:
            sys.stderr.write(r.stderr)
            die("cannot load the network rules (nftables). Check CONFIG_NF_TABLES, "
                "CONFIG_NF_TABLES_INET and CONFIG_NFT_REJECT_INET, or start with "
                "--network=none or --network=host.")
        if nft("list", "table", *TABLE).returncode != 0:
            die("network rules are not active, refusing to start.")
        if agent_socket != "-":
            start_agent(agent_socket)
    os.execvp(command[0], command)


if __name__ == "__main__":
    main()
