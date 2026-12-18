#!/usr/bin/env bash
# Claude Desktop - hardened launcher (app-misc/claude-desktop[hardened]).
#
# Runs the official app inside a bubblewrap sandbox:
#  - private home directory; only the configured workspace folders are visible
#  - minimal view of the system: /usr read-only (without /usr/local and
#    /usr/src), an allowlist of /etc with generated passwd, group, hosts,
#    resolv.conf and machine-id, no /opt, /var, /srv, /mnt, /media or /root
#  - own network namespace through pasta: internet only; this computer's
#    localhost services and the local network are blocked (nftables)
#  - Wayland only: refuses to start in an X11 session, never gets the X11 socket;
#    a Wayland socket of its own with a security context, so the compositor
#    withholds screen capture, input injection and clipboard managers
#  - session D-Bus only through xdg-dbus-proxy, limited to a short list of
#    portals, notifications and the tray
#  - own PID, IPC, UTS and user namespaces, cleared environment, no capabilities
#  - Landlock scoping on Linux 6.12+: no abstract UNIX sockets and no signals
#    outside the sandbox
#  - seccomp filter: only the address families the app needs, no kernel
#    keyring, io_uring, bpf or 32-bit system calls
#  - optional program profiles for the standard program directories
# While the app runs, the sandbox manager (claude-sandbox) shows the current
# permissions in the tray and grants or withdraws network, microphone and
# (experimental) program access without a restart.
#
# Configuration: /etc/claude-desktop/hardened.conf, overridden per user by
# ~/.config/claude-desktop/hardened.conf (never visible inside the sandbox).
# Documentation: man claude-desktop, or claude-desktop --about-hardened
set -euo pipefail
shopt -s nullglob

APP_BIN=/usr/lib/claude-desktop/claude-desktop
# The program file itself. Outside the sandbox APP_BIN only leads back to this
# launcher, so start-at-login entries and other links the app wrote while it
# ran unconfined cannot start it outside the sandbox. Inside, APP_REAL is
# mounted at APP_BIN.
APP_REAL=${APP_BIN}.real
LIBEXEC=/usr/libexec/claude-desktop
ABOUT_PAGE=/usr/share/claude-desktop/hardened.html
SYS_CONF=/etc/claude-desktop/hardened.conf
USER_CONF="${XDG_CONFIG_HOME:-${HOME}/.config}/claude-desktop/hardened.conf"
STATE_DIR="${XDG_STATE_HOME:-${HOME}/.local/state}/claude-desktop-hardened"
# Name server address inside the sandbox; pasta passes the queries on to the
# first name server of this computer.
DNS_FORWARD=169.254.1.53
# Bus name of the sandbox manager's keyring bridge (claude-sandbox).
SECRETS_NAME=org.gentooplusplus.ClaudeSandbox.Secrets
# Bus name of the sandbox manager's link service (claude-sandbox).
LINKS_NAME=org.gentooplusplus.ClaudeSandbox.Links
# Testing only: run another program in place of the app, inside the same sandbox.
[[ -n ${CLAUDE_HARDENED_TEST_EXEC:-} ]] && APP_BIN=${CLAUDE_HARDENED_TEST_EXEC} APP_REAL=

msg() { printf 'claude-desktop: %s\n' "$*" >&2; }

notify() {
	command -v notify-send >/dev/null || return 0
	notify-send --app-name="Claude" --icon=claude-desktop "$1" "$2" 2>/dev/null || true
}

# Errors are also shown as a desktop notification, since the launcher is
# usually started from the application menu without a terminal.
die() {
	msg "$*"
	command -v logger >/dev/null && logger -t claude-desktop -- "$*" || true
	notify "Claude (hardened) did not start" "$*"
	exit 1
}

# --------------------------------------------------- launcher-only options ---
network_override=
app_cli=( )
for arg in "$@"; do
	case "${arg}" in
		--about-hardened)
			# Opened outside the sandbox, in your normal browser.
			if [[ -r ${ABOUT_PAGE} ]] && command -v xdg-open >/dev/null \
				&& xdg-open "file://${ABOUT_PAGE}" >/dev/null 2>&1; then
				exit 0
			fi
			msg "see ${ABOUT_PAGE} or: man claude-desktop"
			exit 0
			;;
		--network=*) network_override=${arg#--network=} ;;
		*) app_cli+=( "${arg}" ) ;;
	esac
done

# ---------------------------------------------------------------- defaults ---
CLAUDE_WORKSPACES=( "${HOME}/ClaudeWorkspace" )
CLAUDE_HOME_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/claude-desktop-hardened/home"
CLAUDE_NETWORK=internet
CLAUDE_LAN_ALLOW=( )
CLAUDE_FORWARD_PORTS=( )
CLAUDE_PORTALS=( Settings OpenURI Notification Inhibit GlobalShortcuts )
CLAUDE_RO_HOME_PATHS=(
	.config/fontconfig .local/share/fonts .fonts
	.icons .local/share/icons .config/gtk-3.0 .config/gtk-4.0
	.config/kdeglobals .gitconfig .config/git/config
)
CLAUDE_ETC_ALLOW=(
	ld.so.cache ld.so.conf ld.so.conf.d
	nsswitch.conf host.conf gai.conf
	localtime timezone os-release
	ssl/certs ssl/openssl.cnf ca-certificates pki
	fonts xdg gtk-2.0 gtk-3.0 gtk-4.0 mime.types
	drirc glvnd vulkan OpenCL
	python-exec alternatives gitconfig
)
CLAUDE_ETC_EXTRA=( )
CLAUDE_HIDE_PATHS=( /usr/local /usr/src )
CLAUDE_EXTRA_RO_PATHS=( )
CLAUDE_MANAGER=1
CLAUDE_MIC=ask
CLAUDE_KEYRING=own
CLAUDE_HOSTNAME=
CLAUDE_SPEAKERS=1
CLAUDE_PROGRAMS=all
CLAUDE_PROGRAMS_PROFILE=basic
CLAUDE_PROGRAMS_ALLOW=( )
CLAUDE_PROGRAMS_DENY=( )
CLAUDE_PROGRAMS_LIVE=0
CLAUDE_COWORK=1
CLAUDE_GPU=1
CLAUDE_SYSTEM_BUS=0
CLAUDE_SSH_AGENT=0
CLAUDE_REQUIRE_LANDLOCK=0
CLAUDE_SECCOMP=1
CLAUDE_WAYLAND_CONTEXT=auto
CLAUDE_NOTIFICATIONS=filtered
CLAUDE_TRAY=1
CLAUDE_NOTIFY_FIRST_START=1
CLAUDE_PASS_ENV=( )
CLAUDE_APP_ARGS=( )
CLAUDE_BWRAP_ARGS=( )

# Program profiles for CLAUDE_PROGRAMS=allow. Names missing on this system
# are skipped.
PROFILE_BASIC=(
	sh bash dash env ls cat cp mv rm mkdir rmdir ln chmod touch head tail wc
	sort uniq cut tr tee date echo printf pwd basename dirname realpath readlink
	stat test "[" true false sleep seq yes id whoami uname du df mktemp nproc od
	md5sum sha1sum sha256sum sha512sum base64 expr paste join comm split fold
	fmt nl tac shuf timeout install find xargs grep egrep fgrep sed awk gawk
	diff cmp diff3 sdiff patch tar gzip gunzip zcat xz unxz xzcat bzip2 bunzip2
	bzcat zstd unzstd less more file which ps kill getent locale
)
PROFILE_DEVELOPER=(
	"${PROFILE_BASIC[@]}"
	git make cmake ninja meson gcc g++ cc c++ cpp clang clang++ ld as ar nm
	objdump strip pkg-config pkgconf python python3 pip pip3 perl node npm npx
	corepack rg fd jq yq curl wget zip unzip go cargo rustc java javac
)

