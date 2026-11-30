# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ synthesizer libraries"
HOMEPAGE="https://sfzinstruments.github.io/synthesizers/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"

RDEPEND="
	media-sound/sfz-tofurkey
"
