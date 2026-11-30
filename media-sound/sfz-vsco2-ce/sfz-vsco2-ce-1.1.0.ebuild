# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="orchestra"

inherit sfz

DESCRIPTION="VS Chamber Orchestra 2: Community Edition (Versilian Studios)"
HOMEPAGE="https://github.com/sgossner/VSCO-2-CE"
SRC_URI="https://github.com/sgossner/VSCO-2-CE/archive/${PV}.tar.gz -> ${P}.tar.gz"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
