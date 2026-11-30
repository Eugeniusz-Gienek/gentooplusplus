# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ orchestral libraries"
HOMEPAGE="https://sfzinstruments.github.io/orchestra/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="manual nonfree"

RDEPEND="
	media-sound/sfz-vsco2-ce
	nonfree? (
		media-sound/sfz-sonatina-symphonic-orchestra
	)
	manual? (
		nonfree? (
			media-sound/sfz-virtual-playing-orchestra
		)
	)
"
