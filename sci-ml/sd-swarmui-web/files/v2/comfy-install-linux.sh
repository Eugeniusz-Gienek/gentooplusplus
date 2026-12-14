#!/usr/bin/env bash
# Put in place of SwarmUI's launchtools/comfy-install-linux.sh by
# sci-ml/sd-swarmui-web. SwarmUI's web installer runs this to install
# ComfyUI into dlbackend/ComfyUI. Here ComfyUI comes from sci-ml/comfyui, so
# all it takes is the bridge to that package's "swarmui" instance.
# (The GPU type argument is ignored: the instance's backend decides.)
exec "${SW_LIBEXEC_DIR:-/usr/libexec/swarmui}/swarmui-bridge"