# Both files are plain bash, owned by root or by you.
for conf in "${SYS_CONF}" "${USER_CONF}"; do
	[[ -f ${conf} ]] || continue
	owner=$(stat -c %u -- "${conf}")
	[[ ${owner} == 0 || ${owner} == "${EUID}" ]] || die "${conf} is not owned by root or you"
	[[ $(stat -c %A -- "${conf}") == ????????w? ]] && die "${conf} is world-writable"
	# shellcheck disable=SC1090
	source "${conf}"
done
# Earlier versions used CLAUDE_AUDIO=1 for microphone and sound.
[[ ${CLAUDE_AUDIO:-0} == 1 ]] && CLAUDE_MIC=allow

network=${network_override:-${CLAUDE_NETWORK}}
case "${network}" in
	internet|lan|host|none) ;;
	*) die "unknown network mode '${network}' (use internet, lan, host or none)" ;;
esac
case "${CLAUDE_MIC}" in ask|allow|deny) ;; *) die "CLAUDE_MIC must be ask, allow or deny" ;; esac
case "${CLAUDE_KEYRING}" in own|basic) ;; *) die "CLAUDE_KEYRING must be own or basic" ;; esac
case "${CLAUDE_NOTIFICATIONS}" in
	filtered|portal|off) ;;
	# The older name of the notification service path, which now always
	# goes through the filter.
	direct) CLAUDE_NOTIFICATIONS=filtered ;;
	*) die "CLAUDE_NOTIFICATIONS must be filtered, portal or off" ;;
esac
# Host name inside the sandbox; the app shows it as this computer's name in
# your Claude account. Empty: claude-sandbox- plus six random characters,
# chosen once per user and computer, so computers can be told apart without
# sending their real names.
if [[ -n ${CLAUDE_HOSTNAME} ]]; then
	SANDBOX_HOSTNAME=${CLAUDE_HOSTNAME}
else
	# shellcheck disable=SC2174 # the mode is meant for the state folder itself
	mkdir -p -m 0700 "${STATE_DIR}"
	SANDBOX_HOSTNAME=$(cat -- "${STATE_DIR}/hostname" 2>/dev/null || true)
	if [[ ! ${SANDBOX_HOSTNAME} =~ ^claude-sandbox-[0-9a-f]{6}$ ]]; then
		uuid=$(</proc/sys/kernel/random/uuid)
		SANDBOX_HOSTNAME=claude-sandbox-${uuid:0:6}
		printf '%s\n' "${SANDBOX_HOSTNAME}" >"${STATE_DIR}/hostname"
	fi
