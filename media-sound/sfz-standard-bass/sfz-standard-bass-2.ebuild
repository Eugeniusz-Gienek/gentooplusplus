# Copyright 2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

SFZ_CATEGORY="basses"

inherit sfz

DESCRIPTION="Standard Bass: multi-articulation bass (Unreal Instruments)"
HOMEPAGE="https://unreal-instruments.wixsite.com/unreal-instruments/standard-bass"
SRC_URI="https://drive.usercontent.google.com/download?id=1Xp4p4l3qIkQM2kAZf6al0Lpo3NQpcRwk&export=download&confirm=t -> ${P}.archive"

LICENSE="Unreal-Instruments"
SLOT="0"
KEYWORDS="~amd64"
RESTRICT="binchecks bindist mirror strip"

BDEPEND="app-arch/libarchive[lzma]"
