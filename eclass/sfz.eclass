# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

# @ECLASS: sfz.eclass
# @MAINTAINER:
# gentooplusplus overlay
# @SUPPORTED_EAPIS: 8
# @BLURB: install SFZ sample libraries under /usr/share/sounds/sfz
# @DESCRIPTION:
# Shared phases for SFZ instrument libraries.  Each library is installed as
# one directory tree:
#
#   /usr/share/sounds/sfz/${SFZ_CATEGORY}/${SFZ_NAME}/
#
# If the unpacked distfiles contain exactly one top-level directory, its
# contents are installed (no "Foo-1.0/" wrapper); otherwise everything that
# was unpacked is installed as is.  __MACOSX junk is dropped.
#
# Distfiles whose archive type is not known in advance (Google Drive
# downloads, hand-downloaded files) are named "*.archive" and unpacked by
# content (zip, 7z, RAR 4/5, tar.*) with libarchive's bsdtar, whose RAR
# reader is free software (no unRAR licence, no app-arch/7zip[rar]); such
# ebuilds need BDEPEND="app-arch/libarchive[lzma]".  If a download turns
# out to be an HTML page (e.g. Google Drive's large-file warning),
# unpacking stops with a hint.
#
# Libraries that can only be downloaded by hand (BitTorrent, OneDrive
# share pages...) additionally set RESTRICT="fetch" and list the matching
# download links in SFZ_MANUAL_URLS, shown by pkg_nofetch.
#
# The ebuild itself declares SRC_URI, RESTRICT and BDEPEND.
#
# @EXAMPLE:
#
# @CODE
# EAPI=8
#
# SFZ_CATEGORY="guitars"
#
# inherit sfz
#
# DESCRIPTION="Some guitar (SFZ sample library)"
# HOMEPAGE="https://example.org/some-guitar"
# SRC_URI="https://drive.usercontent.google.com/download?id=XYZ&export=download&confirm=t -> ${P}.archive"
# LICENSE="CC0-1.0"
# SLOT="0"
# KEYWORDS="~amd64"
# RESTRICT="binchecks strip"
# BDEPEND="app-arch/libarchive[lzma]"
# @CODE

case ${EAPI} in
	8) ;;
	*) die "${ECLASS}: EAPI ${EAPI:-0} not supported" ;;
esac

if [[ -z ${_SFZ_ECLASS} ]]; then
_SFZ_ECLASS=1

# @ECLASS_VARIABLE: SFZ_CATEGORY
# @REQUIRED
# @DESCRIPTION:
# Instrument category (sfzinstruments.github.io naming, e.g. "guitars",
# "melodic-percussion").  First path component below /usr/share/sounds/sfz.

# @ECLASS_VARIABLE: SFZ_NAME
# @DESCRIPTION:
# Directory name of the library below ${SFZ_CATEGORY}.  Defaults to ${PN}
# without its "sfz-" prefix.

# @ECLASS_VARIABLE: SFZ_MANUAL_URLS
# @DEFAULT_UNSET
# @DESCRIPTION:
# Array of download links for fetch-restricted libraries, in the same order
# as the distfiles in SRC_URI.  Shown by pkg_nofetch.

# @ECLASS_VARIABLE: SFZ_MANUAL_NOTE
# @DEFAULT_UNSET
# @DESCRIPTION:
# Optional extra line printed by pkg_nofetch (e.g. "this is a torrent").

S="${WORKDIR}"

# @FUNCTION: sfz_get_install_dir
# @DESCRIPTION:
# Print the install path of this library (without EPREFIX).
sfz_get_install_dir() {
	[[ -n ${SFZ_CATEGORY} ]] || die "${ECLASS}: SFZ_CATEGORY is not set"
	echo "/usr/share/sounds/sfz/${SFZ_CATEGORY}/${SFZ_NAME:-${PN#sfz-}}"
}

