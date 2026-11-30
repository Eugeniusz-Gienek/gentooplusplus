# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="basses"

inherit sfz

DESCRIPTION="Swagbass: simple bass guitar library (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-swagbass https://github.com/sfzinstruments/karoryfer.swagbass"
SRC_URI="https://github.com/sfzinstruments/karoryfer.swagbass/releases/download/v${PV}/Karoryfer.Swagbass.v${PV}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
