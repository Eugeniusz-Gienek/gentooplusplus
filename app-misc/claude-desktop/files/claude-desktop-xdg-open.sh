#!/bin/sh
# xdg-open inside the hardened Claude Desktop sandbox (bound over
# /usr/bin/xdg-open there). Links go to your desktop through the sandbox
# manager's link service, which opens web, mail and claude:// links only, so
# the browser starts outside the sandbox with your own profile. Without the
# manager (CLAUDE_SANDBOX_LINKS=portal), they go to the OpenURI portal
# directly. Nothing else is opened: local files and other kinds of links are
# refused.
[ $# -gt 0 ] || { echo "usage: xdg-open URL" >&2; exit 1; }
for uri in "$@"; do
	case "${uri}" in
		http://*|https://*|mailto:*|claude://*) ;;
		*)
			echo "xdg-open (Claude sandbox): only web links can be opened: ${uri}" >&2
			exit 1
			;;
	esac
	if [ "${CLAUDE_SANDBOX_LINKS:-}" = portal ]; then
		gdbus call --session --dest org.freedesktop.portal.Desktop \
			--object-path /org/freedesktop/portal/desktop \
			--method org.freedesktop.portal.OpenURI.OpenURI \
			"" "${uri}" "@a{sv} {}" >/dev/null || exit 4
		continue
	fi
	# The manager may still be starting: wait up to 10 seconds for it.
	tries=20
	while :; do
		err=$(gdbus call --session --dest org.gentooplusplus.ClaudeSandbox.Links \
			--object-path /org/gentooplusplus/ClaudeSandbox/Links \
			--method org.gentooplusplus.ClaudeSandbox.Links.Open \
			"${uri}" 2>&1 >/dev/null) && break
		case "${err}" in
			*ServiceUnknown*|*NameHasNoOwner*)
				tries=$((tries - 1))
				[ "${tries}" -gt 0 ] && { sleep 0.5; continue; } ;;
		esac
		echo "xdg-open (Claude sandbox): ${err}" >&2
		exit 4
	done
done
