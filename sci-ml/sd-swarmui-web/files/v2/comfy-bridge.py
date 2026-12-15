"""SwarmUI -> sci-ml/comfyui bridge.

SwarmUI's self-starting ComfyUI backend runs "<dir>/venv/bin/python3 -s main.py
ARGS" with <dir> as working directory, where <dir> is the folder of the
backend's StartScript (normally /opt/swarmui/dlbackend/ComfyUI). There, main.py
is a link to this file, and venv a link to the environment of a ComfyUI
instance from sci-ml/comfyui. This hands over to comfyui-run, so that
instance's GPU environment, base directory and flags apply, with SwarmUI's own
arguments (--port, --extra-model-paths-config, ...) added at the end.
Any number of SwarmUI backends can point at the same bridge.

Part of sci-ml/sd-swarmui-web from the gentooplusplus overlay.
"""
import os
import sys

bridge_dir = os.path.dirname(os.path.abspath(sys.argv[0]))
instance = "swarmui"
try:
    with open(os.path.join(bridge_dir, ".comfyui-instance"), encoding="utf-8") as f:
        instance = f.read().strip() or instance
except OSError:
    pass

# Several SwarmUI backends can share this bridge (one per GPU, or more on one
# GPU). Each gets its own port from SwarmUI; it names the backend's slot, so
# comfyui-run gives each process its own lock and temp folder.
args = sys.argv[1:]
for i, a in enumerate(args):
    port = a.split("=", 1)[1] if a.startswith("--port=") else (args[i + 1] if a == "--port" and i + 1 < len(args) else None)
    if port and port.isdigit():
        os.environ["CU_RUN_SLOT"] = f"port{port}"

runner = os.path.join(os.environ.get("CU_LIBEXEC_DIR", "/usr/libexec/comfyui"), "comfyui-run")
try:
    os.execv(runner, [runner, instance, *sys.argv[1:]])
except OSError as e:
    sys.exit(f"swarmui: cannot start ComfyUI instance '{instance}' through {runner}: {e}")
