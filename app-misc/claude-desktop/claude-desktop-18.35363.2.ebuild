# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

# Repackages Anthropic's official Claude Desktop .deb for Gentoo, unmodified.
# Based on app-misc/claude-desktop-1.21459.0 from the EmilienMottet overlay;
# dependencies refreshed against the 18.x .deb (Depends/Recommends + ELF NEEDED).
#
# The ebuild has no version-specific content: to update, copy it to the new
# version number and regenerate the Manifest. scripts/claude-desktop-bump.sh
# in this repository does both after checking the .deb against Anthropic's
# signed apt index.
#
# USE=hardened replaces /usr/bin/claude-desktop with a bubblewrap launcher
# (files/claude-desktop-hardened.sh): private home, workspace allowlist,
# minimal /etc, own network namespace (pasta + nftables), Wayland only,
# filtered D-Bus (one interface on one object per desktop service; the app's
# notifications through files/claude-desktop-dbus-filter.py), Landlock IPC
# scoping, a seccomp filter (files/claude-desktop-seccomp.c), a Wayland
# security context (files/claude-desktop-wayland-context.c), program
# profiles. xdg-dbus-proxy 0.1.6 or newer: the app's own D-Bus code (zbus)
# sends its authentication pipelined, which older versions misread. The sandbox manager
# (files/claude-sandbox.py, PyQt6 + jeepney) grants network, microphone and
# program access while the app runs and bridges the app's own keyring
# entries. The program file is renamed to claude-desktop.real and mounted at
# its usual path only inside the sandbox; outside, that path leads to the
# launcher. Documentation source: files/claude-desktop-hardened.md, rendered
# by scripts/claude-desktop-docs.sh into claude-desktop.1 and hardened.html.

EAPI=8

PYTHON_COMPAT=( python3_{12..15} )

inherit desktop linux-info pax-utils python-single-r1 readme.gentoo-r1 toolchain-funcs unpacker xdg

DESCRIPTION="Official Claude desktop app for Linux (Chat, Cowork, Claude Code)"
HOMEPAGE="https://claude.ai https://code.claude.com/docs/en/desktop-linux"
SRC_URI="https://downloads.claude.ai/claude-desktop/apt/stable/pool/main/c/${PN}/${PN}_${PV}_amd64.deb"
S="${WORKDIR}"

LICENSE="all-rights-reserved"
SLOT="0"
KEYWORDS="-* ~amd64"
IUSE="+appindicator +cowork gnome hardened +keyring +sandbox"
REQUIRED_USE="hardened? ( ${PYTHON_REQUIRED_USE} )"
RESTRICT="bindist mirror splitdebug strip test"

