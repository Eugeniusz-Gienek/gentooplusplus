# Copyright 1999-2026 Gentoo Authors
# Distributed under the terms of the GNU General Public License v2

EAPI=8

inherit desktop systemd xdg

DESCRIPTION="SwarmUI, a modular AI image and video generation web UI, on top of sci-ml/comfyui"
HOMEPAGE="
	https://swarmui.net/
	https://github.com/mcmonkeyprojects/SwarmUI
"

if [[ ${PV} == 9999 ]]; then
	inherit git-r3
	EGIT_REPO_URI="https://github.com/mcmonkeyprojects/SwarmUI.git"
	EGIT_BRANCH="master"
else
	# Upstream has not tagged a release since 0.9.8-Beta (Feb 2026), so this is
	# a snapshot of master; 0.9.8.4 is the version in src/SwarmUI.csproj.
	SWARMUI_COMMIT="a62f90db92a3409f269604da95f17b9b6b453c7f"
	SWARMUI_COMMIT_DATE="2026-12-10 21:11:45 -0800"
	SRC_URI="https://github.com/mcmonkeyprojects/SwarmUI/archive/${SWARMUI_COMMIT}.tar.gz -> ${P}.gh.tar.gz"
	S="${WORKDIR}/SwarmUI-${SWARMUI_COMMIT}"
	KEYWORDS="~amd64 ~arm64"
fi

LICENSE="MIT"
SLOT="0"

# The GPU flags pick the backend of the ComfyUI instance SwarmUI runs, when
# swarmui-setup creates it. Afterwards it is configured like every other
# sci-ml/comfyui instance (/etc/comfyui/instances/swarmui.conf).
IUSE="amd amd_mae +comfyui cpu desktop intel ipex nvidia rdna2 rdna3 systemd"
REQUIRED_USE="
	comfyui? ( ^^ ( nvidia amd intel ipex cpu ) )
	rdna2? ( amd )
	rdna3? ( amd )
"

# SwarmUI builds itself with the .NET SDK on its first start, and again when
# extensions are installed (NuGet packages come from nuget.org then). It
# targets net8.0 with RollForward=Major and upstream moves to .NET 10, so the
# 10.0 SDK both builds and runs it.
RDEPEND="
	acct-group/genai
	acct-user/genai
	dev-dotnet/dotnet-sdk-bin:10.0
	dev-vcs/git
	sys-apps/util-linux
	comfyui? ( >=sci-ml/comfyui-0.48.0-r1[uv] )
"
# for fowners in src_install
DEPEND="
	acct-group/genai
	acct-user/genai
"

SWARMUI_DIR="/opt/swarmui"

# Checks that a file still has the text a tweak needs. Dies when it does
# not, except in the live ebuild (warns, the tweak is skipped).
swarmui_has() {
	local file=$1 text=$2 content
	content=$(<"${file}") || die
	[[ ${content} == *"${text}"* ]] && return 0
	[[ ${PV} == 9999 ]] || die "${file}: text to patch not found"
	ewarn "${file}: upstream changed, skipping a packaged-install tweak there"
	return 1
}

# Replaces one exact piece of text in a file. Dies when it is not there,
# except in the live ebuild, where upstream may have moved on: then the
# install just keeps upstream's behaviour and says so.
swarmui_replace() {
	local file=$1 old=$2 new=$3 content
	content=$(<"${file}") || die
	if [[ ${content} != *"${old}"* ]]; then
		[[ ${PV} == 9999 ]] || die "${file}: text to patch not found"
		ewarn "${file}: upstream changed, skipping the packaged-install tweak there"
		return 0
	fi
	printf '%s\n' "${content/"${old}"/"${new}"}" > "${file}" || die
}

