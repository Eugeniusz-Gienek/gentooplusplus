# Copyright 1999-2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

DESCRIPTION="The GeneralUser soundfont"
HOMEPAGE="https://schristiancollins.com/generaluser.php"

SRC_URI="https://drive.google.com/uc?export=download&id=12ZzM70Nxnr4vqyUF0bbRKE_HXQgLRNid -> GeneralUser-GS.sf2"

#SRC_URI="https://github.com/mrbumpy409/GeneralUser-GS/raw/refs/heads/main/GeneralUser-GS.sf2"

LICENSE="MIT"
SLOT="0"
KEYWORDS="amd64 ~arm64 ~ppc ~ppc64 x86"
IUSE=""

RDEPEND=""

S="${WORKDIR}"

src_unpack() {
	cp "${DISTDIR}/GeneralUser-GS.sf2" "${S}/" || die
}

src_install() {
	insinto /usr/share/sounds/sf2
	doins GeneralUser-GS.sf2
}