# Cowork runs its agent in a KVM microVM driven by cowork-linux-helper:
#  - QEMU is executed as /usr/bin/qemu-system-x86_64 with user-mode (slirp)
#    networking, vhost-vsock-pci and vhost-user-fs-pci (virtiofs);
#  - virtiofsd is probed at /usr/libexec/virtiofsd (Gentoo's location) and
#    /usr/bin/virtiofsd; the bundled copy is only used on Ubuntu 22.04;
#  - firmware is probed at the Debian paths /usr/share/OVMF/OVMF_CODE{_4M,}.fd
#    and VARS is derived by replacing OVMF_CODE with OVMF_VARS in that path,
#    so both files are bridged to Gentoo's edk2 layout in src_install.
RDEPEND="
	app-accessibility/at-spi2-core:2
	app-crypt/libsecret
	app-misc/ca-certificates
	dev-libs/expat
	dev-libs/glib:2
	dev-libs/nspr
	>=dev-libs/nss-3.26
	media-libs/alsa-lib
	media-libs/mesa[opengl(+)]
	media-video/pipewire
	net-print/cups
	sys-apps/dbus
	sys-apps/util-linux
	sys-apps/xdg-desktop-portal
	|| (
		sys-apps/xdg-desktop-portal-gtk
		sys-apps/xdg-desktop-portal-gnome
		kde-plasma/xdg-desktop-portal-kde
	)
	>=sys-libs/glibc-2.34
	virtual/openssh
	virtual/udev
	x11-libs/cairo
	x11-libs/gtk+:3
	x11-libs/libdrm
	x11-libs/libnotify
	x11-libs/libX11
	x11-libs/libXcomposite
	x11-libs/libXdamage
	x11-libs/libXext
	x11-libs/libXfixes
	x11-libs/libXrandr
	x11-libs/libXtst
	x11-libs/libxcb
	x11-libs/libxkbcommon
	x11-libs/pango
	x11-misc/xdg-utils
	appindicator? ( dev-libs/libayatana-appindicator )
	cowork? (
		app-emulation/qemu[qemu_softmmu_targets_x86_64(+),slirp(+)]
		app-emulation/virtiofsd
		|| (
			sys-firmware/edk2-bin[qemu_softmmu_targets_x86_64(+)]
			sys-firmware/edk2
		)
	)
	gnome? ( dev-libs/gjs )
	hardened? (
		dev-libs/wayland
		net-firewall/nftables
		net-misc/passt
		sys-apps/bubblewrap
		>=sys-apps/xdg-dbus-proxy-0.1.6
		>=x11-libs/libnotify-0.8.3
		${PYTHON_DEPS}
		$(python_gen_cond_dep '
			dev-python/jeepney[${PYTHON_USEDEP}]
			dev-python/pyqt6[dbus,gui,widgets,${PYTHON_USEDEP}]
		')
	)
	keyring? (
		|| (
			gnome-base/gnome-keyring
			kde-frameworks/kwallet
		)
	)
	sandbox? (
		net-misc/socat
		sys-apps/bubblewrap
	)
"
# The Wayland security context helper is built against libwayland-client from
# the protocol description in wayland-protocols (1.32 or newer has it).
DEPEND="
	hardened? (
		dev-libs/wayland
		>=dev-libs/wayland-protocols-1.32
	)
"
BDEPEND="
	$(unpacker_src_uri_depends)
	hardened? (
		dev-util/wayland-scanner
		virtual/pkgconfig
	)
"

QA_PREBUILT="usr/lib/${PN}/*"

# Short on purpose: the full description is man claude-desktop.
DISABLE_AUTOFORMATTING=1
DOC_CONTENTS="Claude Desktop runs in hardened mode (USE=hardened): a sandbox with a
private home folder, only the workspace folders you choose, internet but no
local network, a filtered desktop bus, and its own entries in your keyring.
Wayland is required.

While Claude runs, the shield icon in the system tray shows what it may
access and lets you allow or withdraw local servers, the microphone and
programs, open your configuration, and restart Claude.

Your settings are in ~/.config/claude-desktop/hardened.conf; Open my
configuration in the shield icon menu (or claude-sandbox config) lists all
settings there with their defaults.

Full description: man claude-desktop"

CLAUDE_HOME="/usr/lib/${PN}"

# Hardened mode: the parts of the .deb that can start programs outside the
# sandbox were reviewed for this version (files/claude-desktop-review.sh
# prints them: maintainer scripts, desktop entry, GNOME search provider, MIME
# types, files outside the app folder, programs beside the app). This is the
# SHA-256 of that text. A build that differs, for example one that ships
# resources/bin/ccd, stops in src_unpack until it is reviewed again.
HARDENED_REVIEWED="ce35b000d488f4de1104fdb15d7b0fca2c58bbb8bb31d1b8431f07d6001cb296"

pkg_setup() {
	# Soft checks only: USER_NS for the Chromium namespace sandbox (the SUID
	# chrome-sandbox is the fallback), KVM + VHOST_VSOCK for the Cowork VM;
	# for the hardened launcher namespaces (bubblewrap), TUN (pasta),
	# nftables (network rules), Landlock (IPC scoping) and seccomp (system
	# call filter).
	local CONFIG_CHECK="~USER_NS"
	use cowork && CONFIG_CHECK+=" ~KVM ~VHOST_VSOCK"
	use hardened && CONFIG_CHECK+=" ~PID_NS ~NET_NS ~UTS_NS ~IPC_NS ~TUN
		~NF_TABLES ~NF_TABLES_INET ~NFT_REJECT ~NFT_REJECT_INET ~SECURITY_LANDLOCK
		~SECCOMP ~SECCOMP_FILTER"
	linux-info_pkg_setup
	use hardened && python-single-r1_pkg_setup
}

src_unpack() {
	unpacker_src_unpack
	use hardened || return 0

	# The control archive (maintainer scripts), which unpacker leaves out.
	local deb="${DISTDIR}/${PN}_${PV}_amd64.deb" ctl got
	ctl=$("$(tc-getBUILD_AR)" t "${deb}" | grep -m1 '^control\.tar') \
		|| die "no control archive in ${deb}"
	"$(tc-getBUILD_AR)" p "${deb}" "${ctl}" > "${T}/${ctl}" || die
	mkdir "${T}/deb-control" || die
	pushd "${T}/deb-control" >/dev/null || die
	unpacker "${T}/${ctl}"
	popd >/dev/null || die

	bash "${FILESDIR}/${PN}-review.sh" "${T}/deb-control" "${WORKDIR}" \
		> "${T}/hardened-review.txt" || die
	got=$(sha256sum "${T}/hardened-review.txt") || die
	got=${got%% *}
	if [[ ${got} != "${HARDENED_REVIEWED}" ]]; then
		eerror "This build of Claude Desktop differs from the one reviewed for hardened"
		eerror "mode: in its maintainer scripts, desktop entry, GNOME search provider,"
		eerror "MIME types, files outside ${CLAUDE_HOME} or programs beside the app."
		eerror "Any of these can start a program outside the sandbox."
		eerror
		eerror "Review ${T}/hardened-review.txt (scripts/claude-desktop-bump.sh"
		eerror "shows what changed since the previous version), mirror in src_install"
		eerror "only what keeps the sandbox intact, then set in the ebuild:"
		eerror "  HARDENED_REVIEWED=\"${got}\""
		die "hardened mode: this build is not reviewed"
	fi
}

src_compile() {
	if use hardened; then
		local prog cmd
		for prog in landlock-scope:landlock sandbox-init:init seccomp-filter:seccomp; do
			cmd=( "$(tc-getCC)" ${CPPFLAGS} ${CFLAGS} ${LDFLAGS}
				-o "${prog%%:*}" "${FILESDIR}/${PN}-${prog#*:}.c" )
			echo "${cmd[@]}"
			"${cmd[@]}" || die "building ${prog%%:*} failed"
		done

		# wayland-context: the sandbox's own Wayland socket (security context).
		local pc xml
		pc=$(tc-getPKG_CONFIG)
		xml="$(${pc} --variable=pkgdatadir wayland-protocols)/staging/security-context/security-context-v1.xml"
		[[ -f ${xml} ]] || die "security-context-v1.xml not found (wayland-protocols too old?)"
		wayland-scanner client-header "${xml}" security-context-v1-client-protocol.h || die
		wayland-scanner private-code "${xml}" security-context-v1-protocol.c || die
		cmd=( "$(tc-getCC)" ${CPPFLAGS} ${CFLAGS} $(${pc} --cflags wayland-client) -I. ${LDFLAGS}
			-o wayland-context "${FILESDIR}/${PN}-wayland-context.c" security-context-v1-protocol.c
			$(${pc} --libs wayland-client) )
		echo "${cmd[@]}"
		"${cmd[@]}" || die "building wayland-context failed"
	fi
}

src_install() {
	local res="usr/lib/${PN}/resources"

	# Prebuilt Electron tree: cp -a keeps exec bits and symlinks intact.
	dodir /usr/lib
	cp -a "usr/lib/${PN}" "${ED}/usr/lib/" || die

	# SUID fallback sandbox for kernels without unprivileged user namespaces.
	# Not in hardened mode: bubblewrap sets no_new_privs, so the helper could
	# never be used there, and the launcher needs user namespaces anyway.
	if use hardened; then
		fperms 0755 "${CLAUDE_HOME}/chrome-sandbox"
	else
		fperms 4711 "${CLAUDE_HOME}/chrome-sandbox"
	fi

	if use hardened; then
		# The program file runs only inside the sandbox, where the launcher
		# mounts it at its usual path. Outside, that path leads to the
		# launcher, so start-at-login entries and other links the app wrote
		# while it ran unconfined start it in the sandbox.
		mv "${ED}${CLAUDE_HOME}/${PN}"{,.real} || die
		exeinto "${CLAUDE_HOME}"
		newexe "${FILESDIR}/${PN}-redirect.sh" "${PN}"
		# Allow V8's JIT under PaX/hardened kernels.
		pax-mark m "${ED}${CLAUDE_HOME}/${PN}.real"
	else
		pax-mark m "${ED}${CLAUDE_HOME}/${PN}"
	fi

	if use hardened; then
		# Sandboxed launcher in place of the .deb's symlink; the desktop entry
		# and claude:// links (Exec=claude-desktop %U) go through it.
		newbin "${FILESDIR}/${PN}-hardened.sh" "${PN}"
		newbin "${FILESDIR}/${PN}-share.sh" "${PN}-share"
		exeinto "/usr/libexec/${PN}"
		doexe landlock-scope sandbox-init seccomp-filter wayland-context
		newexe "${FILESDIR}/${PN}-xdg-open.sh" xdg-open
		# Sandbox manager (tray, prompts, command line), network agent, the
		# helper for live program lists and the D-Bus filter for notifications.
		python_newscript "${FILESDIR}/claude-sandbox.py" claude-sandbox
		python_scriptinto "/usr/libexec/${PN}"
		python_newscript "${FILESDIR}/${PN}-netns-init.py" netns-init
		python_newscript "${FILESDIR}/${PN}-mount-helper.py" mount-helper
		python_newscript "${FILESDIR}/${PN}-dbus-filter.py" dbus-filter
		python_scriptinto /usr/bin
		insinto "/etc/${PN}"
		doins "${FILESDIR}/hardened.conf"

		# Documentation: man claude-desktop (also as claude-desktop-hardened(7)
		# and claude-desktop-share(1)), the About page and a short README.gentoo.
		doman "${FILESDIR}/${PN}.1"
		newman - "${PN}-hardened.7" <<<".so man1/${PN}.1"
		newman - "${PN}-share.1" <<<".so man1/${PN}.1"
		insinto "/usr/share/${PN}"
		doins "${FILESDIR}/hardened.html"
		readme.gentoo_create_doc
	else
		# Same launcher layout as the official .deb; the app picks Wayland or
		# X11 itself (pass --ozone-platform=x11 to force XWayland).
		dosym -r "${CLAUDE_HOME}/${PN}" "/usr/bin/${PN}"
	fi

	# Terminal launcher, only in builds that ship it (mirrors the .deb postinst).
	# Not in hardened mode: it would run outside the sandbox, and what it
	# starts is not documented (18.35363.2 ships none).
	if [[ -x ${res}/bin/ccd ]] && ! use hardened; then
		dosym -r "${CLAUDE_HOME}/resources/bin/ccd" /usr/bin/ccd
	fi

	# Desktop entry (StartupWMClass=com.anthropic.Claude), icons, docs.
	domenu usr/share/applications/com.anthropic.Claude.desktop
	if use hardened; then
		# More items in the icon's menu (right-click in the launcher or task
		# manager). Unconfined, the app adds the Claude Code items to a copy of
		# this entry in your home; in the sandbox it cannot, so they are added
		# here, then the About page, the sandbox status window and a start
		# with local network access.
		local desktop="${ED}/usr/share/applications/com.anthropic.Claude.desktop"
		grep -q '^Actions=' "${desktop}" || die "desktop entry has no Actions key"
		local action id name url
		for action in \
			'ContinueLast|Continue Last Claude Code Session|claude://code/continue?session=last&source=desktop_action' \
			'NeedsInput|Sessions Waiting for You|claude://code/needs-input?source=desktop_action'
		do
			IFS='|' read -r id name url <<<"${action}"
			grep -q "^\[Desktop Action ${id}\]" "${desktop}" && continue
			sed -i "/^Actions=/s/\$/${id};/" "${desktop}" || die
			printf '\n[Desktop Action %s]\nName=%s\nExec=%s "%s"\n' \
				"${id}" "${name}" "${PN}" "${url}" >>"${desktop}" || die
		done
		sed -i '/^Actions=/s/$/AboutHardened;SandboxStatus;LocalNetwork;/' "${desktop}" || die
		cat >>"${desktop}" <<-EOF || die

			[Desktop Action AboutHardened]
			Name=About hardened mode
			Exec=${PN} --about-hardened

			[Desktop Action SandboxStatus]
			Name=Sandbox permissions
			Exec=claude-sandbox show

			[Desktop Action LocalNetwork]
			Name=Start with local network access
			Exec=${PN} --network=lan
		EOF
	fi
	insinto /usr/share/icons
	doins -r usr/share/icons/hicolor
	doicon "usr/share/pixmaps/${PN}.png"
	dodoc "usr/share/doc/${PN}/copyright"

	# .mcpb, .dxt and .skill MIME types (registered by the .deb postinst).
	insinto /usr/share/mime/packages
	doins "${res}/linux-mime/com.anthropic.Claude.xml"

	# GNOME Shell search provider (registered by the .deb postinst).
	if use gnome; then
		insinto /usr/share/gnome-shell/search-providers
		doins "${res}/gnome-search-provider/com.anthropic.Claude.search-provider.ini"
		insinto /usr/share/dbus-1/services
		doins "${res}/gnome-search-provider/com.anthropic.Claude.SearchProvider.service"
	fi

	if use cowork; then
		# Bridge the Debian firmware paths to Gentoo's edk2 / edk2-bin layout.
		dosym -r /usr/share/edk2/OvmfX64/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE.fd
		dosym -r /usr/share/edk2/OvmfX64/OVMF_VARS.fd /usr/share/OVMF/OVMF_VARS.fd

		# Load vhost_vsock at boot (systemd-modules-load and OpenRC both read this).
		insinto /usr/lib/modules-load.d
		newins - "${PN}.conf" <<<"vhost_vsock"
	fi
}

pkg_postinst() {
	xdg_pkg_postinst

	if use hardened; then
		# Printed on every install, not only the first one.
		local FORCE_PRINT_ELOG=1
		readme.gentoo_print_elog
		elog
		if [[ -x ${EROOT}${CLAUDE_HOME}/resources/bin/ccd ]]; then
			elog "This build ships a terminal launcher, ${CLAUDE_HOME}/resources/bin/ccd."
			elog "It is not linked to /usr/bin/ccd in hardened mode: it would run"
			elog "outside the sandbox. Start Claude with claude-desktop instead."
			elog
		fi
	fi

	if use cowork; then
		elog "Cowork runs its agent inside a KVM microVM. It needs:"
		elog "  - hardware virtualization enabled in the firmware (BIOS/UEFI)"
		elog "  - your user in the 'kvm' group for /dev/kvm and /dev/vhost-vsock:"
		elog "      gpasswd -a <user> kvm   (then log out and back in)"
		elog "  - the vhost_vsock module; it loads at boot from"
		elog "    /usr/lib/modules-load.d/${PN}.conf, or now with: modprobe vhost_vsock"
		elog
	fi
	if ! use hardened; then
		elog "Wayland is used automatically when available. If you see rendering or"
		elog "focus issues, start it with: claude-desktop --ozone-platform=x11"
		elog "Quick Entry on native Wayland needs your desktop's GlobalShortcuts portal."
		elog
		elog "Sign-in is stored in the Secret Service keyring (GNOME Keyring or"
		elog "KDE Wallet). Keep one unlocked keyring, or you will sign in on every launch."
		elog
		elog "USE=hardened runs the app in a sandbox that only sees chosen folders"
		elog "and the internet (requires a Wayland session); see"
		elog "https://github.com/Eugeniusz-Gienek/gentooplusplus/blob/main/app-misc/claude-desktop/files/claude-desktop-hardened.md"
		elog
	fi
	elog "Sign in with a claude.ai subscription or your organization's SSO."
	elog
	elog "The app does not update itself on Linux; new releases arrive through"
	elog "the gentooplusplus overlay (sync it, then emerge -u ${PN})."
}
