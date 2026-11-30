# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="percussion"

inherit sfz

DESCRIPTION="Epic Tom: sixteen-tom percussion set (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/epic-tom"
SRC_URI="https://drive.usercontent.google.com/download?id=1Fn72nQs--h9iVzJlP3rJjcvakA-b309h&export=download&confirm=t -> ${P}.archive"

LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
