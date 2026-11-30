# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="guitars"

inherit sfz

DESCRIPTION="The Slapper: slap guitars (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/the-slapper"
SRC_URI="https://drive.usercontent.google.com/download?id=1YmHJuK_98V4nBzahUX_o5XaJiy_hE_bU&export=download&confirm=t -> ${P}.archive"

LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
