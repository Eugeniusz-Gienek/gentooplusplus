# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="brass"

inherit sfz

DESCRIPTION="War Tuba: tuba sample library (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-war-tuba https://github.com/sfzinstruments/karoryfer.war-tuba"
SRC_URI="https://github.com/sfzinstruments/karoryfer.war-tuba/releases/download/v${PV}/Karoryfer_War_Tuba_v${PV//.}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