# @FUNCTION: _sfz_extract
# @USAGE: <archive> <destdir>
# @INTERNAL
# @DESCRIPTION:
# Unpack an archive by its magic bytes rather than its file name.
_sfz_extract() {
	local file=${1} dir=${2} magic
	magic=$(od -An -tx1 -N6 "${file}" | tr -d ' \n') || die
	case ${magic} in
		504b0304*|504b0506*|504b0708*|377abcaf271c*|52617221*|1f8b*|fd377a585a00*|425a68*|28b52ffd*)
			# zip, 7z, rar (v4 and v5), tar.gz/xz/bz2/zst: libarchive reads all
			# of them.  Force a UTF-8 locale, otherwise bsdtar refuses
			# non-ASCII member names (e.g. Japanese folder names) under C.
			LC_ALL=C.UTF-8 bsdtar -xf "${file}" -C "${dir}" \
				--no-same-owner --no-same-permissions \
				|| die "unpacking ${file##*/} failed"
			;;
		3c*|efbbbf3c*|0a3c*|0d0a3c*)
			eerror "${file##*/} is an HTML page, not an archive. Google Drive sends"
			eerror "one instead of big files when the direct link is refused (virus"
			eerror "scan warning, download quota). Delete it and its Manifest line,"
			eerror "download the file in a browser from the HOMEPAGE / SRC_URI link,"
			eerror "save it as ${file##*/} in your DISTDIR, then run 'ebuild ... manifest'."
			die "${file##*/}: got an HTML page instead of the archive"
			;;
		*)
			die "${file##*/}: unknown archive type (magic ${magic}); wrong file saved?"
			;;
	esac
}

# @FUNCTION: sfz_src_unpack
# @DESCRIPTION:
# Unpack "*.archive" distfiles by content, everything else as usual.
# All archives land in ${WORKDIR}; later ones win on clashing paths.
sfz_src_unpack() {
	local f
	for f in ${A}; do
		if [[ ${f} == *.archive ]]; then
			einfo "Unpacking ${f}"
			_sfz_extract "${DISTDIR}/${f}" "${WORKDIR}"
		else
			unpack "${f}"
		fi
	done
}

# @FUNCTION: sfz_src_install
# @DESCRIPTION:
# Install the library tree to $(sfz_get_install_dir).
sfz_src_install() {
	local src=${WORKDIR} entries

	rm -rf "${WORKDIR}"/__MACOSX || die
	entries=( "${WORKDIR}"/* )
	[[ -e ${entries[0]} ]] || die "nothing was unpacked"
	if [[ ${#entries[@]} -eq 1 && -d ${entries[0]} ]]; then
		src=${entries[0]}
	fi

	insinto "$(sfz_get_install_dir)"
	doins -r "${src}"/*
}

# @FUNCTION: sfz_pkg_nofetch
# @DESCRIPTION:
# Tell the user where to get each manual distfile and what to call it.
sfz_pkg_nofetch() {
	local f i=0
	einfo "${CATEGORY}/${PN} has to be downloaded by hand."
	[[ -n ${HOMEPAGE} ]] && einfo "Project page: ${HOMEPAGE%% *}"
	for f in ${A}; do
		einfo
		einfo "  download: ${SFZ_MANUAL_URLS[i]:-see the project page}"
		einfo "  save as:  ${f}"
		i=$(( i + 1 ))
	done
	einfo
	einfo "Put the file(s) into your DISTDIR (\`portageq distdir\` prints it)."
	[[ -n ${SFZ_MANUAL_NOTE} ]] && { einfo; einfo "${SFZ_MANUAL_NOTE}"; }
	einfo
	einfo "Keep the downloaded file as it is (no unpacking); its type is detected"
	einfo "automatically. If the overlay has no checksum for it yet, run:"
	einfo "  ebuild <overlay>/${CATEGORY}/${PN}/${PF}.ebuild manifest"
}

# @FUNCTION: sfz_pkg_postinst
# @DESCRIPTION:
# Point at the installed library.
sfz_pkg_postinst() {
	elog "SFZ files installed to ${EROOT}$(sfz_get_install_dir)"
	elog "Open the .sfz you want in sfizz (or any SFZ player)."
}

fi

EXPORT_FUNCTIONS src_unpack src_install pkg_nofetch pkg_postinst
