# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="orchestra"

inherit sfz

DESCRIPTION="Sonatina Symphonic Orchestra: sampled orchestral instruments"
HOMEPAGE="https://github.com/peastman/sso"
SRC_URI="https://github.com/peastman/sso/archive/refs/tags/v${PV}.tar.gz -> ${P}.tar.gz"

LICENSE="CC-Sampling-Plus-1.0"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"
