# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="basses"

inherit sfz

DESCRIPTION="Fashionbass: Jazz bass in an odd fashion-designer body (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-fashionbass https://github.com/sfzinstruments/karoryfer.fashionbass"
SRC_URI="https://github.com/sfzinstruments/karoryfer.fashionbass/releases/download/v${PV}/Karoryfer.Fashionbass.v${PV}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
