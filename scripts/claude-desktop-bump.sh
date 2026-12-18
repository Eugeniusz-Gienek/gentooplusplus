#!/usr/bin/env bash
# Maintainer helper for gentooplusplus: add the newest Claude Desktop release
# from Anthropic's apt repository as a new app-misc/claude-desktop ebuild.
#
# Trust chain: Anthropic's signing key (fingerprint pinned below, as published
# at https://code.claude.com/docs/en/desktop-linux) -> signed Release file ->
# SHA256 of the Packages index -> SHA256 of the .deb. Only a .deb that passes
# every step is written into the Manifest.
#
# Run it from a git checkout of the repository (no root needed):
#   scripts/claude-desktop-bump.sh [--check] [--prune]
#     --check   only report the installed, repository and newest upstream versions
#     --prune   remove older claude-desktop ebuilds after adding the new one
# Then review, commit and push the changes in app-misc/claude-desktop.
set -euo pipefail

REPO_URL="https://downloads.claude.ai/claude-desktop/apt/stable"
KEY_URL="https://downloads.claude.ai/claude-desktop/key.asc"
KEY_FPR="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
ARCH="amd64"
CP="app-misc/claude-desktop"

prune=0 check_only=0
for arg in "$@"; do
	case "${arg}" in
		--prune) prune=1 ;;
		--check) check_only=1 ;;
		*) echo "Unknown option: ${arg}" >&2; exit 2 ;;
	esac
done

die() { echo "ERROR: $*" >&2; exit 1; }

for tool in curl gpg sha256sum portageq ebuild ar tar; do
	command -v "${tool}" >/dev/null || die "'${tool}' is required"
done

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
overlay=${OVERLAY:-$(dirname "${script_dir}")}
pkgdir="${overlay}/${CP}"
[[ -d ${pkgdir} ]] || die "package directory not found: ${pkgdir} (set OVERLAY=...)"

work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
export GNUPGHOME="${work}/gnupg"
mkdir -m 700 "${GNUPGHOME}"

echo ">>> Verifying Anthropic's repository signature"
curl -fsSL -o "${work}/key.asc" "${KEY_URL}"
gpg --batch --quiet --import "${work}/key.asc" 2>/dev/null
imported=$(gpg --batch --with-colons --fingerprint | awk -F: '/^fpr/{print $10; exit}')
[[ ${imported} == "${KEY_FPR}" ]] || die "unexpected signing key fingerprint: ${imported}"

curl -fsSL -o "${work}/Release" "${REPO_URL}/dists/stable/Release"
curl -fsSL -o "${work}/Release.gpg" "${REPO_URL}/dists/stable/Release.gpg"
# Not through a pipe: with pipefail, grep -q ending at the first match can
# make gpg fail on a closed pipe and reject a valid signature.
sig_status=$(gpg --batch --status-fd 1 --verify "${work}/Release.gpg" "${work}/Release" 2>/dev/null) || true
grep -q "^\[GNUPG:\] VALIDSIG ${KEY_FPR} " <<<"${sig_status}" || die "Release signature is not valid"

