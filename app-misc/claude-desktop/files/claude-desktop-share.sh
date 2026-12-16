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
	# shellcheck disable=SC1090
	source "${conf}"
done

if (( $# == 0 )) || [[ $1 == -h || $1 == --help ]]; then
	echo "usage: claude-desktop-share FILE|FOLDER..." >&2
	exit 2
fi

dest=
for entry in "${CLAUDE_WORKSPACES[@]}"; do
	[[ ${entry} == *:ro ]] && continue
	dest="${entry}/Inbox"
	break
done
[[ -n ${dest} ]] || { echo "no writable workspace in CLAUDE_WORKSPACES" >&2; exit 1; }

# shellcheck disable=SC2174
mkdir -p -m 0700 "${dest}"
# Existing files of the same name are kept as name.~1~ and so on.
cp -r --reflink=auto --backup=numbered -- "$@" "${dest}/"
echo "Copied to ${dest}"
