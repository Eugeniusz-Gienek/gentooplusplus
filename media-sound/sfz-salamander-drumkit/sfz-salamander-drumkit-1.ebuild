# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="drums"

inherit sfz

DESCRIPTION="Salamander Drumkit: acoustic drum kit"
HOMEPAGE="https://archive.org/details/SalamanderDrumkit"
SRC_URI="https://archive.org/download/SalamanderDrumkit/salamanderDrumkit.tar.bz2 -> ${P}.tar.bz2"

LICENSE="CC-BY-SA-3.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
