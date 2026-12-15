"""Privacy tweaks for ComfyUI's web editor, run by comfyui-run before each
start of an instance (COMFYUI_PRIVACY, on by default).

1. comfyui_frontend_package (the editor, installed by pip into the
   instance's environment) has error reporting to Comfy Org's Sentry switched
   on in local installs, PostHog analytics in its cloud agent panel, and a
   region probe in the sign-in dialogs that pings Google and Baidu. In the
   installed copy, the Sentry address is emptied (the SDK then starts
   disabled) and those hosts point to *.invalid addresses, which never
   resolve. Nothing else changes. A stamp keeps this a stat-only no-op until
   pip replaces the files again.
2. The editor asks api.comfy.org for release notes on every load, sending
   ComfyUI's version and locale. Updates come from Portage here, so
   Comfy.Notification.ShowVersionUpdates is set to false in the default
   user's settings, unless that setting exists already (then it stays as is).

Usage: frontend-privacy.py --settings <user dir>/default/comfy.settings.json
Part of sci-ml/comfyui from the gentooplusplus overlay.
"""
import argparse
import hashlib
import importlib.metadata
import importlib.util
import json
import os
import re
import sys
import tempfile

# Bump when the patterns change, so unchanged packages get patched again.
PATCH_VERSION = "2"
STAMP_NAME = ".gentooplusplus-privacy"

SENTRY_DSN = re.compile(rb"https://[0-9a-f]{16,}@o[0-9]+\.ingest\.(?:[a-z0-9-]+\.)*sentry\.io/[0-9]+")
POSTHOG_HOST = re.compile(rb"(?<![A-Za-z0-9.\\-])(?:[a-z0-9-]+\.)*posthog\.com(?![A-Za-z0-9-])")
# ".posthog.com" as a string literal (host suffixes, e.g. for its UI host)
POSTHOG_SUFFIX = re.compile(rb"(?<=[`'\"])\.posthog\.com(?=[`'\"])")
REGION_PROBE_MARK = b"isInChinaByProbe"
REGION_PROBE_URL = re.compile(rb"https://www\.(?:google\.com|baidu\.com)")

SETTING = "Comfy.Notification.ShowVersionUpdates"


def log(msg):
    print(f"comfyui: editor privacy: {msg}", flush=True)


def frontend_dir():
    spec = importlib.util.find_spec("comfyui_frontend_package")
    if spec is None or not spec.submodule_search_locations:
        return None
    return list(spec.submodule_search_locations)[0]


def asset_files(pkg):
    out = []
    for root, _dirs, files in os.walk(os.path.join(pkg, "static")):
        for name in files:
            if name.endswith((".js", ".mjs", ".html")):
                out.append(os.path.join(root, name))
    return sorted(out)


def stamp_of(files):
    h = hashlib.sha256(PATCH_VERSION.encode())
    for path in files:
        st = os.stat(path)
        h.update(f"{path}\0{st.st_size}\0{st.st_mtime_ns}\n".encode())
    return h.hexdigest()


def write_atomic(path, data):
    st = os.stat(path)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".privacy-")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp, st.st_mode & 0o7777)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def patch_frontend():
    pkg = frontend_dir()
    if pkg is None:
        return
    files = asset_files(pkg)
    stamp_path = os.path.join(pkg, STAMP_NAME)
    try:
        with open(stamp_path, encoding="utf-8") as f:
            if f.read().strip() == stamp_of(files):
                return
    except OSError:
        pass
    if not os.access(pkg, os.W_OK):
        log(f"{pkg} is not writable by this user, editor left as it is")
        return

    counts = {"Sentry": 0, "PostHog": 0, "region probe": 0}
    for path in files:
        with open(path, "rb") as f:
            data = f.read()
        new, n = SENTRY_DSN.subn(b"", data)
        counts["Sentry"] += n
        new, n = POSTHOG_HOST.subn(b"posthog.invalid", new)
        counts["PostHog"] += n
        new, n = POSTHOG_SUFFIX.subn(b".posthog.invalid", new)
        counts["PostHog"] += n
        if REGION_PROBE_MARK in new:
            new, n = REGION_PROBE_URL.subn(b"https://region-probe.invalid", new)
            counts["region probe"] += n
        if new != data:
            write_atomic(path, new)

    try:
        version = importlib.metadata.version("comfyui-frontend-package")
    except importlib.metadata.PackageNotFoundError:
        version = "unknown"
    with open(stamp_path, "w", encoding="utf-8") as f:
        f.write(stamp_of(files) + "\n")
    done = ", ".join(f"{k} {v}" for k, v in counts.items() if v)
    log(f"patched comfyui-frontend-package {version}: {done or 'nothing to change'}")


def seed_settings(path):
    path = os.path.abspath(path)
    data = {}
    if os.path.exists(path):
        try:
            with open(path, encoding="utf-8") as f:
                data = json.load(f)
        except (OSError, ValueError) as e:
            log(f"cannot read {path} ({e}), not touching it")
            return
        if not isinstance(data, dict) or SETTING in data:
            return
    data[SETTING] = False
    os.makedirs(os.path.dirname(path), exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".privacy-")
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=4)
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)
    log(f"release-notes check off ({SETTING} = false in {path})")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--settings", help="default user's comfy.settings.json")
    args = ap.parse_args()
    ok = True
    for step in (patch_frontend, lambda: args.settings and seed_settings(args.settings)):
        try:
            step()
        except Exception as e:  # never keep ComfyUI from starting
            log(f"failed: {e!r}")
            ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
