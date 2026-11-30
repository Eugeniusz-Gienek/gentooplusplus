# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="pianos"

inherit sfz

DESCRIPTION="LivingRoom Upright Micro: free micro edition of an upright piano"
HOMEPAGE="https://keypleezer.com/livingroom-upright-piano/free-edition/micro-sfz/"
SRC_URI="https://downloads.keypleezer.com/dl-free-version-micro-sfz/v${PV//.}/livingroom-upright-piano-micro-sfz.zip -> ${P}.zip"

# Licence as listed by sfzinstruments.github.io; the vendor page itself only
# links a general EULA: https://keypleezer.com/eula-end-user-license-agreement/
LICENSE="CC-BY-SA-4.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/unzip"
