# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="folk"
SFZ_NAME="1912"

inherit sfz

DESCRIPTION="1912: physical 5-string instrument (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/1912"
SRC_URI="https://drive.usercontent.google.com/download?id=1xOSOAQUgAHX_zbn4zn6KK0V8_LDR6a_W&export=download&confirm=t -> ${P}.archive"

LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
