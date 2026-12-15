# shellcheck shell=bash
# Shared helpers for comfyui-run and comfyui-instance.
# Part of sci-ml/comfyui from the gentooplusplus overlay.
#
# Layout:
#   /usr/share/comfyui            ComfyUI code, read-only, owned by the package
#   /opt/comfyui                  data root = base dir of the "default" instance
#                                 (models, custom_nodes, input, output, user)
#   /opt/comfyui/venvs/<env>      Python venvs, one per backend + Python version,
#                                 shared by every instance that uses that pair
#   /opt/comfyui/instances/<name> base dir of every other instance
#   /opt/comfyui/pythons          interpreters uv downloaded for COMFYUI_PYTHON="uv:X.Y"
#   /etc/comfyui/env.conf         config of the default instance
#   /etc/comfyui/instances/*.conf config of every other instance

# Paths can be overridden from the environment (used by the tests).
: "${CU_CODE_DIR:=/usr/share/comfyui}"
: "${CU_DATA_ROOT:=/opt/comfyui}"
: "${CU_CONF_DIR:=/etc/comfyui}"
: "${CU_LIBEXEC_DIR:=/usr/libexec/comfyui}"
: "${CU_USER:=genai}"
: "${CU_GROUP:=genai}"
: "${CU_HOME:=/opt/genai}"

CU_VENVS_DIR="${CU_DATA_ROOT}/venvs"
CU_PYTHONS_DIR="${CU_DATA_ROOT}/pythons"
CU_INSTANCES_DIR="${CU_DATA_ROOT}/instances"
CU_INSTANCE_CONF_DIR="${CU_CONF_DIR}/instances"
CU_PATH_VARS=( CU_CODE_DIR CU_DATA_ROOT CU_CONF_DIR CU_LIBEXEC_DIR CU_USER CU_GROUP CU_HOME )

cu_die()  { echo "comfyui: error: $*" >&2; exit 1; }
cu_warn() { echo "comfyui: warning: $*" >&2; }
cu_info() { echo "comfyui: $*"; }

# A value is "set" unless it is empty or "-" (the old env.conf convention).
cu_hasval() { [[ -n ${1-} && ${1-} != "-" ]]; }

# A switch is on when it has a value, except no/0/false/off. The old runner
# treated anything but "-" as on, so FORCE_FP32="no" used to turn fp32 *on*.
cu_truthy() {
	cu_hasval "${1-}" || return 1
	case ${1,,} in
		no|0|false|off) return 1 ;;
	esac
	return 0
}

cu_valid_name() { [[ ${1-} =~ ^[a-z0-9][a-z0-9_-]{0,31}$ ]]; }

cu_normalize_backend() {
	case ${1,,} in
		nv|nvidia|cuda) echo nv ;;
		amd|rocm)       echo amd ;;
		amd2|rdna2)     echo amd2 ;;
		amd3|rdna3)     echo amd3 ;;
		intel|xpu)      echo intel ;;
		ipex)           echo ipex ;;
		cpu)            echo cpu ;;
		*)              return 1 ;;
	esac
}

