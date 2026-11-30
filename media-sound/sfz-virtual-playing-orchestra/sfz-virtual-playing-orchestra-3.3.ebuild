# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="orchestra"
SFZ_MANUAL_URLS=(
	"https://virtualplaying.com/go/virtual-playing-orchestra-v3-2-wave-files-onedrive/"
	"https://virtualplaying.com/go/virtual-playing-orchestra-v3-3-standard-scripts/"
	"https://virtualplaying.com/go/virtual-playing-orchestra-v3-3-performance-scripts/"
)
SFZ_MANUAL_NOTE="Wave files v3.2 + SFZ script packs v3.3 (the current set), merged into one folder."

inherit sfz

DESCRIPTION="Virtual Playing Orchestra: full free orchestral library"
HOMEPAGE="http://virtualplaying.com/virtual-playing-orchestra/"
SRC_URI="${P}-wave-files.archive ${P}-standard-scripts.archive ${P}-performance-scripts.archive"

LICENSE="Virtual-Playing-Orchestra"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks fetch strip"

BDEPEND="app-arch/libarchive[lzma]"
