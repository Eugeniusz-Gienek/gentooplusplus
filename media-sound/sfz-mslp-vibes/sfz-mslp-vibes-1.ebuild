# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="melodic-percussion"

inherit sfz

DESCRIPTION="MSLP Vibes: three-octave vibraphone"
HOMEPAGE="http://www.bandshed.net/sounds/sfz/"
SRC_URI="http://www.bandshed.net/sounds/sfz/vibes.zip -> ${P}.zip"

LICENSE="CC-BY-3.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