fi
host_re='^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$'
[[ ${#SANDBOX_HOSTNAME} -le 64 && ${SANDBOX_HOSTNAME} =~ ${host_re} ]] \
	|| die "CLAUDE_HOSTNAME '${SANDBOX_HOSTNAME}' is not a valid host name"
case "${CLAUDE_PROGRAMS}" in all|allow|deny) ;; *) die "CLAUDE_PROGRAMS must be all, allow or deny" ;; esac

# ------------------------------------------------------------ preconditions ---
(( EUID != 0 )) || die "refusing to run as root"
[[ -n ${XDG_RUNTIME_DIR:-} && -d ${XDG_RUNTIME_DIR} ]] || die "XDG_RUNTIME_DIR is not set"

# Wayland is required: under X11 any client can read the keyboard and the
# screen of every other window, so a sandbox would protect nothing.
if [[ ${XDG_SESSION_TYPE:-} == x11 ]]; then
	die "hardened mode needs a Wayland session, this is X11. Log in to a Wayland session, or rebuild with USE=-hardened (unconfined)."
fi
wl_sock=${WAYLAND_DISPLAY:-}
[[ -n ${wl_sock} && ${wl_sock} != /* ]] && wl_sock="${XDG_RUNTIME_DIR}/${wl_sock}"
[[ -n ${wl_sock} && -S ${wl_sock} ]] \
	|| die "no Wayland display found (WAYLAND_DISPLAY='${WAYLAND_DISPLAY:-}'). Hardened mode only runs in a Wayland session."

# Per-session runtime directory: D-Bus proxy sockets, generated /etc files,
# sockets for the manager and the shared /tmp that lets a second start reach
# the running app. Only rt/tmp and single sockets are visible in the sandbox.
rt="${XDG_RUNTIME_DIR}/claude-desktop-hardened"
# Mode 0700 is meant for the listed directory only; parents keep the umask.
# shellcheck disable=SC2174
mkdir -p -m 0700 "${rt}"

# One lock for the life of a sandbox: this launcher holds it until everything
# it started has ended. Whether Claude runs is not read from process names
# alone: the app chooses its own, so it could hide, and a second full sandbox
# would be set up while the first still changes the home folder both share.
# No other process may keep the lock open: helpers started in the background
# and the sandbox close it.
command -v flock >/dev/null || die "'flock' is missing"
exec {lock_fd}>>"${rt}/lock"
app_running() { pgrep -u "${EUID}" -f -- "^${APP_BIN} --ozone-platform=wayland" >/dev/null; }

# A second start while Claude runs only hands its arguments (e.g. a claude://
# link) to the running app: it needs no network, manager or audio of its own.
# The other launcher may still be starting the app (the keyring bridge alone
# may take 20 seconds), or it may be ending just now after the app quit. So
# wait for either: the app appears (hand over), or the lock comes free (start
# normally).
handoff=0
if ! flock -n "${lock_fd}"; then
	locked=0
	for _ in {1..150}; do
		if flock -n "${lock_fd}"; then locked=1; break; fi
		if app_running; then handoff=1; break; fi
		sleep 0.2
	done
	(( locked || handoff )) \
		|| die "a Claude sandbox is running, but the app in it was not found: it is still starting, or it has not ended. Try again in a moment, or end it with: claude-sandbox stop"
	if (( handoff )); then
		[[ -n ${network_override} ]] \
			&& die "Claude is already running. Quit it first to start it with --network=${network_override}."
		network=none
	fi
fi

manager=0
if (( CLAUDE_MANAGER && ! handoff )); then
	if command -v claude-sandbox >/dev/null; then manager=1
	else msg "claude-sandbox is missing: no live permissions"; fi
fi
live=0
[[ ${CLAUDE_PROGRAMS} != all ]] && (( CLAUDE_PROGRAMS_LIVE && manager )) && live=1

tools=( bwrap xdg-dbus-proxy )
[[ ${network} == internet || ${network} == lan ]] && tools+=( pasta )
[[ ${network} == internet || ${network} == lan ]] && tools+=( nft )
(( live )) && tools+=( unshare setpriv )
for tool in "${tools[@]}"; do
	command -v "${tool}" >/dev/null || die "'${tool}' is missing"
done
[[ -z ${CLAUDE_DESKTOP_SANDBOX:-} ]] || die "this is already the inside of the Claude sandbox"
app_file=${APP_BIN}
[[ -n ${APP_REAL} && -x ${APP_REAL} ]] && app_file=${APP_REAL}
[[ -x ${app_file} ]] || die "${app_file} not found"
[[ -n ${CLAUDE_HARDENED_TEST_EXEC:-} || $(head -c 4 -- "${app_file}" | od -An -c | tr -d ' ') == 177ELF ]] \
	|| die "${app_file} is not the program file (reinstall app-misc/claude-desktop)"

session_bus=${DBUS_SESSION_BUS_ADDRESS:-}
if [[ -z ${session_bus} && -S ${XDG_RUNTIME_DIR}/bus ]]; then
	session_bus="unix:path=${XDG_RUNTIME_DIR}/bus"
fi
[[ -n ${session_bus} ]] || die "no D-Bus session bus found"

inst="${rt}/inst.$$"
etc_dir="${rt}/etc.$$"
# Mode 0700 is meant for the listed directories only; parents keep the umask.
# shellcheck disable=SC2174
mkdir -p -m 0700 "${rt}" "${rt}/tmp" "${STATE_DIR}" "${CLAUDE_HOME_DIR}"
# Left behind by a launcher that was killed and had the same process ID.
rm -rf -- "${inst}" "${etc_dir}"
mkdir -m 0700 "${inst}" "${etc_dir}"
home_real=$(realpath -- "${HOME}")
conf_dir_real=$(realpath -m -- "$(dirname -- "${USER_CONF}")")
state_real=$(realpath -- "${STATE_DIR}")
sbhome_real=$(realpath -- "${CLAUDE_HOME_DIR}")

# Closed before the sandbox starts: the proxy pipes and the lock.
SYNC_FDS=( "${lock_fd}" )
SOCKETS=( )
cleanup() {
	rm -f -- "${SOCKETS[@]}"
	[[ -d ${etc_dir} ]] && rm -rf -- "${etc_dir}"
	[[ -d ${inst} ]] && rm -rf -- "${inst}"
	return 0
}
trap cleanup EXIT

# A shared path must not expose your whole home, the launcher configuration or
# state, otherwise the app could widen its own access for the next start.
check_shared_path() {
	local what=$1 path=$2 real
	real=$(realpath -- "${path}")
	case "${home_real}/" in "${real%/}/"*) die "${what} '${path}' contains your whole home directory";; esac
	case "${conf_dir_real}/" in "${real%/}/"*) die "${what} '${path}' contains the launcher configuration (${conf_dir_real})";; esac
	case "${state_real}/" in "${real%/}/"*) die "${what} '${path}' contains the launcher state (${state_real})";; esac
	case "${real}/" in "${sbhome_real}/"*) die "${what} '${path}' is inside the sandbox home";; esac
	no_sockets "${what}" "${path}" "${real}"
	printf '%s' "${real}"
}

# Folders where programs outside the sandbox keep their sockets: the session
# bus, the systemd user manager, gpg-agent, the sound server, this sandbox's
# own control socket (all in the runtime folder), the system bus, X11, SSH
# agents and terminal multiplexers (in /tmp). A share that contains one of
# them, or lies inside one, would let the app talk to those programs directly,
# past every filter. Read-only does not help: a socket answers through a
# read-only mount. /tmp and /var/tmp are refused only as a whole.
socket_dirs=( "${XDG_RUNTIME_DIR}" /run/user /run/dbus /run/systemd /dev /proc /sys
	/tmp/.X11-unix /tmp/.ICE-unix )
no_sockets() {	# <what> <path as given> <real path>
	local what=$1 path=$2 real=$3 d s
	for d in "${socket_dirs[@]}" /tmp /var/tmp; do
		d=$(realpath -m -- "${d}")
		case "${d}/" in "${real%/}/"*) die "${what} '${path}' contains ${d}, where programs outside the sandbox keep their sockets (session bus, systemd, gpg-agent, X11 and others): the app could talk to them past the sandbox";; esac
	done
	for d in "${socket_dirs[@]}"; do
		d=$(realpath -m -- "${d}")
		case "${real}/" in "${d}/"*) die "${what} '${path}' is inside ${d}, where programs outside the sandbox keep their sockets: the app could talk to them past the sandbox";; esac
	done
	# Any other socket near the top of the share: a warning, since some are
	# harmless (git's file system monitor keeps one in .git).
	s=$(find "${real}" -xdev -maxdepth 3 -type s -print -quit 2>/dev/null) || true
	[[ -z ${s} ]] || msg "warning: ${what} '${path}' contains a socket (${s}); the app can talk to the program behind it"
}

# Mount points inside Claude's home folder. The app owns that folder. A link
# it left on the way to a mount point would make bubblewrap create the mount
# point where the link leads: bubblewrap follows links there, and during its
# setup that can be any place in your real home. Such a path is not mounted.
# Only checked while no sandbox runs (the lock above): a running app could
# swap a folder for a link after the check.
skipped_mounts=( )
plain_in_home() {	# <path as the sandbox sees it>
	local dest=$1 cur=${CLAUDE_HOME_DIR} part parts
	[[ ${dest} == "${HOME}"/* ]] || return 0
	IFS=/ read -r -a parts <<<"${dest#"${HOME}/"}"
	for part in "${parts[@]}"; do
		[[ -z ${part} || ${part} == . ]] && continue
		[[ ${part} == .. ]] && die "'..' in a shared path: ${dest}"
		cur+="/${part}"
		if [[ -L ${cur} ]]; then
			msg "not shared: ${dest} (Claude's home folder has a link at ${cur}; remove the link to share it again)"
			skipped_mounts+=( "${dest}" )
			return 1
		fi
		[[ -e ${cur} ]] || break
	done
	return 0
}

# -------------------------------------------------------------- workspaces ---
ws_args=( )
ws_list=( )
for entry in "${CLAUDE_WORKSPACES[@]}"; do
	mode=rw path=${entry}
	if [[ ${entry} == *:ro ]]; then mode=ro path=${entry%:ro}; fi
	if [[ ! -e ${path} && ${path} == "${HOME}/ClaudeWorkspace" ]]; then
		# shellcheck disable=SC2174
		mkdir -p -m 0700 "${path}"
	fi
	[[ -d ${path} ]] || { msg "workspace '${path}' does not exist, skipped"; continue; }
	real=$(check_shared_path workspace "${path}") || exit 1
	# A second start only hands over its arguments: it shares no folders.
	(( handoff )) && continue
	plain_in_home "${real}" || continue
	if [[ ${mode} == ro ]]; then ws_args+=( --ro-bind "${real}" "${real}" ); ws_list+=( "${real} (read-only)" )
	else ws_args+=( --bind "${real}" "${real}" ); ws_list+=( "${real}" ); fi
done
for path in "${CLAUDE_EXTRA_RO_PATHS[@]}"; do
	[[ ${path} == /* ]] || die "CLAUDE_EXTRA_RO_PATHS entry '${path}' is not an absolute path"
	[[ -e ${path} ]] || { msg "extra path '${path}' does not exist, skipped"; continue; }
	real=$(check_shared_path "extra path" "${path}") || exit 1
	(( handoff )) && continue
	plain_in_home "${real}" || continue
	ws_args+=( --ro-bind "${real}" "${real}" )
done

# ------------------------------------------------------------ D-Bus proxies ---
# xdg-dbus-proxy writes one byte to --fd when it is ready and exits when that
# pipe closes, i.e. when this launcher ends.
start_proxy() {
	local addr=$1 sock=$2 fifo fd
	shift 2
	fifo="${rt}/sync.$$.${RANDOM}"
	rm -f -- "${sock}" "${fifo}"
	mkfifo -m 0600 "${fifo}"
	xdg-dbus-proxy "${addr}" "${sock}" --filter "$@" --fd=3 3>"${fifo}" {lock_fd}>&- &
	exec {fd}<"${fifo}"
	rm -f -- "${fifo}"
	read -r -N 1 -t 10 -u "${fd}" _ || die "the D-Bus proxy did not start"
	SYNC_FDS+=( "${fd}" )
	SOCKETS+=( "${sock}" )
}

portal_rules=( )
for p in "${CLAUDE_PORTALS[@]}"; do
	case "${p}" in
		# Links. The portal opens more than links: local files and links of
		# every kind (steam://, vscode://, ...), with programs outside the
		# sandbox and often without asking. So the sandbox manager's link
		# service opens them instead and passes on web, mail and claude://
		# links only (the app's xdg-open uses it). Only without the manager
		# does the app reach the portal itself; a second start that only hands
		# over a link needs neither.
		OpenURI)
			if (( manager )); then
				portal_rules+=( "--call=${LINKS_NAME}=${LINKS_NAME}.Open@/org/gentooplusplus/ClaudeSandbox/Links" )
			elif (( ! handoff )); then
				portal_rules+=(
					"--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.OpenURI.OpenURI@/org/freedesktop/portal/desktop"
					"--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.OpenURI.SchemeSupported@/org/freedesktop/portal/desktop"
				)
			fi ;;
		# Only with CLAUDE_NOTIFICATIONS=portal (see Notifications below).
		Notification)
			[[ ${CLAUDE_NOTIFICATIONS} == portal ]] \
				&& portal_rules+=( "--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.${p}.*@/org/freedesktop/portal/desktop" ) ;;
		*) portal_rules+=( "--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.${p}.*@/org/freedesktop/portal/desktop" ) ;;
	esac
done
# Desktop services: one interface on one object each. A --talk rule would
# open every object of the process that owns the name, which is the desktop
# shell itself (plasmashell, kded6, ksmserver, PowerDevil or gnome-shell).
desktop_rules=( )
# Notifications. The app calls the desktop's notification service itself
# (its own code; Electron's libnotify only without it). That service takes
# more from a program than a text: paths of image files, which the desktop
# shell then opens and decodes itself, the name and icon of any other
# program, markup, a reply field, and the ids of other programs'
# notifications; its signals tell every listener about other programs'
# notifications, including text typed into their reply fields. The proxy
# cannot check arguments, so with CLAUDE_NOTIFICATIONS=filtered the proxy
# allows the four standard methods (no "do not disturb") and dbus-filter, in
# front of it, passes on plain text, buttons and urgency under Claude's own
# name and icon, and only signals about the app's own notifications.
# portal: the Notification portal only (libnotify with NOTIFY_FORCE_PORTAL);
# the app's own notification code does not use it.
if [[ ${CLAUDE_NOTIFICATIONS} == filtered ]]; then
	for method in Notify CloseNotification GetCapabilities GetServerInformation; do
		desktop_rules+=( "--call=org.freedesktop.Notifications=org.freedesktop.Notifications.${method}@/org/freedesktop/Notifications" )
	done
	desktop_rules+=( "--broadcast=org.freedesktop.Notifications=org.freedesktop.Notifications.*@/org/freedesktop/Notifications" )
fi
# The app's own tray icon. A tray item may name a folder of icon files, which
# the desktop shell then reads: CLAUDE_TRAY=0 leaves the tray out (the
# sandbox manager's icon does not depend on it).
tray_rules=( )
if (( CLAUDE_TRAY )); then
	desktop_rules+=(
		"--call=org.kde.StatusNotifierWatcher=org.kde.StatusNotifierWatcher.*@/StatusNotifierWatcher"
		"--call=org.kde.StatusNotifierWatcher=org.freedesktop.DBus.Properties.*@/StatusNotifierWatcher"
		"--broadcast=org.kde.StatusNotifierWatcher=org.kde.StatusNotifierWatcher.*@/StatusNotifierWatcher"
		"--call=com.canonical.AppMenu.Registrar=com.canonical.AppMenu.Registrar.*@/com/canonical/AppMenu/Registrar"
	)
	tray_rules=( --own=org.kde.StatusNotifierItem-2-1 --own=org.kde.StatusNotifierItem-2-2
		--own=org.kde.StatusNotifierItem-2-3 --own=org.kde.StatusNotifierItem-2-4 )
fi
for path in /org/freedesktop/ScreenSaver /ScreenSaver; do
	for method in Inhibit UnInhibit; do
		desktop_rules+=( "--call=org.freedesktop.ScreenSaver=org.freedesktop.ScreenSaver.${method}@${path}" )
	done
done
for method in Inhibit UnInhibit HasInhibit; do
	desktop_rules+=( "--call=org.freedesktop.PowerManagement=org.freedesktop.PowerManagement.Inhibit.${method}@/org/freedesktop/PowerManagement/Inhibit" )
done
session_sock="${rt}/bus.$$"
# The keyring bridge: the app's own entries in your keyring, nothing else.
keyring_rules=( )
(( manager )) && [[ ${CLAUDE_KEYRING} == own ]] && keyring_rules=( "--talk=${SECRETS_NAME}" )
start_proxy "${session_bus}" "${session_sock}" \
	"${portal_rules[@]}" "${keyring_rules[@]}" \
	"--call=org.freedesktop.portal.Desktop=org.freedesktop.DBus.Properties.Get@/org/freedesktop/portal/desktop" \
	"--call=org.freedesktop.portal.Desktop=org.freedesktop.DBus.Properties.GetAll@/org/freedesktop/portal/desktop" \
	"--call=org.freedesktop.portal.Desktop=org.freedesktop.DBus.Introspectable.*@/org/freedesktop/portal/desktop" \
	"--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.Request.*@/org/freedesktop/portal/desktop/request/*" \
	"--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.Session.*@/org/freedesktop/portal/desktop/session/*" \
	"--broadcast=org.freedesktop.portal.Desktop=*@/org/freedesktop/portal/desktop/*" \
	"--broadcast=org.freedesktop.portal.Desktop=*@/org/freedesktop/portal/desktop" \
	"${desktop_rules[@]}" "${tray_rules[@]}"

# The filter for notifications (see Notifications above) in front of the
# proxy. Like the proxy, it writes one byte to --fd when it is ready and ends
# when this launcher ends.
start_dbus_filter() {
	local upstream=$1 sock=$2 fifo fd status=
	fifo="${rt}/sync.$$.${RANDOM}"
	rm -f -- "${sock}" "${fifo}"
	mkfifo -m 0600 "${fifo}"
	"${LIBEXEC}/dbus-filter" --fd=3 "${upstream}" "${sock}" 3>"${fifo}" {lock_fd}>&- &
	exec {fd}<"${fifo}"
	rm -f -- "${fifo}"
	read -r -N 1 -t 10 -u "${fd}" status || status=
	[[ ${status} == y && -S ${sock} ]] || die "the D-Bus filter for notifications did not start"
	SYNC_FDS+=( "${fd}" )
	SOCKETS+=( "${sock}" )
}
app_bus_sock=${session_sock}
if [[ ${CLAUDE_NOTIFICATIONS} == filtered ]]; then
	app_bus_sock="${rt}/bus-filtered.$$"
	start_dbus_filter "${session_sock}" "${app_bus_sock}"
fi

# ------------------------------------------------------------------ Wayland ---
# On the compositor's own socket every client is trusted: KWin and wlroots
# compositors (sway and others) offer screen capture, input injection,
# clipboard managers and window lists there. wayland-context asks the
# compositor for a second socket whose clients it treats as sandboxed
# (wp_security_context_v1), and the app gets that one. Like the D-Bus proxy,
# the helper ends when this launcher ends.
start_wayland_context() {
	local fifo fd status=
	[[ -x ${LIBEXEC}/wayland-context ]] || return 1
	fifo="${rt}/sync.$$.${RANDOM}"
	rm -f -- "${inst}/wayland" "${fifo}"
	mkfifo -m 0600 "${fifo}"
	"${LIBEXEC}/wayland-context" --fd=3 "${wl_sock}" "${inst}/wayland" com.anthropic.Claude "$$" 3>"${fifo}" {lock_fd}>&- &
	exec {fd}<"${fifo}"
	rm -f -- "${fifo}"
	read -r -N 1 -t 10 -u "${fd}" status || status=
	if [[ ${status} == y && -S ${inst}/wayland ]]; then
		SYNC_FDS+=( "${fd}" )
		return 0
	fi
	exec {fd}<&-
	return 1
}
wl_app_sock=${wl_sock}
case "${CLAUDE_WAYLAND_CONTEXT}" in
	auto|require)
		if start_wayland_context; then
			wl_app_sock="${inst}/wayland"
		elif [[ ${CLAUDE_WAYLAND_CONTEXT} == require ]]; then
			die "this compositor offers no Wayland security context (CLAUDE_WAYLAND_CONTEXT=auto starts without it)"
		else
			msg "no Wayland security context: the compositor trusts the app like any other window (see Display in man claude-desktop)"
		fi ;;
	off) ;;
	*) die "CLAUDE_WAYLAND_CONTEXT must be auto, require or off" ;;
esac

sys_args=( )
if (( CLAUDE_SYSTEM_BUS )) && [[ -S /run/dbus/system_bus_socket ]]; then
	system_sock="${rt}/system-bus.$$"
	start_proxy "unix:path=/run/dbus/system_bus_socket" "${system_sock}" \
		"--call=org.freedesktop.login1=org.freedesktop.login1.Manager.Inhibit@/org/freedesktop/login1" \
		"--call=org.freedesktop.login1=org.freedesktop.DBus.Properties.Get@/org/freedesktop/login1" \
		"--broadcast=org.freedesktop.login1=org.freedesktop.login1.Manager.*@/org/freedesktop/login1" \
		--talk=org.freedesktop.UPower
	sys_args+=( --ro-bind "${system_sock}" /run/dbus/system_bus_socket )
fi

# ------------------------------------------------------- system call filter ---
# bubblewrap applies the filter (seccomp-filter) to the app and everything it
# starts. It is opened as descriptor 9 right before bubblewrap runs: pasta
# closes the descriptors it inherits.
bwrap_cmd=( bwrap )
if (( CLAUDE_SECCOMP )); then
	seccomp_args=( )
	# Cowork's helper talks to its virtual machine over AF_VSOCK.
	(( CLAUDE_COWORK )) && seccomp_args+=( --vsock )
	"${LIBEXEC}/seccomp-filter" "${seccomp_args[@]}" >"${inst}/seccomp.bpf" \
		|| die "cannot write the system call filter (CLAUDE_SECCOMP=0 starts without it)"
	# shellcheck disable=SC2016 # expanded by that shell, not here
	bwrap_cmd=( /bin/sh -c 'exec 9<"$1" || exit 1; shift; exec "$@"' sh "${inst}/seccomp.bpf" bwrap --seccomp 9 )
fi

# ------------------------------------------------------------------ network ---
uid=$(id -u) gid=$(id -g) uname=$(id -un) gname=$(id -gn)
hosts_extra=( )

net_args=( )
runner=( )
landlock=( "${LIBEXEC}/landlock-scope" )
(( CLAUDE_REQUIRE_LANDLOCK )) && landlock+=( --require )
agent_sock=-

case "${network}" in
	internet|lan)
		printf 'nameserver %s\n' "${DNS_FORWARD}" >"${etc_dir}/resolv.conf"
		# No port forwarding in either direction unless configured, and the
		# gateway address is not mapped to this computer's loopback.
		pasta_args=( --config-net --quiet -4 -u none -T none -U none --no-map-gw --dns-forward "${DNS_FORWARD}" )
		if (( ${#CLAUDE_FORWARD_PORTS[@]} )); then
			for port in "${CLAUDE_FORWARD_PORTS[@]}"; do
				[[ ${port} =~ ^[0-9]{1,5}$ ]] || die "invalid port '${port}' in CLAUDE_FORWARD_PORTS"
				pasta_args+=( -t "127.0.0.1/${port}" )
			done
		else
			pasta_args+=( -t none )
		fi
		# Every IPv4 address of this computer. pasta gives the sandbox the
		# address of the default interface, which shadows that one address
		# only; services listening on all interfaces stay reachable through
		# the others (a VPN, container or bridge address) unless refused here.
		mapfile -t host_addrs < <(awk '$1 == "|--" { a = $2 } $1 == "/32" && $2 == "host" && $3 == "LOCAL" { print a }' \
			/proc/net/fib_trie 2>/dev/null | sort -u)
		(( ${#host_addrs[@]} )) || die "cannot read this computer's addresses from /proc/net/fib_trie"
		blocked=( "${host_addrs[@]}" )
		if [[ ${network} == internet ]]; then
			# Private, link-local, multicast and reserved ranges, plus every
			# subnet this computer is directly connected to.
			blocked+=( 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16
				172.16.0.0/12 192.0.0.0/24 192.168.0.0/16 198.18.0.0/15
				224.0.0.0/4 240.0.0.0/4 )
			while read -r iface dest gw _ _ _ _ mask _; do
				[[ ${iface} == Iface || ${iface} == lo ]] && continue
				[[ ${gw} == 00000000 && ${dest} != 00000000 ]] || continue
				m=$(( 16#${mask} )) bits=0
				while (( m )); do bits=$(( bits + (m & 1) )); m=$(( m >> 1 )); done
				blocked+=( "$(( 16#${dest:6:2} )).$(( 16#${dest:4:2} )).$(( 16#${dest:2:2} )).$(( 16#${dest:0:2} ))/${bits}" )
			done </proc/net/route
		fi
		# Permanent exceptions: addresses, networks or names (resolved on
		# this computer; a name gets one line in the sandbox's /etc/hosts).
		allow_rules=( )
		for entry in "${CLAUDE_LAN_ALLOW[@]}"; do
			port=
			if [[ ${entry} =~ ^(.+):([0-9]{1,5})$ ]]; then entry=${BASH_REMATCH[1]} port=${BASH_REMATCH[2]}; fi
			addrs=( )
			if [[ ${entry} =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}(/[0-9]{1,2})?$ ]]; then
				addrs=( "${entry}" )
			elif [[ ${entry} =~ ^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$ ]]; then
				mapfile -t addrs < <(getent ahostsv4 "${entry}" 2>/dev/null | awk '{print $1}' | sort -u)
				(( ${#addrs[@]} )) || { msg "CLAUDE_LAN_ALLOW: cannot resolve '${entry}', skipped"; continue; }
				for a in "${addrs[@]}"; do hosts_extra+=( "${a}"$'\t'"${entry}" ); done
			else
				die "invalid CLAUDE_LAN_ALLOW entry '${entry}' (use ADDRESS[/PREFIX][:PORT] or NAME[:PORT])"
			fi
			for a in "${addrs[@]}"; do
				if [[ -n ${port} ]]; then
					allow_rules+=( "ip daddr ${a} meta l4proto { tcp, udp } th dport ${port} accept" )
				else
					allow_rules+=( "ip daddr ${a} accept" )
				fi
			done
		done
		# Live grants and prompts for blocked attempts belong to internet mode.
		[[ ${network} == internet ]] && (( manager )) && agent_sock="${inst}/agent.sock"
		rules="${inst}/nft"
		{
			echo "table inet claude_sandbox {"
			echo "  set grant_hosts { type ipv4_addr; flags timeout; }"
			echo "  set grant_ports { type ipv4_addr . inet_proto . inet_service; flags timeout; }"
			echo "  chain output {"
			echo "    type filter hook output priority filter; policy accept;"
			echo "    oif \"lo\" accept"
			echo "    ip daddr ${DNS_FORWARD} meta l4proto { tcp, udp } th dport 53 accept"
			(( ${#allow_rules[@]} )) && printf '    %s\n' "${allow_rules[@]}"
			echo "    ip daddr @grant_hosts accept"
			echo "    ip daddr . meta l4proto . th dport @grant_ports accept"
			# Only connection attempts are reported; ICMP (such as an error reply
			# to a late DNS answer) is refused without a prompt.
			[[ ${agent_sock} != - ]] \
				&& echo "    ip daddr { $(IFS=,; echo "${blocked[*]}") } meta l4proto { tcp, udp } meta nftrace set 1"
			echo "    ip daddr { $(IFS=,; echo "${blocked[*]}") } counter reject with icmpx type admin-prohibited"
			echo "    meta nfproto ipv6 counter reject with icmpx type admin-prohibited"
			echo "  }"
			echo "}"
		} >"${rules}"
		# pasta starts the command as root of a new user and network namespace;
		# netns-init loads the rules and starts the network agent there, and
		# bubblewrap then drops back to you.
		runner=( pasta "${pasta_args[@]}" -- "${LIBEXEC}/netns-init" "${rules}" "${agent_sock}" "${landlock[@]}" -- "${bwrap_cmd[@]}" )
		net_args=( --uid "${uid}" --gid "${gid}" )
		;;
	none)
		: >"${etc_dir}/resolv.conf"
		runner=( "${landlock[@]}" -- "${bwrap_cmd[@]}" )
		net_args=( --unshare-net )
		;;
	host)
		cat /etc/resolv.conf >"${etc_dir}/resolv.conf" 2>/dev/null || : >"${etc_dir}/resolv.conf"
		runner=( "${landlock[@]}" -- "${bwrap_cmd[@]}" )
		net_args=( --ro-bind-try /run/systemd/resolve /run/systemd/resolve )
		;;
esac

# --------------------------------------------------------------- programs ---
prog_dirs=( )
for d in /usr/bin /usr/sbin /bin /sbin; do
	[[ -d ${d} && ! -L ${d} ]] && prog_dirs+=( "${d}" )
done
prog_names=( )
case "${CLAUDE_PROGRAMS}" in
	allow)
		case "${CLAUDE_PROGRAMS_PROFILE}" in
			basic) prog_names=( "${PROFILE_BASIC[@]}" ) ;;
			developer) prog_names=( "${PROFILE_DEVELOPER[@]}" ) ;;
			none) prog_names=( ) ;;
			*) die "CLAUDE_PROGRAMS_PROFILE must be basic, developer or none" ;;
		esac
		# The sandbox itself needs these.
		prog_names+=( "${CLAUDE_PROGRAMS_ALLOW[@]}" sh bash xdg-open gdbus )
		(( CLAUDE_COWORK )) && prog_names+=( qemu-system-x86_64 )
		;;
	deny) prog_names=( "${CLAUDE_PROGRAMS_DENY[@]}" ) ;;
esac
prog_re='^[][A-Za-z0-9._+-]{1,64}$'
for n in "${prog_names[@]}"; do
	[[ ${n} =~ ${prog_re} && ${n} != . && ${n} != .. ]] || die "invalid program name '${n}'"
done
# Allows one program of a restricted directory. Symbolic links stay links:
# bound as a file, a link would become a copy of its target at the wrong
# place, and programs that find their files relative to their real location
# (npm, npx, corepack) would not start. A target inside a program directory
# is allowed with the link; any other target is visible through /usr.
declare -A prog_done=( )
bind_prog() {
	local path="$1/$2" target dir depth=0
	while [[ -L ${path} ]] && (( depth++ < 8 )); do
		[[ -n ${prog_done[${path}]:-} ]] && return 0
		prog_done[${path}]=1
		target=$(readlink -- "${path}")
		prog_args+=( --symlink "${target}" "${path}" )
		[[ ${target} == /* ]] || target="${path%/*}/${target}"
		dir=$(realpath -m -- "${target%/*}")
		path="${dir}/${target##*/}"
		[[ " ${prog_dirs[*]} " == *" ${dir} "* ]] || return 0
	done
	[[ -e ${path} && -z ${prog_done[${path}]:-} ]] || return 0
	prog_done[${path}]=1
	prog_args+=( --ro-bind "${path}" "${path}" )
}
prog_args=( )
if (( live )); then
	# EXPERIMENTAL: the program directories come from a staging mount that the
	# mount helper changes while the app runs.
	for d in "${prog_dirs[@]}"; do
		s=${d#/}
		prog_args+=( --ro-bind "${inst}/stage/${s//\//_}" "${d}" )
	done
	mkdir -m 0755 "${inst}/stage"
	runner=( unshare --user --map-current-user --mount --keep-caps --
		"${LIBEXEC}/mount-helper" "${inst}/stage" "${inst}/mount.sock" "${CLAUDE_PROGRAMS}"
		"$(IFS=,; echo "${prog_names[*]}")" --
		setpriv --inh-caps=-all --ambient-caps=-all -- "${runner[@]}" )
elif [[ ${CLAUDE_PROGRAMS} == allow ]]; then
	for d in "${prog_dirs[@]}"; do
		prog_args+=( --tmpfs "${d}" )
	done
	for d in "${prog_dirs[@]}"; do
		for n in "${prog_names[@]}"; do bind_prog "${d}" "${n}"; done
	done
	for d in "${prog_dirs[@]}"; do
		prog_args+=( --remount-ro "${d}" )
	done
elif [[ ${CLAUDE_PROGRAMS} == deny ]]; then
	for d in "${prog_dirs[@]}"; do
		for n in "${prog_names[@]}"; do
			[[ -e ${d}/${n} || -L ${d}/${n} ]] && prog_args+=( --ro-bind /dev/null "${d}/${n}" )
		done
	done
fi

# ------------------------------------------------------------------- audio ---
# The app reaches PulseAudio/PipeWire only through the manager's audio broker:
# playback as configured, recording only after you allow the microphone.
audio_args=( ) audio_etc=( ) audio_env=( ) audio_sock='' pulse_real="${XDG_RUNTIME_DIR}/pulse/native"
if (( manager )) && [[ -S ${pulse_real} ]] && { (( CLAUDE_SPEAKERS )) || [[ ${CLAUDE_MIC} != deny ]]; }; then
	mkdir -m 0700 "${inst}/pulse"
	audio_sock="${inst}/pulse/native"
	printf 'autospawn = no\nenable-shm = no\nenable-memfd = no\n' >"${etc_dir}/pulse-client.conf"
	audio_args=( --bind "${inst}/pulse" "${XDG_RUNTIME_DIR}/pulse" )
	audio_etc=( --ro-bind "${etc_dir}/pulse-client.conf" /etc/pulse/client.conf )
	audio_env=( --setenv PULSE_SERVER "unix:${XDG_RUNTIME_DIR}/pulse/native" )
elif (( ! manager && ! handoff )) && [[ -S ${pulse_real} ]] && { (( CLAUDE_SPEAKERS )) || [[ ${CLAUDE_MIC} != deny ]]; }; then
	# The sound server's own socket is never passed in: any client of it can
	# load sound server modules, which run outside the sandbox.
	msg "no sandbox manager: sound and microphone are not available in this session"
fi

# ------------------------------------------------------------ /etc for the app ---
printf 'root:x:0:0:root:/root:/sbin/nologin\n%s:x:%s:%s::%s:/bin/bash\nnobody:x:65534:65534:nobody:/var/empty:/sbin/nologin\n' \
	"${uname}" "${uid}" "${gid}" "${HOME}" >"${etc_dir}/passwd"
printf 'root:x:0:\n%s:x:%s:%s\nnobody:x:65534:\n' "${gname}" "${gid}" "${uname}" >"${etc_dir}/group"
{
	printf '127.0.0.1\tlocalhost %s\n::1\tlocalhost\n' "${SANDBOX_HOSTNAME}"
	(( ${#hosts_extra[@]} )) && printf '%s\n' "${hosts_extra[@]}"
} >"${etc_dir}/hosts"
printf '%s\n' "${SANDBOX_HOSTNAME}" >"${etc_dir}/hostname"
# A machine ID of its own, so the app cannot match it with other programs.
[[ -s ${STATE_DIR}/machine-id ]] || tr -d '-' </proc/sys/kernel/random/uuid >"${STATE_DIR}/machine-id"

etc_list=( "${CLAUDE_ETC_ALLOW[@]}" "${CLAUDE_ETC_EXTRA[@]}" )
etc_args=( --tmpfs /etc )
for e in "${etc_list[@]}"; do
	[[ ${e} != /* && ${e} != *..* ]] || die "invalid /etc entry '${e}'"
	[[ -e /etc/${e} ]] && etc_args+=( --ro-bind "/etc/${e}" "/etc/${e}" )
done
# hosts is rewritten in place by the manager for live name grants.
for f in passwd group hosts hostname resolv.conf; do
	etc_args+=( --ro-bind "${etc_dir}/${f}" "/etc/${f}" )
done
etc_args+=( --ro-bind "${STATE_DIR}/machine-id" /etc/machine-id )
etc_args+=( "${audio_etc[@]}" --remount-ro /etc )

# ----------------------------------------------------------------- sandbox ---
rundir=${XDG_RUNTIME_DIR}
args=(
	--unshare-user --unshare-pid --unshare-ipc --unshare-uts --unshare-cgroup-try
	--hostname "${SANDBOX_HOSTNAME}"
	--die-with-parent --new-session --cap-drop ALL
	--clearenv
	"${net_args[@]}"
	--ro-bind /usr /usr
)
for p in "${CLAUDE_HIDE_PATHS[@]}"; do
	[[ ${p} == /* && -d ${p} ]] && args+=( --tmpfs "${p}" )
done
for d in bin sbin lib lib32 lib64; do
	if [[ -L /${d} ]]; then args+=( --symlink "$(readlink "/${d}")" "/${d}" )
	elif [[ -d /${d} ]]; then args+=( --ro-bind "/${d}" "/${d}" ); fi
done
args+=( "${prog_args[@]}" "${etc_args[@]}" )
# Hardware the app needs for graphics; host network devices stay hidden.
for s in block bus class dev devices; do
	[[ -d /sys/${s} ]] && args+=( --ro-bind "/sys/${s}" "/sys/${s}" )
done
# The class directories only hold links: the addresses of physical network,
# wireless and Bluetooth devices are below their bus device.
declare -A sys_hide=( [/sys/class/net]=1 [/sys/devices/virtual/net]=1 [/sys/class/ieee80211]=1 [/sys/class/bluetooth]=1 )
for l in /sys/class/net/* /sys/class/ieee80211/* /sys/class/bluetooth/*; do
	d=$(realpath -- "${l}" 2>/dev/null) || continue
	[[ ${d} == /sys/devices/*/* ]] && sys_hide[${d%/*}]=1
done
# USB devices, from each root hub down: serial numbers of what is plugged in,
# and per-device transfer counters (urbnum) that move with every key pressed
# on a USB keyboard. Graphics do not need them.
for l in /sys/bus/usb/devices/usb*; do
	d=$(realpath -- "${l}" 2>/dev/null) || continue
	[[ ${d} == /sys/devices/*/* ]] && sys_hide[${d}]=1
done
for d in "${!sys_hide[@]}"; do
	[[ -d ${d} ]] && args+=( --tmpfs "${d}" )
done
# Covered in the sandbox's /proc: the interrupt counters of single devices
# (they show when keys are pressed in other programs) and the names of the
# keys in your kernel keyrings.
: >"${inst}/empty"
chmod 0444 "${inst}/empty"
proc_cover=( )
for f in /proc/interrupts /proc/softirqs /proc/keys /proc/key-users; do
	[[ -e ${f} ]] && proc_cover+=( --ro-bind "${inst}/empty" "${f}" )
done
# /proc/irq/N/spurious counts every interrupt of that line as well.
[[ -d /proc/irq ]] && proc_cover+=( --tmpfs /proc/irq )
args+=(
	--proc /proc
	"${proc_cover[@]}"
	--dev /dev
	--tmpfs /run
	--perms 0700 --dir "${rundir}"
	--ro-bind "${wl_app_sock}" "${rundir}/wayland-0"
	--ro-bind "${app_bus_sock}" "${rundir}/bus"
	"${audio_args[@]}"
	--tmpfs /var
	--ro-bind "${STATE_DIR}/machine-id" /var/lib/dbus/machine-id
	--ro-bind-try /var/cache/fontconfig /var/cache/fontconfig
	--bind "${rt}/tmp" /tmp
	--bind "${CLAUDE_HOME_DIR}" "${HOME}"
	# Links opened by the app go to your browser through the OpenURI portal.
	--ro-bind "${LIBEXEC}/xdg-open" /usr/bin/xdg-open
	"${sys_args[@]}"
)
[[ ${app_file} != "${APP_BIN}" ]] && args+=( --ro-bind "${app_file}" "${APP_BIN}" )
for rel in "${CLAUDE_RO_HOME_PATHS[@]}"; do
	(( handoff )) && break
	[[ -e ${HOME}/${rel} ]] || continue
	no_sockets "CLAUDE_RO_HOME_PATHS entry" "${rel}" "$(realpath -- "${HOME}/${rel}")"
	plain_in_home "${HOME}/${rel}" && args+=( --ro-bind "${HOME}/${rel}" "${HOME}/${rel}" )
done
args+=( "${ws_args[@]}" )

if (( CLAUDE_GPU )); then
	args+=( --dev-bind-try /dev/dri /dev/dri )
	for dev in /dev/nvidia*; do args+=( --dev-bind "${dev}" "${dev}" ); done
fi
if (( CLAUDE_COWORK )); then
	args+=( --dev-bind-try /dev/kvm /dev/kvm --dev-bind-try /dev/vhost-vsock /dev/vhost-vsock )
fi

env_args=(
	--setenv HOME "${HOME}"
	--setenv USER "${uname}"
	--setenv LOGNAME "${uname}"
	--setenv SHELL /bin/bash
	--setenv PATH /usr/sbin:/usr/bin:/sbin:/bin
	--setenv XDG_RUNTIME_DIR "${rundir}"
	--setenv XDG_SESSION_TYPE wayland
	--setenv WAYLAND_DISPLAY wayland-0
	--setenv DBUS_SESSION_BUS_ADDRESS "unix:path=${rundir}/bus"
	--setenv TMPDIR /tmp
	--setenv CLAUDE_DESKTOP_SANDBOX 1
	# No accessibility bus: AT-SPI would let the app read other windows.
	--setenv NO_AT_BRIDGE 1
	--setenv GTK_A11Y none
	--setenv GIO_USE_PORTALS 1
	--setenv CLAUDE_SANDBOX_LINKS "$( (( manager )) && echo manager || echo portal )"
	"${audio_env[@]}"
)
case "${CLAUDE_NOTIFICATIONS}" in
	portal) env_args+=( --setenv NOTIFY_FORCE_PORTAL 1 ) ;;
	*) env_args+=( --setenv NOTIFY_IGNORE_PORTAL 1 ) ;;
esac
(( CLAUDE_SYSTEM_BUS )) && [[ -n ${system_sock:-} ]] \
	&& env_args+=( --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=/run/dbus/system_bus_socket )
if (( CLAUDE_SSH_AGENT )) && [[ -S ${SSH_AUTH_SOCK:-} ]]; then
	args+=( --ro-bind "${SSH_AUTH_SOCK}" "${rundir}/ssh-agent.sock" )
	env_args+=( --setenv SSH_AUTH_SOCK "${rundir}/ssh-agent.sock" )
fi
for var in LANG LANGUAGE LC_ALL LC_CTYPE LC_MESSAGES LC_NUMERIC LC_TIME LC_COLLATE \
	LC_MONETARY LC_PAPER LC_MEASUREMENT TZ XDG_CURRENT_DESKTOP XDG_SESSION_DESKTOP \
	DESKTOP_SESSION KDE_FULL_SESSION KDE_SESSION_VERSION XCURSOR_THEME XCURSOR_SIZE \
	GDK_SCALE GDK_DPI_SCALE GTK_THEME "${CLAUDE_PASS_ENV[@]}"; do
	[[ -n ${!var:-} ]] && env_args+=( --setenv "${var}" "${!var}" )
done

app_args=(
	--ozone-platform=wayland
	# File dialogs run inside the sandbox and show only what it can see.
	--xdg-portal-required-version=999
	"${CLAUDE_APP_ARGS[@]}"
)

# ----------------------------------------------------------------- manager ---
first_start=0
if (( CLAUDE_NOTIFY_FIRST_START )) && [[ ! -e ${STATE_DIR}/first-start-notified ]]; then
	first_start=1
	: >"${STATE_DIR}/first-start-notified"
fi
if (( manager )); then
	ws_joined=$(IFS=$'\x1f'; echo "${ws_list[*]}")
	{
		echo "NETWORK=${network}"
		echo "AGENT_SOCKET=$([[ ${agent_sock} != - ]] && echo "${agent_sock}")"
		echo "HOSTS_FILE=${etc_dir}/hosts"
		echo "SANDBOX_HOSTNAME=${SANDBOX_HOSTNAME}"
		echo "AUDIO_SOCKET=${audio_sock}"
		echo "PULSE_REAL=${pulse_real}"
		echo "SPEAKERS=${CLAUDE_SPEAKERS}"
		echo "MIC=${CLAUDE_MIC}"
		echo "KEYRING=${CLAUDE_KEYRING}"
		echo "PROGRAMS=${CLAUDE_PROGRAMS}"
		echo "PROGRAMS_LIVE=${live}"
		echo "PROGRAMS_LIST=${prog_names[*]}"
		echo "MOUNT_SOCKET=$( (( live )) && echo "${inst}/mount.sock")"
		echo "WORKSPACES=${ws_joined}"
		echo "WATCH_PID=$$"
		echo "LAUNCHER=$(realpath -- "$0")"
		echo "LAUNCH_ARGS=${network_override:+--network=${network_override}}"
		echo "HOME_DIR=${CLAUDE_HOME_DIR}"
		echo "FIRST_START=${first_start}"
	} >"${inst}/instance.conf"
	setsid claude-sandbox manager --instance "${inst}/instance.conf" </dev/null >/dev/null 2>&1 {lock_fd}>&- &
	# The keyring bridge must be there before the app looks for a keyring.
	if [[ ${CLAUDE_KEYRING} == own ]]; then
		for _ in {1..200}; do [[ -e ${inst}/ready ]] && break; sleep 0.1; done
		# Starting without it would silently move the sign-in from your keyring
		# to a file in Claude's home folder, and sign you out.
		[[ -e ${inst}/ready ]] || die "the sandbox manager did not start within 20 seconds (journalctl -t claude-sandbox). Set CLAUDE_KEYRING=basic to start without a keyring."
	fi
elif (( first_start )); then
	notify "Claude runs in hardened mode" \
		"It sees only your workspace folders and reaches only the internet. Right-click the Claude icon and choose About hardened mode, or run: man claude-desktop"
fi
if [[ ${network_override} == lan || ${network_override} == host ]]; then
	notify "Claude started with local network access" \
		"Until you quit it, Claude can reach devices on your local network."
fi
if (( ${#skipped_mounts[@]} )); then
	notify "Claude: a shared folder was left out" \
		"Claude's home folder has a link where a shared folder belongs, so it was not shared this time: ${skipped_mounts[*]}. Details: ${STATE_DIR}/app.log or man claude-desktop."
fi

# Sign-in and other secrets: through the keyring bridge into your keyring, or
# (basic) in Claude's home folder.
if [[ -e ${inst}/ready ]] && grep -qx 'KEYRING=own' "${inst}/ready"; then
	app_args+=( --password-store=gnome-libsecret )
	env_args+=( --setenv SECRET_SERVICE_BUS_NAME "${SECRETS_NAME}" )
else
	app_args+=( --password-store=basic )
fi

# Run in a subshell that closes the proxy pipes, so they stay out of the sandbox.
app_log="${STATE_DIR}/app.log"
if [[ ${CLAUDE_KEEP_TERMINAL:-0} != 1 ]] && { [[ -t 0 ]] || [[ -t 1 ]] || [[ -t 2 ]]; }; then
	msg "messages of the app and the sandbox go to ${app_log} (CLAUDE_KEEP_TERMINAL=1 keeps them here)"
fi
(
	for fd in "${SYNC_FDS[@]}"; do exec {fd}<&-; done
	# Started from a terminal, the app would hold that terminal: it could read
	# what you type there later (it is not stopped like a background job) and
	# write control sequences to it. bubblewrap would also show it as
	# /dev/console inside the sandbox.
	if [[ ${CLAUDE_KEEP_TERMINAL:-0} != 1 ]]; then
		{ [[ -t 1 ]] || [[ -t 2 ]]; } && (( ! handoff )) && : >"${app_log}"
		[[ -t 0 ]] && exec </dev/null
		[[ -t 1 ]] && exec >>"${app_log}"
		[[ -t 2 ]] && exec 2>>"${app_log}"
	fi
	exec "${runner[@]}" "${args[@]}" "${env_args[@]}" "${CLAUDE_BWRAP_ARGS[@]}" \
		-- "${LIBEXEC}/sandbox-init" -- "${APP_BIN}" "${app_args[@]}" "${app_cli[@]}"
) || exit $?
