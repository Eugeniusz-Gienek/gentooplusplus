# Copyright 2019-2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

inherit acct-user

DESCRIPTION="User for GenAI - in order to keep their actions under control"
ACCT_USER_ID=665
ACCT_USER_GROUPS=( ${PN} video render )
ACCT_USER_HOME="/opt/genai"

acct-user_add_deps
