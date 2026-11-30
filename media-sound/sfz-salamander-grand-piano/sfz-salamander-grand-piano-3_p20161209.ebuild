# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="pianos"

inherit sfz

DESCRIPTION="Salamander Grand Piano: Yamaha C5, 48 kHz / 24 bit"
HOMEPAGE="http://freepats.zenvoid.org/Piano/acoustic-grand-piano.html#SalamanderGrandPiano"
SRC_URI="http://freepats.zenvoid.org/Piano/SalamanderGrandPiano/SalamanderGrandPianoV3+20161209_48khz24bit.tar.xz -> ${P}.tar.xz"

LICENSE="CC-BY-3.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
