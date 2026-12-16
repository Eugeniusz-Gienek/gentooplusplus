#!/bin/sh
# xdg-open inside the hardened Claude Desktop sandbox (bound over
# /usr/bin/xdg-open there). Web links go to your desktop through the OpenURI
# portal, so the browser starts outside the sandbox with your own profile.
# Nothing else is opened: local files and other schemes are refused.
[ $# -gt 0 ] || { echo "usage: xdg-open URL" >&2; exit 1; }
for uri in "$@"; do
	case "${uri}" in
		http://*|https://*|mailto:*|claude://*) ;;
		*)
			echo "xdg-open (Claude sandbox): only web links can be opened: ${uri}" >&2
			exit 1
			;;
	esac
	gdbus call --session --dest org.freedesktop.portal.Desktop \
		--object-path /org/freedesktop/portal/desktop \
		--method org.freedesktop.portal.OpenURI.OpenURI \
		"" "${uri}" "@a{sv} {}" >/dev/null || exit 4
done
