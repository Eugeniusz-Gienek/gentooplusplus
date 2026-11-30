# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="folk"

inherit sfz

DESCRIPTION="Horse Pulse: bass tagelharpa played pizzicato (Karoryfer)"
HOMEPAGE="https://shop.karoryfer.com/pages/free-horse-pulse https://github.com/sfzinstruments/Karoryfer.HorsePulse"
SRC_URI="https://github.com/sfzinstruments/Karoryfer.HorsePulse/releases/download/v${PV}/Karoryfer_Horse_Pulse_${PV//.}.zip"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
