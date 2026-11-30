# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

MY_PV="${PV/_rc/-RC}"

SFZ_CATEGORY="misc"
SFZ_NAME="vcsl"

inherit sfz

DESCRIPTION="Versilian Community Sample Library: orchestral and world instruments"
HOMEPAGE="https://github.com/sgossner/VCSL"
SRC_URI="https://github.com/sgossner/VCSL/archive/v${MY_PV}.tar.gz -> ${P}.tar.gz"

LICENSE="CC0-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
