#!/usr/bin/env bash
# claude-desktop-review - part of app-misc/claude-desktop[hardened].
#
# Prints what hardened mode depends on in Anthropic's .deb, for review:
#  - the maintainer scripts: they register things that run outside any
#    sandbox (the GNOME search provider, the ccd terminal launcher, MIME
#    types), and the ebuild mirrors some of them by hand
#  - the desktop entry and the GNOME search provider, which the ebuild
#    installs and which start programs outside the sandbox
#  - the MIME types, which decide what files are opened with Claude
#  - the files outside the app folder, and the programs in the app folder and
#    its resources (a new one, such as resources/bin/ccd, must not be linked
#    or registered without a look at what it starts)
# The ebuild compares the SHA-256 of this text with HARDENED_REVIEWED, so a
# new build that differs in any of these stops until it is reviewed; the bump
# script shows what changed.
#
# Usage: claude-desktop-review CONTROL_DIR DATA_DIR
#   CONTROL_DIR  the unpacked control.tar of the .deb
#   DATA_DIR     the unpacked data.tar of the .deb
#
# Distributed under the terms of the GNU General Public License v2

set -euo pipefail
export LC_ALL=C
ctl=$1
app=usr/lib/claude-desktop
cd -- "$2"

show() {	# <title> <file>...
	local title=$1 f
	shift
	echo "== ${title}"
	for f in "$@"; do
		[[ -f ${f} ]] || continue
		echo "-- ${f##*/}"
		cat -- "${f}"
		echo	# a file may end without a line break
	done
}

show "maintainer scripts" "${ctl}"/{preinst,postinst,prerm,postrm,triggers,conffiles}
show "desktop entry" usr/share/applications/*.desktop
show "GNOME search provider" "${app}"/resources/gnome-search-provider/*
show "MIME types" "${app}"/resources/linux-mime/*
echo "== files outside ${app}"
find . -mindepth 1 -path "./${app}" -prune -o ! -type d -print | sort
echo "== programs in ${app} and its resources (app.asar.unpacked aside)"
find "./${app}" -maxdepth 1 -type f -perm -u+x -print | sort
find "./${app}/resources" -path "./${app}/resources/app.asar.unpacked" -prune \
	-o -type f -perm -u+x -print | sort
