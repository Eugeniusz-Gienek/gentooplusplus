# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

COMMIT="a61459a0cbf9c8f20d269b68693c656ff352de78"

SFZ_CATEGORY="pianos"

inherit sfz

DESCRIPTION="jRhodes3c: 1977 Rhodes Mark I Stage 73, looped samples"
HOMEPAGE="https://github.com/sfzinstruments/jlearman.jRhodes3c/ https://github.com/sfzinstruments/jlearman.jRhodes3c"
SRC_URI="https://github.com/sfzinstruments/jlearman.jRhodes3c/archive/${COMMIT}.tar.gz -> ${P}.tar.gz"

# Samples CC-BY-4.0, control files and demos CC0 (per the repo's LICENSE;
# the sfzinstruments catalogue still lists an older NC licence).
LICENSE="CC-BY-4.0 CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
