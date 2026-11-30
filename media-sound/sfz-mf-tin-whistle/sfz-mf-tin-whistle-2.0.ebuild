# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="folk"

inherit sfz

DESCRIPTION="MF Tin Whistle: D whistle with breath noises and ornaments"
HOMEPAGE="https://www.fiedler-audio.de/creative-commons-library/"
SRC_URI="https://www.fiedler-audio.de/cc-sounds/mf-tin-whistle2-ogg.zip -> ${P}.zip"

LICENSE="MF-Tin-Whistle"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