src_prepare() {
	default

	# Commit and date to show in place of git, which a packaged install has
	# not (written to package.env, passed on by swarmui-run).
	if [[ ${PV} == 9999 ]]; then
		SWARMUI_GIT_INFO=$(git log -1 --format='%h^%ci' 2>/dev/null)
		[[ -n ${SWARMUI_GIT_INFO} ]] || SWARMUI_GIT_INFO="${EGIT_VERSION:0:8}^$(date '+%F %T %z')"
	else
		SWARMUI_GIT_INFO="${SWARMUI_COMMIT:0:8}^${SWARMUI_COMMIT_DATE}"
	fi
	SWARMUI_GIT_INFO+="^${CATEGORY}/${PF}"

	# SwarmUI expects a git checkout. Without one it shows "Git failed to
	# load" and reports every folder without .git (itself, the ComfyUI
	# bridge) as having "unknown revisions" to update. With
	# SWARMUI_PACKAGE_GIT_INFO set (swarmui-run does), it shows the
	# packaged commit instead and treats such folders as up to date.
	# Extensions installed from the UI are git clones and still get checked.
	swarmui_replace src/Core/Program.cs \
		'string showOutput = await Utilities.RunGitProcess("show --no-patch --format=%h^%ci^%s HEAD");' \
		'string showOutput = Environment.GetEnvironmentVariable("SWARMUI_PACKAGE_GIT_INFO") is string pkgGit && pkgGit.Contains("^") ? pkgGit : await Utilities.RunGitProcess("show --no-patch --format=%h^%ci^%s HEAD");'
	swarmui_replace src/WebAPI/AdminAPI.cs \
		'        string fetchResult = await Utilities.RunGitProcess("fetch", folder);' \
		'        if (Environment.GetEnvironmentVariable("SWARMUI_PACKAGE_GIT_INFO") is not null && !Directory.Exists(Path.Combine(folder, ".git")) && !File.Exists(Path.Combine(folder, ".git")))
        {
            return nullOnNone ? null : new JObject() { ["count"] = 0, ["preview"] = new JArray() };
        }
        string fetchResult = await Utilities.RunGitProcess("fetch", folder);'

	# Same for the browser cache: pages load scripts with ?vary=<version>.<git
	# commit>; without git that only changes with SwarmUI's own version, so
	# after an upgrade browsers keep old scripts. Use the package version
	# (it carries a hash of the sources) from SWARMUI_PACKAGE_VERSION.
	swarmui_replace src/Utils/Utilities.cs \
		'            VaryID += ".GIT-" + GitCommit;
        }' \
		'            VaryID += ".GIT-" + GitCommit;
        }
        else if (Environment.GetEnvironmentVariable("SWARMUI_PACKAGE_VERSION") is string pkgVersion && pkgVersion.Length > 0)
        {
            VaryID += ".PKG-" + pkgVersion;
        }'

	# Defaults for a ComfyUI backend added in Server -> Backends: the bridge as
	# StartScript, and the installed editor. More GPUs (or more backends on
	# one GPU) are then: add a "ComfyUI Self-Starting" backend, set GPU_ID.
	local selfstart=src/BuiltinExtensions/ComfyUIBackend/ComfyUISelfStartBackend.cs
	swarmui_replace ${selfstart} \
		'        public string StartScript = "";' \
		'        public string StartScript = "dlbackend/ComfyUI/main.py";'
	swarmui_replace ${selfstart} \
		'        public string FrontendVersion = "LatestSwarmValidated";' \
		'        public string FrontendVersion = "None";'

	# A "Restart Server" button next to "Shutdown Server". Upstream can only
	# restart through "Update and Restart" with "Force Restart", which also
	# forces a full rebuild. This one only asks for a restart (exit code 42,
	# which swarmui-run turns into a restart), under the "restart" permission
	# (admins by default). All or nothing: three files have to fit together.
	local api=src/WebAPI/AdminAPI.cs page=src/Pages/_Generate/ServerTab.cshtml js=src/wwwroot/js/genpage/server/servertab.js
	if swarmui_has ${api} '        API.RegisterAPICall(ShutdownServer, true, Permissions.Shutdown);' \
		&& swarmui_has ${api} '    [API.APIDescription("Marks the server as under control of a remote management' \
		&& swarmui_has ${page} '<div class="server-manage-section" data-requiredpermission="shutdown">' \
		&& swarmui_has ${js} 'let shutdownConfirmationText = translatable("Are you sure you want to shut SwarmUI down?");'; then
		swarmui_replace ${api} \
			'        API.RegisterAPICall(ShutdownServer, true, Permissions.Shutdown);' \
			'        API.RegisterAPICall(ShutdownServer, true, Permissions.Shutdown);
        API.RegisterAPICall(RestartServer, true, Permissions.Restart);'
		swarmui_replace ${api} \
			'    [API.APIDescription("Marks the server as under control of a remote management' \
			'    [API.APIDescription("Restarts the server without updating or rebuilding anything. Returns success before the server goes down.", "\"success\": true")]
    public static async Task<JObject> RestartServer(Session session)
    {
        Logs.Warning($"User {session.User.UserID} requested server restart.");
        _ = Utilities.RunCheckedTask(async () =>
        {
            await Task.Delay(TimeSpan.FromSeconds(0.5));
            Program.RequestRestart();
        });
        return new JObject() { ["success"] = true };
    }

    [API.APIDescription("Marks the server as under control of a remote management'
		swarmui_replace ${page} \
			'<div class="server-manage-section" data-requiredpermission="shutdown">' \
			'<div class="server-manage-section" data-requiredpermission="restart">
                        <hr>
                        <div class="server-manage-restart">
                            <div class="server-status-section-title translate">Restart</div>
                            <div class="card-text">
                                <span class="translate">To restart the server without updating or rebuilding anything, click the button below.</span>
                                <br><button class="basic-button translate" onclick="restart_server()">Restart Server</button>
                                <span id="restart_notice_area"></span>
                            </div>
                        </div>
                    </div>
                    <div class="server-manage-section" data-requiredpermission="shutdown">'
		swarmui_replace ${js} \
			'let shutdownConfirmationText = translatable("Are you sure you want to shut SwarmUI down?");' \
			'let restartOnlyConfirmationText = translatable("Are you sure you want to restart SwarmUI?");
let restartingNoticeText = translatable("Restarting... please wait a moment, then refresh the page.");

function restart_server() {
    if (confirm(restartOnlyConfirmationText.get())) {
        genericRequest("RestartServer", {}, data => {
            getRequiredElementById("restart_notice_area").innerText = restartingNoticeText.get();
        });
    }
}

let shutdownConfirmationText = translatable("Are you sure you want to shut SwarmUI down?");'
	fi

	# git metadata, CI, Windows and Colab bits. No .git on purpose: updates
	# come from Portage, SwarmUI's own git-pull updater has nothing to pull.
	rm -rf .git .github .agents colab launchtools/7z || die
	rm -f ./*.bat ./*.ps1 || die

	# The web installer's "install ComfyUI" step becomes the bridge to
	# sci-ml/comfyui (only runs if someone deletes Data/ and reinstalls).
	cp "${FILESDIR}"/v2/comfy-install-linux.sh launchtools/comfy-install-linux.sh || die

	# For whoever follows upstream's docs and runs ./launch-linux.sh: same as
	# swarmui-web. Upstream's version wants a git checkout and a .NET in ~.
	cat > launch-linux.sh <<-EOF || die
		#!/bin/sh
		# Replaced by ${CATEGORY}/${PN}: runs SwarmUI like swarmui.service does.
		exec /usr/libexec/swarmui/swarmui-run "\$@"
	EOF
}

src_install() {
	local version=${PVR} srchash
	if [[ ${PV} == 9999 ]]; then
		version+="-${EGIT_VERSION:0:12}"
	fi
	# swarmui-run rebuilds SwarmUI whenever this string changes. The hash of
	# the (patched) sources makes it change with them too: a live reinstall
	# on the same upstream commit, or a change on the ebuild side.
	srchash=$(find src -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum) || die
	version+="-${srchash:0:12}"

	# SwarmUI compiles itself into src/bin and keeps Data, Models, Output and
	# extensions next to its code, so the whole tree stays genai's.
	insinto "${SWARMUI_DIR}"
	doins -r .
	fperms +x "${SWARMUI_DIR}"/launch-linux.sh "${SWARMUI_DIR}"/launchtools/comfy-install-linux.sh
	fowners -R genai:genai "${SWARMUI_DIR}"

	local backend=cpu
	if use nvidia; then
		backend=nv
	elif use amd; then
		backend=amd
		use rdna2 && backend=amd2
		use rdna3 && backend=amd3
	elif use intel; then
		backend=intel
	elif use ipex; then
		backend=ipex
	fi
	cat > "${T}"/package.env <<-EOF || die
		# Generated by ${CATEGORY}/${PF} from its USE flags, do not edit.
		# Override in /etc/swarmui/env.conf instead.
		SWARMUI_COMFY_BRIDGE="$(usex comfyui yes no)"
		SWARMUI_COMFY_BACKEND="${backend}"
		SWARMUI_COMFY_AMD_MAE="$(usex amd_mae yes no)"
		SWARMUI_GIT_INFO="${SWARMUI_GIT_INFO}"
	EOF
	echo "${version}" > "${T}"/package-version || die

	insinto /usr/libexec/swarmui
	doins "${FILESDIR}"/v2/common.sh "${FILESDIR}"/v2/comfy-bridge.py "${T}"/package.env "${T}"/package-version
	exeinto /usr/libexec/swarmui
	doexe "${FILESDIR}"/v2/{swarmui-run,swarmui-bridge}

	dobin "${FILESDIR}"/v2/{swarmui-web,swarmui-setup}

	insinto /etc/swarmui
	doins "${FILESDIR}"/v2/env.conf.example

	use systemd && systemd_dounit "${FILESDIR}"/v2/swarmui.service

	if use desktop; then
		domenu "${FILESDIR}"/v2/swarmui.desktop
		doicon -s 256 "${FILESDIR}"/swarmui-web.png
	fi
}

pkg_preinst() {
	xdg_pkg_preinst

	# Versions before 0.9.8.4_p20261210 stop and disable swarmui.service in
	# their pkg_prerm, which runs after this. Remember its state, so it can
	# be put back in pkg_postinst.
	SWARMUI_WAS_ACTIVE=
	SWARMUI_WAS_ENABLED=
	if [[ -z ${ROOT} ]] && systemd_is_booted; then
		# A swarmui.service of the admin's own (e.g. in /etc/systemd/system)
		# shadows ours: that one is none of our business.
		local frag
		frag=$(systemctl show --property=FragmentPath --value swarmui.service 2>/dev/null)
		if [[ -n ${frag} && ${frag} != "$(systemd_get_systemunitdir)/swarmui.service" ]]; then
			ewarn "swarmui.service is loaded from ${frag}, not from this package:"
			ewarn "not stopping, enabling or starting it. The package's unit only takes"
			ewarn "effect once that file is gone (systemctl daemon-reload)."
		else
			systemctl -q is-active swarmui.service 2>/dev/null && SWARMUI_WAS_ACTIVE=1
			systemctl -q is-enabled swarmui.service 2>/dev/null && SWARMUI_WAS_ENABLED=1
			if [[ -n ${SWARMUI_WAS_ACTIVE} ]]; then
				einfo "Stopping swarmui.service for the upgrade, will start it again afterwards."
				systemctl stop swarmui.service
			fi
		fi
	fi
	# the old layout has its runner in the install dir
	SWARMUI_FROM_LEGACY=
	[[ -e ${EROOT}${SWARMUI_DIR}/swarmui_runner.sh ]] && SWARMUI_FROM_LEGACY=1

	# Those old versions also delete ${SWARMUI_DIR}/dlbackend (their ComfyUI
	# checkout with its venv and custom nodes) in their pkg_prerm, which runs
	# after this. Rename it out of their reach first: same filesystem, so no
	# copying, however big the venv. pkg_postinst sets up the bridge anew.
	SWARMUI_SAVED_DLBACKEND=
	local dl="${EROOT}${SWARMUI_DIR}/dlbackend"
	if [[ -n ${SWARMUI_FROM_LEGACY} && -d ${dl} && -n $(ls -A "${dl}" 2>/dev/null) ]]; then
		local saved="${dl}.old-$(date +%Y%m%d-%H%M%S)"
		if mv "${dl}" "${saved}"; then
			SWARMUI_SAVED_DLBACKEND=${saved}
			einfo "Moved the old ${dl} to ${saved}, out of reach of the old version's cleanup."
		else
			ewarn "Could not move ${dl} aside; the old version's cleanup will delete it."
		fi
	fi
}

pkg_postinst() {
	xdg_pkg_postinst

	if [[ -n ${ROOT} ]]; then
		ewarn "ROOT is set, so nothing was set up. Run 'swarmui-setup' inside the target system."
		return
	fi

	systemd_is_booted && systemctl daemon-reload

	local g
	for g in video render; do
		if ! id -nG genai 2>/dev/null | grep -qw "${g}"; then
			ewarn "User genai is not in the ${g} group, the GPU may be invisible to it:"
			ewarn "  gpasswd -a genai ${g}"
		fi
	done

	einfo "Setting up SwarmUI: ComfyUI instance, bridge, settings and the .NET build."
	einfo "A fresh setup downloads Python, torch (several GB) and NuGet packages."
	if ! "${EROOT}"/usr/bin/swarmui-setup setup; then
		ewarn "Setup did not finish, see above. Fix the cause, then run: swarmui-setup"
	fi

	[[ -n ${SWARMUI_WAS_ENABLED} ]] && systemctl -q enable swarmui.service
	if [[ -n ${SWARMUI_WAS_ACTIVE} ]]; then
		einfo "Starting swarmui.service again."
		systemctl --no-block start swarmui.service || ewarn "Could not start swarmui.service, see journalctl -u swarmui"
	fi

	if [[ -z ${REPLACING_VERSIONS} || -n ${SWARMUI_FROM_LEGACY} ]]; then
		elog "SwarmUI layout:"
		elog "  ${SWARMUI_DIR}                SwarmUI, its Data, Models and Output (owned by genai)"
		elog "  ${SWARMUI_DIR}/dlbackend/ComfyUI  bridge to the sci-ml/comfyui instance 'swarmui'"
		elog "  /etc/swarmui/env.conf       launch settings (see env.conf.example)"
		elog "  /etc/comfyui/instances/swarmui.conf"
		elog "                              GPU backend, Python and ComfyUI flags of that instance"
		elog ""
		elog "Run it with:  systemctl enable --now swarmui.service"
		elog "          or: swarmui-web  (as root or genai)"
		elog "Status:       swarmui-setup status"
		elog ""
		elog "More GPUs: Server -> Backends -> add a \"ComfyUI Self-Starting\" backend and set"
		elog "its GPU_ID (StartScript is prefilled). Any number, also several on one GPU;"
		elog "they share the code, venv and models, each gets its own temp folder."
		elog ""
		elog "A new install lists models from SwarmUI's own ${SWARMUI_DIR}/Models and from"
		elog "the ComfyUI instance's folder (/opt/comfyui/models), ComfyUI folder names"
		elog "included; downloads go to Models/. Server -> Server Configuration -> Paths."
		elog "An existing Data/Settings.fds is never changed."
		elog ""
		elog "ComfyUI is updated by emerging sci-ml/comfyui, not from inside SwarmUI:"
		elog "leave the backend's AutoUpdate off, and use 'comfyui-instance build swarmui"
		elog "--upgrade-torch' instead of SwarmUI's torch update button."
	fi
	if [[ -n ${SWARMUI_FROM_LEGACY} ]]; then
		elog ""
		elog "Upgraded from the old layout. The ComfyUI bridge took the place of the old"
		elog "dlbackend/ComfyUI, so backend settings pointing at dlbackend/ComfyUI/main.py"
		elog "keep working. .NET now comes from dev-dotnet/dotnet-sdk-bin; /opt/genai/.dotnet"
		elog "is unused and can go."
	fi
	if [[ -n ${SWARMUI_SAVED_DLBACKEND} ]]; then
		ewarn "Your old dlbackend (previous ComfyUI install: code, venv, custom nodes) is kept as"
		ewarn "  ${SWARMUI_SAVED_DLBACKEND}"
		ewarn "Custom nodes you still want: move them from its ComfyUI/custom_nodes to"
		ewarn "  /opt/comfyui/instances/swarmui/custom_nodes"
		ewarn "then delete the rest; the old venv alone takes several GB."
	fi
}

pkg_config() {
	"${EROOT}"/usr/bin/swarmui-setup setup || die
}

pkg_prerm() {
	# Only on real removal: upgrades must neither disable the service nor
	# throw away the build or the backend (what every upgrade did before).
	[[ -n ${REPLACED_BY_VERSION} ]] && return 0

	local frag
	[[ -z ${ROOT} ]] && systemd_is_booted \
		&& frag=$(systemctl show --property=FragmentPath --value swarmui.service 2>/dev/null)
	if [[ ${frag} == "$(systemd_get_systemunitdir)/swarmui.service" ]]; then
		einfo "Stopping and disabling swarmui.service."
		systemctl stop swarmui.service 2>/dev/null
		systemctl disable swarmui.service 2>/dev/null
	fi
	# Build output only, it can be rebuilt. Data, Models and Output stay.
	rm -rf "${EROOT}${SWARMUI_DIR}"/src/bin "${EROOT}${SWARMUI_DIR}"/src/obj
}

pkg_postrm() {
	xdg_pkg_postrm
	[[ -n ${REPLACED_BY_VERSION} ]] && return 0

	[[ -z ${ROOT} ]] && systemd_is_booted && systemctl daemon-reload
	elog "Data, Models, Output and extensions were left in ${EROOT}${SWARMUI_DIR},"
	elog "configuration in ${EROOT}/etc/swarmui. The ComfyUI instance 'swarmui' still"
	elog "exists: comfyui-instance remove swarmui --purge"
	elog "Remove the rest by hand if you want it gone."
}
