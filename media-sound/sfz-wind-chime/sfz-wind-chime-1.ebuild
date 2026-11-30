# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="percussion"

inherit sfz

DESCRIPTION="Wind Chime: wind chime percussion (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/wind-chime"
SRC_URI="https://drive.usercontent.google.com/download?id=1ZTifS6mozIfoMKYUydgDOUrFl700k6ed&export=download&confirm=t -> ${P}.archive"

LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
