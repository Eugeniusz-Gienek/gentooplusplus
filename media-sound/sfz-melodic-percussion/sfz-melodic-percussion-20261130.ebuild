# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ melodic percussion libraries"
HOMEPAGE="https://sfzinstruments.github.io/melodic-percussion/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="nonfree"

RDEPEND="
	media-sound/sfz-mslp-vibes
	nonfree? (
		media-sound/sfz-terkelsen-marimba
	)
"
