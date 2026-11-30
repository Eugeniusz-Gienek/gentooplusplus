# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="Meta package for the packaged SFZ drum kit libraries"
HOMEPAGE="https://sfzinstruments.github.io/drums/"
S="${WORKDIR}"

LICENSE="metapackage"
SLOT="0"
KEYWORDS="~amd64"

RDEPEND="
	media-sound/sfz-gogodze-phu-vol-ii
	media-sound/sfz-salamander-drumkit
	media-sound/sfz-sm-drums
"
