# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="basses"

inherit sfz

DESCRIPTION="Growlybass: Squier Jazz bass (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-growlybass https://github.com/sfzinstruments/karoryfer.growlybass"
SRC_URI="https://github.com/sfzinstruments/karoryfer.growlybass/releases/download/v${PV}/Karoryfer.Growlybass.v${PV}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