curl -fsSL -o "${work}/Packages" "${REPO_URL}/dists/stable/main/binary-${ARCH}/Packages"
want_idx=$(awk -v f="main/binary-${ARCH}/Packages" '
	/^SHA256:/ { in_sha = 1; next }
	/^[A-Za-z0-9-]+:/ { in_sha = 0 }
	in_sha && $3 == f { print $1; exit }' "${work}/Release")
got_idx=$(sha256sum "${work}/Packages" | cut -d' ' -f1)
[[ -n ${want_idx} && ${want_idx} == "${got_idx}" ]] || die "Packages index checksum mismatch"

latest=$(awk '/^Version:/{print $2}' "${work}/Packages" | sort -V | tail -n1)
[[ ${latest} =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "unexpected upstream version format: '${latest}'"
want_deb=$(awk -v v="${latest}" '
	/^$/ { cur = "" }
	$1 == "Version:" { cur = $2 }
	cur == v && $1 == "SHA256:" { print $2; exit }' "${work}/Packages")
[[ -n ${want_deb} ]] || die "no SHA256 for ${latest} in the index"

# Newest ebuild, possibly with a revision (e.g. 18.35363.2-r1); the new
# version is copied from it and starts again without a revision.
current=$(find "${pkgdir}" -maxdepth 1 -name 'claude-desktop-*.ebuild' -printf '%f\n' \
	| sed 's/^claude-desktop-//; s/\.ebuild$//' | sort -V | tail -n1)
current_pv=${current%-r[0-9]*}
installed=$(portageq best_version / "${CP}" 2>/dev/null | sed 's|.*/claude-desktop-||') || true
echo "    installed: ${installed:-none}   repository: ${current:-none}   upstream: ${latest}"

(( check_only )) && exit 0
if [[ ${current_pv} == "${latest}" ]]; then
	echo ">>> The repository already has the newest version (${latest})."
	exit 0
fi
[[ -n ${current} ]] || die "no existing ebuild to copy from in ${pkgdir}"

# The Manifest is generated against a private DISTDIR, so no root is needed;
# existing DIST entries of older versions are kept as they are.
deb="claude-desktop_${latest}_${ARCH}.deb"
mkdir -p "${work}/distfiles"
echo ">>> Downloading ${deb}"
curl -fL --progress-bar -o "${work}/distfiles/${deb}" "${REPO_URL}/pool/main/c/claude-desktop/${deb}"
got_deb=$(sha256sum "${work}/distfiles/${deb}" | cut -d' ' -f1)
[[ ${got_deb} == "${want_deb}" ]] || die ".deb checksum mismatch (want ${want_deb}, got ${got_deb})"

# Hardened mode depends on parts of the .deb that can start programs outside
# the sandbox (files/claude-desktop-review.sh prints them). The ebuild pins
# the SHA-256 of that text in HARDENED_REVIEWED and stops a hardened build
# that differs; show here what changed, so it can be reviewed now.
review_text() {	# <deb> <dir>: prints the review text, unpacking into <dir>
	local deb=$1 dir=$2 member
	mkdir -p "${dir}/control" "${dir}/data"
	for member in control data; do
		local name
		name=$(ar t "${deb}" | grep -m1 "^${member}\.tar") || die "no ${member} archive in ${deb}"
		( cd "${dir}" && ar x "${deb}" "${name}" ) || die "cannot read ${deb}"
		tar -xf "${dir}/${name}" -C "${dir}/${member}" || die "cannot unpack ${name}"
	done
	bash "${pkgdir}/files/claude-desktop-review.sh" "${dir}/control" "${dir}/data"
}
echo ">>> Comparing what hardened mode depends on"
review_text "${work}/distfiles/${deb}" "${work}/new" > "${work}/new.txt"
new_sum=$(sha256sum "${work}/new.txt" | cut -d' ' -f1)
old_sum=$(sed -n 's/^HARDENED_REVIEWED="\([0-9a-f]*\)"$/\1/p' "${pkgdir}/claude-desktop-${current}.ebuild")
review_note=
if [[ ${new_sum} != "${old_sum}" ]]; then
	keep="${TMPDIR:-/tmp}/claude-desktop-${latest}-review"
	mkdir -p "${keep}"
	cp "${work}/new.txt" "${keep}/review.txt"
	distdir=$(portageq distdir 2>/dev/null) || distdir=""
	old_deb="${distdir}/claude-desktop_${current_pv}_${ARCH}.deb"
	if [[ -n ${distdir} && -f ${old_deb} ]]; then
		review_text "${old_deb}" "${work}/old" > "${work}/old.txt"
		diff -u --label "${current_pv}" --label "${latest}" "${work}/old.txt" "${work}/new.txt" \
			> "${keep}/changes.diff" || true
		echo "    CHANGED since ${current_pv}: ${keep}/changes.diff"
	else
		echo "    CHANGED since the reviewed version (${current_pv} is not in DISTDIR for a diff):"
		echo "    ${keep}/review.txt"
	fi
	review_note="
    Hardened mode: review ${keep} first. Mirror in src_install only what keeps
    the sandbox intact (nothing new may start outside it), then set in
    claude-desktop-${latest}.ebuild:
      HARDENED_REVIEWED=\"${new_sum}\"
    Until then, hardened builds of ${latest} stop in src_unpack."
else
	echo "    unchanged"
fi

echo ">>> Creating claude-desktop-${latest}.ebuild"
cp "${pkgdir}/claude-desktop-${current}.ebuild" "${pkgdir}/claude-desktop-${latest}.ebuild"
if (( prune )); then
	find "${pkgdir}" -maxdepth 1 -name 'claude-desktop-*.ebuild' \
		! -name "claude-desktop-${latest}.ebuild" -delete
fi
DISTDIR="${work}/distfiles" ebuild "${pkgdir}/claude-desktop-${latest}.ebuild" manifest >/dev/null

# Keep the verified .deb for a local emerge on this machine, if possible.
distdir=$(portageq distdir 2>/dev/null) || distdir=""
if [[ -n ${distdir} && -w ${distdir} ]]; then
	cp "${work}/distfiles/${deb}" "${distdir}/${deb}"
fi

cat <<EOF
>>> Done.${review_note}
>>> Review and publish:
    cd "${overlay}"
    git add ${CP}
    git commit -m "${CP}: add ${latest}"
    git push
EOF
