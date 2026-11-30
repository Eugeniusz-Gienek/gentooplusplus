# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="pianos"
SFZ_NAME="piano-in-162"
SFZ_MANUAL_URLS=( "magnet:?xt=urn:btih:4c1609b3098a309a32b6ce848dc3711b5182d9c9" )
SFZ_MANUAL_NOTE="That is a BitTorrent magnet link; the file inside is 'Ivy Audio - Piano in 162 sfz.zip'."

inherit sfz

DESCRIPTION="Piano in 162: Steinway Model B grand piano (Ivy Audio)"
HOMEPAGE="http://ivyaudio.com/Piano-in-162"
SRC_URI="${P}.archive"

# Ivy Audio publishes no licence for this free download; torrent only.
LICENSE="all-rights-reserved"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist fetch mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
