# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="guitars"

inherit sfz

DESCRIPTION="Black And Green Guitars: two hollowbody electrics (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-black-and-green-guitars https://github.com/sfzinstruments/karoryfer.black-and-green-guitars"
SRC_URI="https://github.com/sfzinstruments/karoryfer.black-and-green-guitars/releases/download/v${PV}/Karoryfer_Black_And_Green_Guitars_${PV//.}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
