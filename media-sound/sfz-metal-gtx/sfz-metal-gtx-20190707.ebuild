# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="guitars"

inherit sfz

DESCRIPTION="Metal GTX: multi-articulation DI electric guitar (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/metal-gtx"
SRC_URI="https://drive.usercontent.google.com/download?id=1FurY3_x_tog_56irX1VDNyRCUt5JD7bO&export=download&confirm=t -> ${P}.archive"

# Version = date of the author's last update (2019/7/7). Clean DI recording:
# put an amp simulator (e.g. Ratatouille.lv2 + a NAM capture) after it.
LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
