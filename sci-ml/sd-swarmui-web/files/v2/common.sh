# shellcheck shell=bash
# Shared helpers for swarmui-run, swarmui-bridge and swarmui-setup.
# Part of sci-ml/sd-swarmui-web from the gentooplusplus overlay.
#
# Layout:
#   /opt/swarmui                   SwarmUI: code, its build (src/bin), Data, Models,
#                                  Output, extensions. Owned by genai, because SwarmUI
#                                  rebuilds itself when extensions are installed.
#   /opt/swarmui/dlbackend/ComfyUI bridge to the sci-ml/comfyui instance "swarmui":
#                                  main.py launcher, links to its venv, input, output
#   /etc/swarmui/env.conf          launch settings (see env.conf.example)
#   /etc/comfyui/instances/swarmui.conf
#                                  backend, Python and ComfyUI flags of that instance
#   /usr/libexec/swarmui           these scripts, package.env (from USE flags)

# Paths can be overridden from the environment (used by the tests).
: "${SW_DIR:=/opt/swarmui}"
: "${SW_CONF_DIR:=/etc/swarmui}"
: "${SW_LIBEXEC_DIR:=/usr/libexec/swarmui}"
: "${SW_USER:=genai}"
: "${SW_GROUP:=genai}"
: "${SW_HOME:=/opt/genai}"
: "${SW_DOTNET_ROOT:=/opt/dotnet-sdk-bin-10.0}"
: "${CU_LIBEXEC_DIR:=/usr/libexec/comfyui}"

SW_CONF_FILE="${SW_CONF_DIR}/env.conf"
# shellcheck disable=SC2034  # used by the scripts that source this
SW_BRIDGE_DIR="${SW_DIR}/dlbackend/ComfyUI"
SW_PATH_VARS=( SW_DIR SW_CONF_DIR SW_LIBEXEC_DIR SW_USER SW_GROUP SW_HOME SW_DOTNET_ROOT CU_LIBEXEC_DIR )

sw_die()  { echo "swarmui: error: $*" >&2; exit 1; }
sw_warn() { echo "swarmui: warning: $*" >&2; }
sw_info() { echo "swarmui: $*"; }

# A value is "set" unless it is empty or "-" (the env.conf convention).
sw_hasval() { [[ -n ${1-} && ${1-} != "-" ]]; }

sw_truthy() {
	sw_hasval "${1-}" || return 1
	case ${1,,} in
		no|0|false|off) return 1 ;;
	esac
	return 0
}

sw_package_version() {
	cat "${SW_LIBEXEC_DIR}/package-version" 2>/dev/null || echo unknown
}

# Package defaults (written by the ebuild from its USE flags), then
# /etc/swarmui/env.conf on top. Both are root-owned, so sourcing is fine.
sw_load_config() {
	set +u
	# shellcheck disable=SC1091
	[[ -r ${SW_LIBEXEC_DIR}/package.env ]] && source "${SW_LIBEXEC_DIR}/package.env"
	# shellcheck disable=SC1090
	[[ -r ${SW_CONF_FILE} ]] && source "${SW_CONF_FILE}"
	set -u
	: "${SWARMUI_COMFY_BRIDGE:=yes}"
	: "${SWARMUI_COMFY_INSTANCE:=swarmui}"
	: "${SWARMUI_COMFY_PYTHON:=uv:3.12}"
	: "${SWARMUI_COMFY_BACKEND:=cpu}"
	: "${SWARMUI_COMFY_AMD_MAE:=no}"
}

# Runs a command as genai with a clean environment. Works as root (drops
# privileges) or as genai itself. setpriv -> runuser -> su, because not every
# box has sudo. Same approach as sci-ml/comfyui's cu_as_user.
sw_as_user() {
	local -a envv=(
		"HOME=${SW_HOME}" "USER=${SW_USER}" "LOGNAME=${SW_USER}" "SHELL=/bin/sh"
		"PATH=/usr/local/bin:/usr/bin:/bin:/opt/bin"
		"LANG=${LANG:-C.UTF-8}"
	)
	local v
	for v in "${SW_PATH_VARS[@]}" \
		NUGET_PACKAGES SSL_CERT_FILE SSL_CERT_DIR \
		http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY; do
		[[ -n ${!v-} ]] && envv+=( "${v}=${!v}" )
	done

	if [[ $(id -un) == "${SW_USER}" ]]; then
		env -i "${envv[@]}" "$@"
		return
	fi
	[[ $(id -u) -eq 0 ]] || sw_die "run this as root or as ${SW_USER}"

	if command -v setpriv >/dev/null 2>&1; then
		env -i "${envv[@]}" setpriv --reuid="${SW_USER}" --regid="${SW_GROUP}" --init-groups -- "$@"
	elif command -v runuser >/dev/null 2>&1; then
		env -i "${envv[@]}" runuser -u "${SW_USER}" -- "$@"
	else
		local cmd
		printf -v cmd '%q ' "$@"
		env -i "${envv[@]}" su -s /bin/bash -c "${cmd}" "${SW_USER}"
	fi
}

# .NET from dev-dotnet/dotnet-sdk-bin, never a copy in genai's home. Older
# versions of this package put one into /opt/genai/.dotnet, which SwarmUI's
# own scripts would still prefer, so pin everything to the system SDK.
sw_dotnet_env() {
	[[ -x ${SW_DOTNET_ROOT}/dotnet ]] || sw_die "no .NET SDK in ${SW_DOTNET_ROOT} (emerge dev-dotnet/dotnet-sdk-bin:10.0)"
	export DOTNET_ROOT="${SW_DOTNET_ROOT}"
	export DOTNET_ROOT_X64="${SW_DOTNET_ROOT}"
	export PATH="${SW_DOTNET_ROOT}:${PATH}"
	export DOTNET_CLI_TELEMETRY_OPTOUT=1
	export DOTNET_NOLOGO=1
	export DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1
	export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
	export DOTNET_CLI_UI_LANGUAGE=en
	export DOTNET_CLI_HOME="${SW_HOME}"
	# No build servers that outlive the build: MSBuild worker nodes and the
	# Roslyn compiler server would linger ~15 minutes, holding whatever file
	# descriptors they inherited (that was the "already running" loop).
	export MSBUILDDISABLENODEREUSE=1
	export DOTNET_CLI_USE_MSBUILD_SERVER=0
	export UseSharedCompilation=false
}
