# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ percussion libraries"
HOMEPAGE="https://sfzinstruments.github.io/percussion/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="nonfree"

RDEPEND="
	media-sound/sfz-breezy-day
	media-sound/sfz-the-clap
	nonfree? (
		media-sound/sfz-epic-tom
		media-sound/sfz-kitchen-x
		media-sound/sfz-wind-chime
	)
"
