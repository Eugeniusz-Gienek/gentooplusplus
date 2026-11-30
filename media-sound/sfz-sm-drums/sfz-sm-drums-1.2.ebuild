# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="drums"

inherit sfz

DESCRIPTION="SM Drums: deeply sampled acoustic drum kit"
HOMEPAGE="https://smmdrums.wordpress.com/for-sfz-sforzando/"
SRC_URI="https://drive.usercontent.google.com/download?id=1DHs_jQyNGfls6j3mvyO9F8DpK8vkySLa&export=download&confirm=t -> ${P}.archive"

LICENSE="public-domain"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks strip"

BDEPEND="app-arch/libarchive[lzma]"
