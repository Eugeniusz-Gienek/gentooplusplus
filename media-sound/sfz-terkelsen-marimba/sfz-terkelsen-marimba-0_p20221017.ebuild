# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

COMMIT="473e8dc5df1d8cafe3cde8d934e5be40f72e1d1e"

SFZ_CATEGORY="melodic-percussion"

inherit sfz

DESCRIPTION="Terkelsen's Marimba: stereo marimba, three velocity layers"
HOMEPAGE="https://github.com/sfzinstruments/Terkelsen.Marimba"
SRC_URI="https://github.com/sfzinstruments/Terkelsen.Marimba/archive/${COMMIT}.tar.gz -> ${P}.tar.gz"

# No licence is published for these samples (contributed by Lars Terkelsen,
# converted from GigaSampler by S. Christian Collins).
LICENSE="all-rights-reserved"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"
