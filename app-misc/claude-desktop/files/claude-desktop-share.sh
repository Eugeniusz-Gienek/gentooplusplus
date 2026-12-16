#!/usr/bin/env bash
# Copy files or folders into the hardened Claude Desktop sandbox: they land in
# the "Inbox" folder of the first writable workspace. The app gets a copy,
# never the folder the original lives in.
set -euo pipefail

SYS_CONF=/etc/claude-desktop/hardened.conf
USER_CONF="${XDG_CONFIG_HOME:-${HOME}/.config}/claude-desktop/hardened.conf"
CLAUDE_WORKSPACES=( "${HOME}/ClaudeWorkspace" )
for conf in "${SYS_CONF}" "${USER_CONF}"; do
	[[ -f ${conf} ]] || continue
	owner=$(stat -c %u -- "${conf}")
	[[ ${owner} == 0 || ${owner} == "${EUID}" ]] || { echo "${conf} is not owned by root or you" >&2; exit 1; }
	[[ $(stat -c %A -- "${conf}") == ????????w? ]] && { echo "${conf} is world-writable" >&2; exit 1; }
	# shellcheck disable=SC1090
	source "${conf}"
done

if (( $# == 0 )) || [[ $1 == -h || $1 == --help ]]; then
	echo "usage: claude-desktop-share FILE|FOLDER..." >&2
	exit 2
fi

ws=
for entry in "${CLAUDE_WORKSPACES[@]}"; do
	[[ ${entry} == *:ro ]] && continue
	ws=${entry}
	break
done
[[ -n ${ws} ]] || { echo "no writable workspace in CLAUDE_WORKSPACES" >&2; exit 1; }
ws_real=$(realpath -e -- "${ws}") || { echo "workspace '${ws}' does not exist" >&2; exit 1; }
dest="${ws_real}/Inbox"

# The app can write to the workspace, so it could replace Inbox by a link to
# a folder outside the sandbox and have your files copied there. The folder
# is opened once, checked, and the copy then goes to that opened folder, not
# to its name.
[[ ! -L ${dest} ]] || { echo "${dest} is a symbolic link; remove it and try again" >&2; exit 1; }
# shellcheck disable=SC2174
mkdir -p -m 0700 "${dest}"
exec {dest_fd}<"${dest}"
[[ $(realpath -e -- "/proc/$$/fd/${dest_fd}") == "${dest}" ]] \
	|| { echo "${dest} is not a folder inside the workspace; remove it and try again" >&2; exit 1; }
# Existing files of the same name are kept as name.~1~ and so on (a link the
# app placed under that name is moved aside the same way, never written
# through). -H: a link given on the command line is copied as what it points to.
cp -R -H --reflink=auto --backup=numbered -t "/proc/$$/fd/${dest_fd}" -- "$@"
echo "Copied to ${dest}"
