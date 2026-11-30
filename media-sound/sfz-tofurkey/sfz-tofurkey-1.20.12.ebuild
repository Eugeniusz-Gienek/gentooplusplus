# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="synthesizers"

inherit sfz

DESCRIPTION="Tofurkey: sample-free SFZ synthesizer"
HOMEPAGE="https://docs.google.com/document/d/15XBK9LqTsNRG14JD23bidiAvaEaj8UXcT8O8PDTnS3o"
SRC_URI="https://drive.usercontent.google.com/download?id=1mYDHcbNjoZOOmVF5boaB7kbL73wjZ973&export=download&confirm=t -> ${P}.archive"

LICENSE="MIT"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/libarchive[lzma]"
