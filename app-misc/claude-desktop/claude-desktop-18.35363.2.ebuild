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

EAPI=8

inherit desktop linux-info pax-utils unpacker xdg

DESCRIPTION="Official Claude desktop app for Linux (Chat, Cowork, Claude Code)"
HOMEPAGE="https://claude.ai https://code.claude.com/docs/en/desktop-linux"
SRC_URI="https://downloads.claude.ai/claude-desktop/apt/stable/pool/main/c/${PN}/${PN}_${PV}_amd64.deb"
S="${WORKDIR}"

LICENSE="all-rights-reserved"
SLOT="0"
KEYWORDS="-* ~amd64"
IUSE="+appindicator +cowork gnome +keyring +sandbox"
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
BDEPEND="$(unpacker_src_uri_depends)"

QA_PREBUILT="usr/lib/${PN}/*"

CLAUDE_HOME="/usr/lib/${PN}"

pkg_setup() {
	# Soft checks only: USER_NS for the Chromium namespace sandbox (the SUID
	# chrome-sandbox is the fallback), KVM + VHOST_VSOCK for the Cowork VM.
	local CONFIG_CHECK="~USER_NS"
	use cowork && CONFIG_CHECK+=" ~KVM ~VHOST_VSOCK"
	linux-info_pkg_setup
}

src_install() {
	local res="usr/lib/${PN}/resources"

	# Prebuilt Electron tree: cp -a keeps exec bits and symlinks intact.
	dodir /usr/lib
	cp -a "usr/lib/${PN}" "${ED}/usr/lib/" || die

	# SUID fallback sandbox for kernels without unprivileged user namespaces.
	fperms 4711 "${CLAUDE_HOME}/chrome-sandbox"

	# Allow V8's JIT under PaX/hardened kernels.
	pax-mark m "${ED}${CLAUDE_HOME}/${PN}"

	# Same launcher layout as the official .deb; the app picks Wayland or X11
	# itself (pass --ozone-platform=x11 to force XWayland).
	dosym -r "${CLAUDE_HOME}/${PN}" "/usr/bin/${PN}"

	# Terminal launcher, only in builds that ship it (mirrors the .deb postinst).
	if [[ -x ${res}/bin/ccd ]]; then
		dosym -r "${CLAUDE_HOME}/resources/bin/ccd" /usr/bin/ccd
	fi

	# Desktop entry (StartupWMClass=com.anthropic.Claude), icons, docs.
	domenu usr/share/applications/com.anthropic.Claude.desktop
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

	if use cowork; then
		elog "Cowork runs its agent inside a KVM microVM. It needs:"
		elog "  - hardware virtualization enabled in the firmware (BIOS/UEFI)"
		elog "  - your user in the 'kvm' group for /dev/kvm and /dev/vhost-vsock:"
		elog "      gpasswd -a <user> kvm   (then log out and back in)"
		elog "  - the vhost_vsock module; it loads at boot from"
		elog "    /usr/lib/modules-load.d/${PN}.conf, or now with: modprobe vhost_vsock"
		elog
	fi
	elog "Wayland is used automatically when available. If you see rendering or"
	elog "focus issues, start it with: claude-desktop --ozone-platform=x11"
	elog "Quick Entry on native Wayland needs your desktop's GlobalShortcuts portal."
	elog
	elog "Sign-in is stored in the Secret Service keyring (GNOME Keyring or"
	elog "KWallet). Keep one unlocked keyring, or you will sign in on every launch."
	elog "Sign in with a claude.ai subscription or your organization's SSO."
	elog
	elog "The app does not update itself on Linux; new releases arrive through"
	elog "the gentooplusplus overlay (sync it, then emerge -u ${PN})."
}
