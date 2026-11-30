# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="guitars"

inherit sfz

DESCRIPTION="Standard Guitar: multi-articulation electric guitar (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/standard-guitar"
SRC_URI="https://drive.usercontent.google.com/download?id=1uoV7icZV1_IjiOGKM7Wm5_K5UkF41Fm3&export=download&confirm=t -> ${P}.archive"

LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
