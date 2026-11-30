# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="drums"

inherit sfz

DESCRIPTION="Gogodze Phu Vol II: variable-fidelity drum kit (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-gogodze-phu-vol-ii https://github.com/sfzinstruments/karoryfer.gogodze-phu-vol-ii"
SRC_URI="https://github.com/sfzinstruments/karoryfer.gogodze-phu-vol-ii/releases/download/v${PV}/Karoryfer_Gogodze_Phu_vol_II.v${PV}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