# python3.13 -> python3.13 ; python3 -> whatever version it really is
# uv:3.12, uv:python3.12 -> uv:python3.12 (an interpreter uv downloads and
# keeps in /opt/comfyui/pythons, for versions the system no longer has)
cu_resolve_python() {
	if [[ ${1-} =~ ^uv:(python)?([0-9]+\.[0-9]+t?)$ ]]; then
		echo "uv:python${BASH_REMATCH[2]}"
		return 0
	fi
	local p=${1##*/}
	if [[ $p =~ ^python[0-9]+\.[0-9]+t?$ ]]; then
		echo "$p"
		return 0
	fi
	command -v "$1" >/dev/null 2>&1 || return 1
	"$1" -c 'import sys, sysconfig; print("python%d.%d%s" % (sys.version_info[0], sys.version_info[1], "t" if sysconfig.get_config_var("Py_GIL_DISABLED") else ""))'
}

# Telemetry switches for ComfyUI and the libraries it pulls in, each only
# where it isn't set already (a deliberate choice in the environment wins).
#   DO_NOT_TRACK                generic opt-out, honoured by several libraries
#   HF_HUB_DISABLE_TELEMETRY    huggingface_hub, transformers, diffusers
#   YOLO_OFFLINE                ultralytics (SwarmUI's YOLO segmentation): no
#                               Google Analytics events, no DNS probes, no pip
#                               installs at runtime; model files still load
#   GRADIO_ANALYTICS_ENABLED    gradio, if a custom node uses it
#   NO_ALBUMENTATIONS_UPDATE    albumentations' PyPI version check at import
cu_privacy_env() {
	: "${DO_NOT_TRACK:=1}"
	: "${HF_HUB_DISABLE_TELEMETRY:=1}"
	: "${YOLO_OFFLINE:=true}"
	: "${GRADIO_ANALYTICS_ENABLED:=False}"
	: "${NO_ALBUMENTATIONS_UPDATE:=1}"
	export DO_NOT_TRACK HF_HUB_DISABLE_TELEMETRY YOLO_OFFLINE GRADIO_ANALYTICS_ENABLED NO_ALBUMENTATIONS_UPDATE
}

cu_is_uv_python() { [[ ${1-} == uv:* ]]; }

# python3.13 -> py313 ; uv:python3.12 -> uv-py312 (so a uv venv never
# collides with one built on the system's python3.12)
cu_python_tag() {
	local p=${1-} prefix=""
	if cu_is_uv_python "$p"; then
		prefix="uv-"
		p=${p#uv:}
	fi
	[[ $p =~ ^python([0-9]+)\.([0-9]+t?)$ ]] || return 1
	echo "${prefix}py${BASH_REMATCH[1]}${BASH_REMATCH[2]}"
}

# Prints the path of the uv-managed interpreter for uv:pythonX.Y, downloading
# it into ${CU_PYTHONS_DIR} first if it is not there yet. Runs as genai.
cu_uv_python() {
	local want=${1#uv:} uv
	want=${want#python}
	uv=$(command -v uv) || cu_die "${1} needs uv: emerge sci-ml/comfyui with USE=uv (it pulls in dev-python/uv)"
	export UV_PYTHON_INSTALL_DIR="${CU_PYTHONS_DIR}"
	# --no-bin below keeps uv's pythonX.Y launchers out of genai's ~/.local/bin;
	# this is the fallback for uv versions without it
	export UV_PYTHON_BIN_DIR="${CU_PYTHONS_DIR}/bin"
	export UV_NO_CONFIG=1
	mkdir -p "${CU_PYTHONS_DIR}"
	if ! "${uv}" python find --managed-python --no-python-downloads "${want}" >/dev/null 2>&1; then
		cu_info "downloading Python ${want} with uv into ${CU_PYTHONS_DIR}" >&2
		"${uv}" python install --no-bin "${want}" >&2 \
			|| "${uv}" python install "${want}" >&2 \
			|| cu_die "uv could not install Python ${want}"
	fi
	"${uv}" python find --managed-python --no-python-downloads "${want}"
}

cu_package_version() {
	cat "${CU_LIBEXEC_DIR}/package-version" 2>/dev/null || echo unknown
}

# Reads KEY=value from a file without sourcing it. Used for files that live
# under the data root, which genai can write: root must never source those.
cu_kv_get() {
	local file=$1 key=$2
	[[ -r $file ]] || return 1
	sed -n "s/^${key}=//p" "$file" | head -n 1
}

# Every instance name: "default" first, then /etc/comfyui/instances/*.conf
cu_list_instances() {
	local f
	echo default
	for f in "${CU_INSTANCE_CONF_DIR}"/*.conf; do
		[[ -e $f ]] || continue
		f=${f##*/}
		echo "${f%.conf}"
	done
}

# Loads one instance's settings into the COMFYUI_* variables and sets
#   CU_NAME CU_CONF_FILE CU_BACKEND CU_PYTHON CU_BASE CU_VENV CU_ENV_NAME
# Call it in a subshell when looking at more than one instance, otherwise the
# settings of one leak into the next.
# shellcheck disable=SC2034  # CU_* results are used by the callers
cu_load_instance() {
	local name=$1
	cu_valid_name "$name" || cu_die "invalid instance name '${name}' (allowed: a-z 0-9 - _, max 32 chars)"
	CU_NAME=$name

	set +u
	if [[ $name == default ]]; then
		# Backend and Python of the default instance come from the package's
		# USE flags; /etc/comfyui/env.conf can still override everything.
		# shellcheck disable=SC1091
		[[ -r ${CU_LIBEXEC_DIR}/default-instance.env ]] && source "${CU_LIBEXEC_DIR}/default-instance.env"
		CU_CONF_FILE="${CU_CONF_DIR}/env.conf"
		# shellcheck disable=SC1090
		[[ -r ${CU_CONF_FILE} ]] && source "${CU_CONF_FILE}"
		cu_hasval "${COMFYUI_BASE_DIRECTORY}" || COMFYUI_BASE_DIRECTORY="${CU_DATA_ROOT}"
	else
		CU_CONF_FILE="${CU_INSTANCE_CONF_DIR}/${name}.conf"
		[[ -r ${CU_CONF_FILE} ]] || cu_die "no instance '${name}' (missing ${CU_CONF_FILE})"
		# shellcheck disable=SC1090
		source "${CU_CONF_FILE}"
		cu_hasval "${COMFYUI_BASE_DIRECTORY}" || COMFYUI_BASE_DIRECTORY="${CU_INSTANCES_DIR}/${name}"
	fi
	set -u

	CU_BACKEND=$(cu_normalize_backend "${COMFYUI_BACKEND:-}") \
		|| cu_die "instance '${name}': unknown COMFYUI_BACKEND '${COMFYUI_BACKEND:-}' (nv, amd, amd2, amd3, intel, ipex or cpu)"
	CU_PYTHON=$(cu_resolve_python "${COMFYUI_PYTHON:-python3}") \
		|| cu_die "instance '${name}': Python interpreter '${COMFYUI_PYTHON:-python3}' not found"
	CU_BASE=${COMFYUI_BASE_DIRECTORY}

	local tag
	tag=$(cu_python_tag "${CU_PYTHON}") || cu_die "instance '${name}': cannot work out the version of '${CU_PYTHON}'"
	CU_ENV_NAME="${CU_BACKEND}-${tag}"
	if cu_hasval "${COMFYUI_VENV:-}"; then
		CU_VENV=${COMFYUI_VENV}
		CU_ENV_NAME=${CU_VENV##*/}
	else
		CU_VENV="${CU_VENVS_DIR}/${CU_ENV_NAME}"
	fi
}

# Runs a command as the genai user with a clean environment (like sudo's
# env_reset would). Works as root (drops privileges) or as genai itself.
# setpriv -> runuser -> su, because not every box has sudo.
cu_as_user() {
	local -a envv=(
		"HOME=${CU_HOME}" "USER=${CU_USER}" "LOGNAME=${CU_USER}" "SHELL=/bin/sh"
		"PATH=/usr/local/bin:/usr/bin:/bin:/opt/bin"
		"LANG=${LANG:-C.UTF-8}"
		"TMPDIR=${CU_VENVS_DIR}/.tmp"
	)
	local v
	for v in "${CU_PATH_VARS[@]}" CU_DRY_RUN CU_RUN_SLOT \
		PIP_INDEX_URL PIP_EXTRA_INDEX_URL PIP_CERT PIP_TRUSTED_HOST \
		UV_PYTHON_INSTALL_MIRROR UV_SYSTEM_CERTS \
		SSL_CERT_FILE REQUESTS_CA_BUNDLE \
		http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY; do
		[[ -n ${!v-} ]] && envv+=( "${v}=${!v}" )
	done

	if [[ $(id -un) == "${CU_USER}" ]]; then
		env -i "${envv[@]}" "$@"
		return
	fi
	[[ $(id -u) -eq 0 ]] || cu_die "run this as root or as ${CU_USER}"

	if command -v setpriv >/dev/null 2>&1; then
		env -i "${envv[@]}" setpriv --reuid="${CU_USER}" --regid="${CU_GROUP}" --init-groups -- "$@"
	elif command -v runuser >/dev/null 2>&1; then
		env -i "${envv[@]}" runuser -u "${CU_USER}" -- "$@"
	else
		local cmd
		printf -v cmd '%q ' "$@"
		env -i "${envv[@]}" su -s /bin/bash -c "${cmd}" "${CU_USER}"
	fi
}

# Exports the environment one backend needs, for building and for running.
# Replaces the old sed edits of main.py and comfy/cli_args.py.
cu_backend_env() {
	local venv=$1 libs
	case ${CU_BACKEND} in
		nv)
			export CUDA_HOME="${CUDA_HOME:-/opt/cuda}"
			export PATH="${PATH}:/opt/cuda/bin"
			export PKG_CONFIG_PATH="${PKG_CONFIG_PATH:+${PKG_CONFIG_PATH}:}/opt/cuda/pkgconfig"
			# torch from pip brings its own CUDA libraries as nvidia-* wheels. Put
			# them before the system toolkit, so the two never get mixed.
			libs=$(find "${venv}"/lib/python3*/site-packages/nvidia -type d -name lib 2>/dev/null | paste -sd: -)
			export LD_LIBRARY_PATH="${libs}${libs:+:}${LD_LIBRARY_PATH:+${LD_LIBRARY_PATH}:}/opt/cuda/lib64"
			;;
		amd|amd2|amd3)
			# ROCm honours CUDA_VISIBLE_DEVICES as well, so never set it to -1 here
			# (the old setup did, which hid AMD cards from torch).
			[[ ${CU_BACKEND} == amd2 ]] && export HSA_OVERRIDE_GFX_VERSION="${HSA_OVERRIDE_GFX_VERSION:-10.3.0}"
			[[ ${CU_BACKEND} == amd3 ]] && export HSA_OVERRIDE_GFX_VERSION="${HSA_OVERRIDE_GFX_VERSION:-11.0.0}"
			;;
		intel|ipex|cpu)
			export CUDA_VISIBLE_DEVICES="${CUDA_VISIBLE_DEVICES:--1}"
			export HIP_VISIBLE_DEVICES="${HIP_VISIBLE_DEVICES:--1}"
			;;
	esac
	return 0
}
