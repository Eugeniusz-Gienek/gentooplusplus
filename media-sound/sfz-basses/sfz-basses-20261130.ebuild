# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ bass libraries"
HOMEPAGE="https://sfzinstruments.github.io/basses/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="nonfree"

RDEPEND="
	media-sound/sfz-black-and-blue-basses
	media-sound/sfz-fashionbass
	media-sound/sfz-growlybass
	media-sound/sfz-kalimbass
	media-sound/sfz-pastabass
	media-sound/sfz-swagbass
	nonfree? (
		media-sound/sfz-standard-bass
	)
"
