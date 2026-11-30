# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="basses"

inherit sfz

DESCRIPTION="Black And Blue Basses: two 5-string bass guitars (Karoryfer)"
HOMEPAGE="https://karoryfer-samples.myshopify.com/pages/free-black-and-blue-basses https://github.com/sfzinstruments/karoryfer.black-and-blue-basses"
SRC_URI="https://github.com/sfzinstruments/karoryfer.black-and-blue-basses/releases/download/v${PV}/Black_And_Blue_Basses_${PV//.}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
