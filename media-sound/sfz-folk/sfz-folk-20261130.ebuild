# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ folk instrument libraries"
HOMEPAGE="https://sfzinstruments.github.io/folk/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"
IUSE="nonfree"

RDEPEND="
	media-sound/sfz-ganjo
	media-sound/sfz-horse-pulse
	nonfree? (
		media-sound/sfz-1912-strings
		media-sound/sfz-koto
		media-sound/sfz-mf-tin-whistle
	)
"
