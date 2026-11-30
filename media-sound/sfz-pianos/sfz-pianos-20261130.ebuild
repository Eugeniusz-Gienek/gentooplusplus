# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ piano libraries"
HOMEPAGE="https://sfzinstruments.github.io/pianos/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="manual nonfree"

RDEPEND="
	media-sound/sfz-jrhodes3c
	media-sound/sfz-jrhodes3d
	media-sound/sfz-livingroom-upright-micro
	media-sound/sfz-salamander-grand-piano
	manual? (
		nonfree? (
			media-sound/sfz-piano162
		)
	)
"
