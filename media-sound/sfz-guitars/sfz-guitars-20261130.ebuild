# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ guitar libraries"
HOMEPAGE="https://sfzinstruments.github.io/guitars/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="nonfree"

RDEPEND="
	media-sound/sfz-black-and-green-guitars
	media-sound/sfz-blue-jeans-and-moonbeams
	nonfree? (
		media-sound/sfz-metal-gtx
		media-sound/sfz-standard-guitar
		media-sound/sfz-the-slapper
	)
"
