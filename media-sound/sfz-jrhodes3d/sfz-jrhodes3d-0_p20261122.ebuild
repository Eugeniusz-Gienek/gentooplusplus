# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

COMMIT="4508215a0ec6613a2af19d6f4dc7b329e0e7bba0"

SFZ_CATEGORY="pianos"

inherit sfz

DESCRIPTION="jRhodes3d: 1977 Rhodes Mark I Stage 73, unlooped samples"
HOMEPAGE="https://github.com/sfzinstruments/jlearman.jRhodes3d/ https://github.com/sfzinstruments/jlearman.jRhodes3d"
SRC_URI="https://github.com/sfzinstruments/jlearman.jRhodes3d/archive/${COMMIT}.tar.gz -> ${P}.tar.gz"

# Samples CC-BY-4.0, control files and demos CC0 (per the repo's LICENSE;
# the sfzinstruments catalogue still lists an older NC licence).
LICENSE="CC-BY-4.0 CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
