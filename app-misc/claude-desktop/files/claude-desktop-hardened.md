# Name

claude-desktop - start Claude Desktop in a hardened sandbox (USE=hardened)

# Synopsis

**claude-desktop** [**\-\-network**=*MODE*] [_APP-OPTIONS_] [_URL_]

**claude-desktop \-\-about-hardened**

**claude-desktop-share** _FILE_|_FOLDER_...

**claude-sandbox** **status**|**show**|**allow**|**revoke**|**programs**|**restart**|**config**|**about** ...

# Description

**claude-desktop** starts the official Claude Desktop app for Linux inside a sandbox built from bubblewrap, pasta, nftables, xdg-dbus-proxy, Landlock, a seccomp filter and a Wayland security context. The app itself is installed unmodified from Anthropic's signed package; the sandbox is built around it each time it starts.

Inside the sandbox the app sees a private home directory, the workspace folders you choose, a read-only minimal view of the system and the internet. It does not see the rest of your home directory, your keys, other programs, this computer's local services, your local network or the other secrets in your keyring, unless you allow them.

While the app runs, the sandbox manager shows a shield icon in the system tray. It asks you with a desktop notification when Claude tries to reach a local address or use the microphone, and lets you grant and withdraw access at any time without restarting the app.

This page describes what the sandbox does, why, how to configure it and what it does not cover. The same text is available as a web page with **claude-desktop \-\-about-hardened**, from the shield icon (**About hardened mode**), or from the Claude icon: right-click it and choose **About hardened mode**.

# Why hardened mode exists

The interface of Claude Desktop is not part of the installed package: it is loaded from claude.ai every time the app runs. That interface controls the app's local features, such as Cowork, Claude Code and access to folders and files, through about 28 programming interfaces that the app provides to it.

Verifying Anthropic's signature, which this overlay does for every update, confirms that the installed program is genuine. It cannot confirm what the remotely loaded interface asks that program to do. If the servers that deliver the interface, or an account with access to them, were ever compromised or used in a way you did not agree to, an unconfined app would act with all the rights of your user: every file, every key, every service and every device your user can reach.

Hardened mode moves the decision about what the app may reach out of the app and into your operating system. The limits apply whoever controls the other end, and the app cannot lift them.

The app's executable checks the integrity of its own code archive and refuses to run modified code. For that reason the sandbox does not change the app; it only limits what the app can reach.

# What the app can see

**Private home directory**
:   _~/.local/share/claude-desktop-hardened/home_ is mounted as the app's home directory. Sign-in, settings, MCP servers (_.config/Claude/claude_desktop_config.json_), Claude Code and Cowork data are stored there. Data of an earlier, unconfined installation in _~/.config/Claude_ is not used, so you sign in once more. The app's storage folder for artifacts and scheduled tasks (Settings, Desktop app, default _~/Claude_) is inside this home too, at _~/.local/share/claude-desktop-hardened/home/Claude_; to keep it in your real _~/Claude_, add "${HOME}/Claude" to **CLAUDE_WORKSPACES**. Links to local folders in the app do not open your file manager; use **Open Claude's home folder** in the shield icon menu.

**Workspace folders**
:   The folders listed in **CLAUDE_WORKSPACES** appear at their real paths, writable or read-only. Default: _~/ClaudeWorkspace_, created on first start. Your whole home directory, a folder that contains the launcher configuration or state, and the sandbox home itself are refused as workspaces. So are folders where programs outside the sandbox keep their sockets, and any folder that contains one: your runtime folder (_/run/user/UID_, with the session bus, the systemd user manager, gpg-agent and the sound server), _/run/dbus_, _/run/systemd_, _/tmp_ and _/var/tmp_ as a whole, _/tmp/.X11-unix_, _/dev_, _/proc_ and _/sys_. Through such a socket the app would talk to the program behind it directly, past every filter of the sandbox, and read-only sharing does not prevent that. The same applies to **CLAUDE_EXTRA_RO_PATHS** and **CLAUDE_RO_HOME_PATHS**; any other socket the launcher finds near the top of a shared folder is named in a warning. Workspaces below your home directory and the read-only parts of your home (**CLAUDE_RO_HOME_PATHS**) are mounted at their places inside the private home directory, which the app owns. If the launcher finds a link at such a place, it does not share that folder for this start and names it in a notification and in the log; remove the link in Claude's home folder to share the folder again.

**/usr, read-only**
:   The app, its libraries and the tools Claude Code runs live in _/usr_. Its content is installed by Portage and is the same as on every system with the same packages. _/usr/local_ and _/usr/src_ are hidden (**CLAUDE_HIDE_PATHS**).

**/etc, allowlist only**
:   Only what programs need to run is visible: the dynamic linker cache, fonts, CA certificates, time zone, GTK and XDG defaults, graphics driver settings and a few similar files (**CLAUDE_ETC_ALLOW**). _passwd_, _group_, _hosts_, _hostname_ and _resolv.conf_ are generated for each start and contain only your own user and the sandbox's own network settings. Configuration in _/etc_ such as Portage, network, VPN, mount and service settings is not visible.

**Machine identity**
:   The host name inside the sandbox is _claude-sandbox-_ plus six random characters, chosen once per user and computer and kept with the launcher state. Your computers appear under different names in your Claude account, and their real names are not sent. **CLAUDE_HOSTNAME** sets another name; **CLAUDE_HOSTNAME="$(uname -n)"** uses this computer's real name. The app gets a machine ID of its own, stored outside the sandbox, so it cannot be matched with other programs on this computer.

**Not visible at all**
:   The rest of your home directory (including SSH and GPG keys, browser profiles, mail and other projects), other users' files, _/opt_, _/var_ (apart from the font cache), _/srv_, _/mnt_, _/media_, _/root_ and _/run_.

**/proc and /sys**
:   The app has its own process list and cannot see or signal your other programs. From _/sys_ it sees the device information graphics drivers need; network and USB devices are hidden. In _/proc_, the interrupt counters of single devices (_interrupts_, _softirqs_) and the list of your kernel keys (_keys_, _key-users_) are empty, and _/proc/irq_ is hidden: the counters would show when keys are pressed in other programs.

# Network

By default the app has its own network namespace, provided by pasta, with IPv4 internet access only.

**internet** (default)
:   Connections to the internet work. Blocked: this computer's own services, on any of the addresses it has when Claude starts (including VPN, container and bridge addresses; an address that appears later, such as a VPN connected afterwards, is blocked from the next start), private address ranges (10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 100.64.0.0/10), link-local, multicast and reserved ranges, and every subnet this computer is directly connected to. Name resolution goes to 169.254.1.53 inside the sandbox; pasta forwards these queries to the first name server of this computer.

**lan**
:   As **internet**, but the local network is reachable. This computer's own services stay blocked, on all of the addresses it has when Claude starts. Prompts and live grants belong to **internet** mode.

**host**
:   No network isolation: the app shares this computer's network, including localhost services. Use only when needed.

**none**
:   No network at all, only the sandbox's own loopback interface. The app cannot reach Anthropic in this mode.

The default mode is set with **CLAUDE_NETWORK**. To allow the local network for one session, quit Claude and start it with **claude-desktop \-\-network=lan**, or right-click the Claude icon and choose **Start with local network access**. The mode is fixed when the app starts; a second start only passes its arguments, such as a claude:// link, to the running app.

Single devices or services on the local network can be allowed while the app runs, see the next section, or permanently with **CLAUDE_LAN_ALLOW**, for example a corporate proxy or a printer. Entries are addresses, networks or host names, each with an optional port. Names are resolved on this computer when Claude starts; the sandbox gets one line for each name in its own _/etc/hosts_, never your real one. Development servers started by Claude Code inside the sandbox can be opened from this computer with **CLAUDE_FORWARD_PORTS**; they are forwarded to 127.0.0.1 only.

The firewall rules are loaded before the app starts, in a network namespace the app has no rights over, so the app cannot change them. If the rules cannot be loaded, the app does not start.

# Live permissions: the sandbox manager

The sandbox manager (**claude-sandbox**) starts with the app, runs outside the sandbox and ends with the app. It changes the sandbox's permissions while Claude runs; nothing needs a restart.

**Tray icon**
:   A shield in the system tray: green with the defaults, yellow while something extra is allowed. Its menu shows the network mode, active grants with the time left (each can be revoked), recently blocked attempts, microphone controls and the program mode, followed by **Open Claude's home folder**, **Open my configuration**, **About hardened mode**, **Restart Claude** and **Stop Claude now**. The last line of the menu names the icon: Claude Desktop sandbox manager. A left click opens the status window.

**Status window**
:   Everything Claude may access now, including which keyring it uses, active permissions with **Revoke** buttons, the microphone buttons, recently blocked attempts (double-click to allow one for an hour), **Allow a local server...** and **Restart Claude**. Also opened with **claude-sandbox show**, or from the Claude icon's right-click menu (**Sandbox permissions**).

**Network prompts**
:   When Claude tries to reach a blocked local address, a notification names the address, port and, when known, its host name, with the buttons **Review...** and **Deny**. **Review...** opens the sandbox manager's own window with the request filled in, where you choose 15 minutes, 1 hour, 8 hours, until Claude quits or always. A grant covers that address and port only. After **Deny** the same address does not ask again for five minutes; an unanswered notification counts as no for one minute. No notification button grants access by itself: the app can talk to the notification service too, and on some desktops it could change another program's notification or press its buttons (KDE Plasma accepts both from any program). At most three questions are open at a time; further attempts are listed under Recently blocked.

**Allow a local server**
:   From the tray menu, the status window or **claude-sandbox allow host**: an address, a network address with port, or a host name. A name is resolved on this computer, so names from your own _/etc/hosts_ work without that file becoming visible; the sandbox gets one line for this name only, removed again when the grant ends. Durations: 15 minutes, 1 hour, 8 hours, until Claude quits, or always.

**Microphone**
:   The app reaches your sound server only through the manager's audio broker. Playback works (**CLAUDE_SPEAKERS**). When the app starts recording, a notification asks, with **Review...** and **Deny**; the microphone is turned on in the status window (15 minutes, 1 hour or until Claude quits), and the recording waits up to a minute for that. Revoking, from the tray, the status window or **claude-sandbox revoke mic**, or the end of the grant stops running recordings at once; the app's connection to the sound server stays, so its next recording asks again. The broker also refuses commands that would load sound server modules, change devices, change, move or stop other programs' streams, list other programs' streams and clients, stop the sound server, or use shared memory.

**Always**
:   An **Always** decision is written to _~/.config/claude-desktop/hardened.conf_ (for example **CLAUDE_LAN_ALLOW+=( "nas.lan:8080" )**), where you can see and remove it.

**Journal**
:   Every request, grant, denial and revocation is logged: **journalctl -t claude-sandbox**.

The firewall grants are kernel set elements with timeouts, so a timed grant ends even if the manager is not running. Revoking also cuts connections that are already open.

# Restarting Claude

**Restart Claude in the app's own menu**
:   Restarts only the app. The sandbox, the sandbox manager and all permissions granted for this session stay. A small init process inside the sandbox (sandbox-init) keeps the sandbox open while the app's relaunch helper starts the new app process.

**Restart Claude in the shield icon menu**
:   Restarts the app, its sandbox and the sandbox manager, and reads your configuration again; use it after changing a setting. Permissions granted for the session end; **Always** permissions stay. If Claude is still working, the app may ask before it quits. Also available as **claude-sandbox restart**.

**claude-sandbox stop**
:   End Claude and its sandbox at once, without asking the app (see Restarting Claude). Works without the sandbox manager and also ends a sandbox whose launcher is gone.

**Stop Claude now in the shield icon menu**
:   Ends Claude and everything in its sandbox at once, from outside and without asking the app; work the app has not saved is lost. **Quit** and **Restart Claude** only ask the app to end, so use **Stop Claude now** if Claude does not react or does something you did not ask for. Also available as **claude-sandbox stop**, which works without the sandbox manager.

# Keyring

The app keeps its sign-in and other secrets (such as SSH passwords and environment variables it stores) encrypted with a key from your keyring. In hardened mode it reaches your keyring only through the keyring bridge of the sandbox manager:

- The bridge uses whatever keyring your desktop provides through the Secret Service interface: KDE Wallet (also through its own Secret Service name when "Use KWallet for the Secret Service interface" is off), GNOME Keyring or KeePassXC. Nothing needs to be selected per desktop.
- Every entry the app creates is marked as Claude's. The app finds, reads, changes and deletes only marked entries. Your other secrets are invisible to it, even when it asks for them by their exact address; locking the keyring, creating or deleting collections and changing aliases are refused.
- The names of the attributes the app gives its entries are stored with the prefix _claude-desktop-sandbox:_ (the app sees them without it), so other programs' searches never find an entry the app made and never use a value it chose. Entries from versions before this, stored without the prefix, are still found.
- Secrets travel encrypted between the app and your keyring; the bridge does not decrypt them.
- The entries appear in your keyring manager as Chromium Safe Storage and Chrome Safe Storage Control, with the attribute claude-desktop-sandbox.

If no keyring is available, Claude keeps its sign-in in its home folder without a keyring (as with **CLAUDE_KEYRING=basic**), the app shows its own message about the missing keyring, and the sandbox manager explains once how to set one up: on KDE Plasma, turn on KDE Wallet in System Settings; on other desktops, install GNOME Keyring (app-crypt/gnome-keyring) or turn on the Secret Service integration of KeePassXC. Then choose **Restart Claude** in the shield icon menu. The status window and **claude-sandbox status** show which keyring is in use. If the sandbox manager does not start within 20 seconds, Claude does not start either: starting without the bridge would move the sign-in out of your keyring and sign you out. **CLAUDE_KEYRING=basic** starts without a keyring.

# Start at login and desktop entries

The program file is renamed to _/usr/lib/claude-desktop/claude-desktop.real_ and mounted at its usual path _/usr/lib/claude-desktop/claude-desktop_ only inside the sandbox. Outside, that path leads to the launcher. Entries the app wrote while it ran unconfined, such as a start-at-login entry in _~/.config/autostart_ or service menus of the file manager, therefore start it in the sandbox.

Inside the sandbox, the app's own **Start on login** setting has no effect, because the app cannot write to your real autostart folder. To start Claude at login, add **claude-desktop \-\-startup** to your desktop's autostart settings.

When the app ran unconfined, it also wrote its own copy of the desktop entry to _~/.local/share/applications_. That copy hides the sandbox items of the system entry, so the sandbox manager adds the missing items to it (only to copies the app marked as generated). If the items still do not appear in the icon's menu on KDE Plasma, run **kbuildsycoca6 \-\-noincremental**.

# Programs

Programs that Claude Code may run from the standard program directories (_/usr/bin_, _/usr/sbin_, _/bin_, _/sbin_) can be limited.

**CLAUDE_PROGRAMS=all**
:   All installed programs are available (default).

**CLAUDE_PROGRAMS=allow**
:   Only a profile plus your list: **CLAUDE_PROGRAMS_PROFILE=basic** (shell, core utilities, find, grep, sed, awk, diff, archive tools and similar), **developer** (basic plus git, make, compilers, Python, Node.js, ripgrep, jq, curl and similar) or **none**, extended with **CLAUDE_PROGRAMS_ALLOW**.

**CLAUDE_PROGRAMS=deny**
:   All programs except those in **CLAUDE_PROGRAMS_DENY**, for example ssh, nc or rsync.

The lists apply when Claude starts. With **CLAUDE_PROGRAMS_LIVE=1** they can be changed while Claude runs, from the tray menu or with **claude-sandbox programs allow**|**block** _NAME_. Live mode is experimental: it needs a mount namespace of its own around the sandbox and may not work on every kernel or system. If it cannot start, Claude does not start and says so; set **CLAUDE_PROGRAMS_LIVE=0** to go back.

Program lists are a convenience, not a security boundary. Claude Desktop contains a complete Node.js runtime and can do most of what a command-line tool does without one. Executables outside the standard directories, such as compiler internals under _/usr/libexec_, and programs the app places in its own home directory remain reachable. The boundaries that hold are the files, network and devices described above.

# Display: Wayland is required

Under X11 every client can read the keyboard input and the screen content of every other window, so no sandbox can protect you there. The launcher refuses to start in an X11 session, and the app never receives the X11 socket. For X11 desktops, rebuild with USE=-hardened.

Hardened profiles enable USE=hardened globally. On an X11 desktop with a hardened profile, add **app-misc/claude-desktop -hardened** to _/etc/portage/package.use_.

On its own socket, the compositor trusts every client: KDE Plasma (KWin) and wlroots compositors such as sway offer screen capture, input injection, clipboard managers and window lists there. The launcher therefore asks the compositor for a socket of the app's own with a Wayland security context (wp_security_context_v1), which marks its clients as sandboxed; the compositor then withholds those interfaces. KWin and wlroots compositors support it. Exception: KWin up to at least Plasma 6.7 still offers the clipboard manager interface (ext-data-control) to sandboxed clients, see Known limitations. Where the compositor does not, the app starts on the compositor's own socket with a notice (**CLAUDE_WAYLAND_CONTEXT=auto**); **require** refuses to start then, **off** never uses it.

On Linux 6.12 or newer, Landlock additionally blocks abstract UNIX sockets outside the sandbox, such as the Xwayland socket, and signals to processes outside. On older kernels a warning is printed at every start; **CLAUDE_REQUIRE_LANDLOCK=1** turns it into an error.

# D-Bus, keyring and portals

The app reaches the session bus only through xdg-dbus-proxy. Allowed: the tray icon (**CLAUDE_TRAY**), notifications through a filter (**CLAUDE_NOTIFICATIONS**, below), screen saver inhibition and these desktop portals: Settings, OpenURI, Inhibit and GlobalShortcuts, and Notification with **CLAUDE_NOTIFICATIONS=portal** (**CLAUDE_PORTALS**). Each desktop service is limited to one interface on one object. A whole service name would not do: such names belong to the desktop shell itself (plasmashell, kded6, KWin or gnome-shell), whose other objects can run scripts.

Blocked: direct access to the Secret Service keyring and KWallet (the app uses the keyring bridge instead, see Keyring), the accessibility bus (it would let the app read the content of other windows), systemd, KLauncher, Flatpak and every other service. The system bus is off.

The app shows its notifications by calling the desktop's notification service itself. That service accepts more from a program than a text: paths of image files, which the desktop shell then opens and decodes itself, the name and icon of any other program, markup, a reply field, and the ids of other programs' notifications, to replace or close them. Its signals reach every program that listens, so a program also learns which buttons were pressed on other programs' notifications and what was typed into their reply fields. The proxy cannot check arguments, so a filter sits in front of it (**CLAUDE_NOTIFICATIONS=filtered**, the default):

- The app's notifications appear under Claude's own name and icon, with plain text (markup is shown as text), at most 8 buttons, no reply field, and only urgency and sound hints. At most 30 a minute.
- The app can replace and close only its own notifications, and it receives the service's signals only for them.
- Of the service's methods, the app can call only the four standard ones (no do-not-disturb).

**CLAUDE_NOTIFICATIONS=portal** allows the Notification portal instead (libnotify with NOTIFY_FORCE_PORTAL), which the app's own notification code does not use; **off** allows neither.

A tray item may name a folder of icon files, which the desktop shell then reads. Claude's own tray icon does not use one (it sends the picture itself), so this matters only for an app that misbehaves. **CLAUDE_TRAY=0** leaves the app's own tray icon out; the sandbox manager's icon does not depend on it. Together with **CLAUDE_NOTIFICATIONS=off**, no path is left by which the desktop shell opens files the app names.

Links open in your normal browser through the sandbox manager's link service. It passes on web and mail links (http, https and mailto, the latter without parameters such as attach, which some mail clients use to attach local files) and claude:// links, at most 20 a minute. The app does not reach the OpenURI portal itself: the portal would also open local files and links of every other kind (steam://, vscode://, ...) with programs outside the sandbox, and it does so without asking whenever only one program handles that kind. Without the sandbox manager (**CLAUDE_MANAGER=0**), the app's links go to the portal directly.

The portals' host registry is not reachable either: through it, the app could present itself to the portals as any other installed program, with that program's name in notifications and its permissions. The portals identify the app by the program that started it, normally the Claude menu entry.

The portals ScreenCast, Screenshot, RemoteDesktop and Camera can be added to **CLAUDE_PORTALS**. They give access to the screen, to keyboard and mouse, or to the camera, so add them only for features you use.

# System call filter

bubblewrap applies a seccomp filter to the app and everything it starts (**CLAUDE_SECCOMP**). It refuses the kernel interfaces the app does not need, which are frequent targets of kernel exploits: network protocol families other than UNIX, IPv4, IPv6 and netlink (VSOCK only with Cowork); IPv4 and IPv6 protocols other than TCP, UDP, ICMP and MPTCP, and IPv4 and IPv6 socket types other than stream and datagram (no raw sockets); the socket options that lead to the legacy firewall tables (iptables, ip6tables, arptables, ebtables), IPVS, ipset and IPsec policies, which a user namespace created inside the sandbox would otherwise reach through an ordinary socket, and the options for kernel TLS (TCP_ULP) and UDP encapsulation; netlink other than routing information and device events, so firewall (nftables) and other netlink interfaces stay unreachable even from a user namespace created inside the sandbox; the kernel keyring; io_uring, bpf, perf events and userfaultfd; the new mount interface; reading the kernel log; inserting characters into a terminal (TIOCSTI, TIOCLINUX); and all 32-bit system calls. Namespaces stay available, because Chromium's own sandbox and a nested bubblewrap use them. In hardened mode, chrome-sandbox is not installed set-user-ID: it cannot work under the filter's no-new-privileges rule, and Chromium uses user namespaces instead.

# Devices and optional access

**Graphics**
:   _/dev/dri_ and NVIDIA devices are available (**CLAUDE_GPU**).

**Cowork**
:   _/dev/kvm_ and _/dev/vhost-vsock_ are available (**CLAUDE_COWORK**). Folders you share with Cowork must be inside a workspace. This hands the app the kernel's virtualization interface, which the system call filter does not narrow, and VSOCK sockets, which do not pass through the sandbox's network rules: the app can reach VSOCK services of this computer, if any run (agents of other virtual machines, for example). Set **CLAUDE_COWORK=0** if you do not use Cowork.

**Sound and microphone**
:   Through the audio broker of the sandbox manager: playback is on (**CLAUDE_SPEAKERS**), the microphone asks when used (**CLAUDE_MIC=ask**; **allow** or **deny** to decide permanently). Without the sandbox manager there is no sound: the sound server's own socket would let the app load sound server modules, which run outside the sandbox.

**SSH agent**
:   Off. **CLAUDE_SSH_AGENT=1** passes your agent in; only sensible with a hardware token that requires a touch for every use.

**System bus**
:   Off. **CLAUDE_SYSTEM_BUS=1** allows sleep inhibition and battery state (login1, UPower).

# Configuration

System defaults are in _/etc/claude-desktop/hardened.conf_; your settings are in _~/.config/claude-desktop/hardened.conf_. **Open my configuration** in the shield icon menu (or **claude-sandbox config**) completes your file with all settings, commented out with their defaults and explanations, above a section with your own settings. To change a setting, remove the # in front of it. Your existing lines are kept unchanged (a copy of the file as it was is saved once as _hardened.conf.orig_), **Always** answers are added at the end, and settings added by later package versions are added in the same commented form. Both files use bash syntax and must be owned by root or by you. The app never sees the configuration, so it cannot widen its own access. Changes apply at the next start: choose **Restart Claude** in the shield icon menu.

| Variable | Default | Meaning |
|---------------------------|------------------------|-------------------------|
| CLAUDE_WORKSPACES | ( ~/ClaudeWorkspace ) | Folders the app can see; append :ro for read-only |
| CLAUDE_NETWORK | internet | internet, lan, host or none |
| CLAUDE_LAN_ALLOW | ( ) | Local addresses or names allowed in internet mode: ADDRESS[/PREFIX][:PORT] or NAME[:PORT] |
| CLAUDE_FORWARD_PORTS | ( ) | Sandbox ports reachable from this computer as 127.0.0.1:PORT |
| CLAUDE_PORTALS | ( Settings OpenURI Notification Inhibit GlobalShortcuts ) | Desktop portals the app may use |
| CLAUDE_NOTIFICATIONS | filtered | Notifications: filtered (the desktop's notification service through a filter), portal (the Notification portal only) or off |
| CLAUDE_TRAY | 1 | The app's own tray icon |
| CLAUDE_ETC_ALLOW | (see the system file) | Entries of /etc that are visible |
| CLAUDE_ETC_EXTRA | ( ) | Additional /etc entries |
| CLAUDE_HOSTNAME | claude-sandbox-XXXXXX | Host name inside the sandbox; the computer's name in your Claude account |
| CLAUDE_HIDE_PATHS | ( /usr/local /usr/src ) | Directories hidden inside /usr |
| CLAUDE_EXTRA_RO_PATHS | ( ) | Additional host paths shared read-only, e.g. /opt/tool |
| CLAUDE_RO_HOME_PATHS | fonts, themes, git identity | Paths of your home shared read-only |
| CLAUDE_HOME_DIR | see Files | The app's private home directory |
| CLAUDE_MANAGER | 1 | Sandbox manager: tray icon, prompts, live grants |
| CLAUDE_MIC | ask | Microphone: ask, allow or deny |
| CLAUDE_SPEAKERS | 1 | Sound playback |
| CLAUDE_KEYRING | own | Keyring: own (the app's own entries in your keyring) or basic (no keyring) |
| CLAUDE_PROGRAMS | all | Programs: all, allow or deny |
| CLAUDE_PROGRAMS_PROFILE | basic | Base list for allow mode: basic, developer or none |
| CLAUDE_PROGRAMS_ALLOW, CLAUDE_PROGRAMS_DENY | ( ) | Additional allowed or blocked program names |
| CLAUDE_PROGRAMS_LIVE | 0 | Change program lists while Claude runs (experimental) |
| CLAUDE_COWORK | 1 | KVM and vsock devices for Cowork |
| CLAUDE_GPU | 1 | Graphics devices |
| CLAUDE_SSH_AGENT | 0 | Your SSH agent |
| CLAUDE_SYSTEM_BUS | 0 | login1 and UPower on the system bus |
| CLAUDE_REQUIRE_LANDLOCK | 0 | Refuse to start without Landlock scoping |
| CLAUDE_SECCOMP | 1 | System call filter (see System call filter) |
| CLAUDE_WAYLAND_CONTEXT | auto | The app's own Wayland socket with a security context: auto, require or off |
| CLAUDE_KEEP_TERMINAL | 0 | Started from a terminal: 1 leaves the terminal to the app instead of writing its messages to a log file |
| CLAUDE_NOTIFY_FIRST_START | 1 | Show a notification on the first start |
| CLAUDE_PASS_ENV | ( ) | Additional environment variables passed in, e.g. HTTPS_PROXY |
| CLAUDE_APP_ARGS, CLAUDE_BWRAP_ARGS | ( ) | Extra arguments for the app and for bubblewrap |

Example: a project folder, read-only specifications and a corporate proxy on the local network.

    CLAUDE_WORKSPACES=( "${HOME}/ClaudeWorkspace" "${HOME}/projects/website"
                        "${HOME}/Documents/specs:ro" )
    CLAUDE_LAN_ALLOW=( "10.20.0.5:3128" )
    CLAUDE_PASS_ENV=( HTTPS_PROXY HTTP_PROXY NO_PROXY )

# Sharing single files

**claude-desktop-share** _FILE_|_FOLDER_... copies files or folders into the _Inbox_ folder of the first writable workspace. The app gets a copy; the folder the original lives in stays invisible. Existing files of the same name are kept as _name.~1~_ and so on.

# Options

**\-\-network**=*MODE*
:   Network mode for this start: **internet**, **lan**, **host** or **none**. Refused while Claude is running.

**\-\-about-hardened**
:   Open this description in your web browser and exit.

All other arguments, such as claude:// links, are passed to the app.

# The claude-sandbox command

**claude-sandbox status** [**\-\-json**]
:   What Claude may access now: network mode, microphone, programs, workspaces, active grants and recently blocked attempts.

**claude-sandbox show**
:   Open the status window.

**claude-sandbox allow host** _NAME_|_ADDRESS_[:_PORT_] [**\-\-for** _DURATION_ | **\-\-until-quit** | **\-\-always**]
:   Allow a local server, by default for one hour. Durations such as 15m, 1h or 8h.

**claude-sandbox allow mic** [**\-\-for** _DURATION_ | **\-\-until-quit**]
:   Allow the microphone, by default for 15 minutes.

**claude-sandbox revoke** **mic**|**all**|_ID_|_NAME_|_ADDRESS_[:_PORT_]
:   Withdraw a permission at once; IDs are shown by **status**.

**claude-sandbox programs allow**|**block** _NAME_ [**\-\-always**]
:   Change the program list while Claude runs (live mode only).

**claude-sandbox restart**
:   Restart Claude, its sandbox and the sandbox manager; the configuration is read again.

**claude-sandbox config**
:   Complete your configuration with all settings and their defaults, print its path and open it.

**claude-sandbox about**
:   Open this description in your web browser.

# Known limitations

- File dialogs and drag and drop only reach the workspace folders.
- Permission prompts offer only **Review...** and **Deny**; access is granted in the sandbox manager's own windows.
- Prompts need a notification server with action buttons (KDE Plasma and GNOME have one); the tray icon needs a StatusNotifier host (KDE Plasma; on GNOME the AppIndicator extension). Without them, use **claude-sandbox status** and **allow**.
- The microphone grant covers microphones: recording what the computer plays (a monitor source) or a single stream of another program is refused, also while the microphone is allowed. Screen sharing and the camera go through desktop portals, which are off unless added to **CLAUDE_PORTALS**.
- Sound goes through the sandbox manager's audio broker. The app gets the list of audio devices; it does not get other programs' streams, events about them, or this computer's host name.
- Program lists limit the standard program directories only, see Programs.
- The keyring bridge needs a running Secret Service; the app may trigger the unlock prompt of your keyring.
- Files in Claude's home folder were written by the app. Treat them like downloads when you open the folder from the shield icon menu.
- The sandbox limits what the app can see, not what it does with it: anything inside the sandbox can be sent to the internet, including to Anthropic, which the app needs to work.
- Anything the app writes into a workspace, such as scripts, Makefiles or git hooks, runs without the sandbox when you execute it yourself. Review it first. A file that looks like a document can be a script or a launcher (a .desktop file shows the name and icon it chooses); Dolphin asks whether to open or execute such a file, so answer Open unless you checked it. Opening a folder also lets the file manager make previews, which decodes the files there outside the sandbox.
- Desktop control features (computer use) are unavailable by design.
- Clipboard on KDE Plasma: up to at least Plasma 6.7, KWin offers the clipboard manager interface to sandboxed clients as well, so the app can read and change the clipboard at any time, not only while its window has focus. KWin's development version withholds it. Until then, avoid copying secrets while Claude runs, or let your password manager clear the clipboard after a few seconds. wlroots compositors such as sway withhold it already.
- Hardware details under _/sys/devices_, such as the models of graphics cards, disks and input devices, remain readable for graphics support. USB devices are hidden.
- Notification text on KDE Plasma with **CLAUDE_NOTIFICATIONS=portal**: the KDE portal passes the text on unchanged, and an image tag in it makes the desktop shell decode a file the app wrote, without a click (KDE bug 530537). The default, **filtered**, shows such text as text.
- Kernel statistics: _/proc/stat_ stays readable, because many programs need it. Its interrupt line counts the interrupts of each device; with a built-in (PS/2) keyboard, one of these numbers typically moves with every key pressed. A program that watches it learns when keys are pressed, not which.
- The About entry is in the menu of the Claude icon, not in the app's own Help menu, because the app's code is not modified.
- The unconfined app can still be started deliberately as _/usr/lib/claude-desktop/claude-desktop.real_; every path the app itself uses or writes leads into the sandbox.
- The terminal launcher _ccd_, which some builds ship in _/usr/lib/claude-desktop/resources/bin_, is not linked to _/usr/bin_ in hardened mode: it would run outside the sandbox.
- The Claude in Chrome browser extension cannot pair with the app. Its helper is started by your browser, outside the sandbox, and offers its socket in your _/tmp_, which the sandbox does not share. This is intended: through it, the app would act in your real browser with your sign-ins.
- Extension files (.mcpb, .skill) opened from the file manager reach the app only when they are in a workspace; copy others in with **claude-desktop-share** first.
- GNOME search (USE=gnome): **Ask Claude** opens Claude in the sandbox, but Claude Code sessions are not listed. The search helper runs outside the sandbox and reads only the unconfined app's folder, never files the sandboxed app wrote.

# Recommended additional measures

**Hardware tokens**
:   Keep SSH and GPG keys on a hardware token such as a YubiKey or an OpenPGP card. A compromised program can then use a key only while you touch the token, and can never copy it.

**Canary file**
:   Place a canary token, for example an AWS key from canarytokens.org, at _~/.local/share/claude-desktop-hardened/home/.aws/credentials_. The app has no reason to use it, and any use triggers an alert. To log every read access as well, run as root: **auditctl -w** _FULL-PATH_ **-p r -k claude-canary**, and review with **ausearch -k claude-canary**.

**Application firewall**
:   OpenSnitch and similar tools show and limit where programs connect. They cannot block traffic to Anthropic, which the app needs, but they reveal connections to anywhere else, including those of commands run by Claude Code.

**Updates**
:   Updates in this overlay are added only after Anthropic's signature and checksums are verified. Because the interface is loaded from claude.ai at run time, the sandbox remains the actual protection.

# Troubleshooting

**"a Claude sandbox is running, but the app in it was not found"**
:   For 30 seconds a launcher held the sandbox lock while no app process was visible: Claude is still starting, or its sandbox has not ended. A second full sandbox is not started beside it. Try again in a moment, or end the sandbox with **claude-sandbox stop**.

**"... contains ..., where programs outside the sandbox keep their sockets"** or **"... is inside ..."**
:   A workspace or shared path would hand the app sockets of programs outside the sandbox (see Workspace folders). Share a folder inside it instead, for example _/tmp/project_ rather than _/tmp_.

**"not shared: ..." or the notification "a shared folder was left out"**
:   Claude's home folder has a link where a workspace or a read-only part of your home is mounted. The message names the link; look at it and remove it (it was created inside the sandbox), then restart Claude.

**"hardened mode needs a Wayland session"**
:   Log in to a Wayland session, or rebuild with USE=-hardened.

**"cannot load the network rules (nftables)"**
:   The kernel needs CONFIG_NF_TABLES, CONFIG_NF_TABLES_INET, CONFIG_NFT_REJECT and CONFIG_NFT_REJECT_INET. Until then, start with **\-\-network=none** or **\-\-network=host**.

**pasta fails to start**
:   The kernel needs CONFIG_TUN and network namespaces, and _/dev/net/tun_ must be accessible to your user (systemd's default).

**"no Wayland security context"**
:   The compositor does not support wp_security_context_v1, so it trusts the app like any other window. KDE Plasma 6 and wlroots compositors support it.

**"the sandbox manager did not start within 20 seconds"**
:   See **journalctl -t claude-sandbox**; with **CLAUDE_KEYRING=basic**, Claude starts without the keyring bridge.

**Where are the app's messages?**
:   Started from a terminal, the app does not get that terminal: it could read what you type there later and send control sequences to it. Its messages go to _~/.local/state/claude-desktop-hardened/app.log_; **CLAUDE_KEEP_TERMINAL=1** keeps them in the terminal.

**Sign-in is requested again**
:   Expected once after switching to hardened mode: the app uses its own home directory.

**Cowork reports missing virtualization**
:   Enable VT-x or AMD-V in the firmware, add your user to the kvm group and log in again, and load the vhost_vsock module.

**A file or folder is not visible**
:   Add the folder to **CLAUDE_WORKSPACES**, or copy the file in with **claude-desktop-share**.

**No tray icon or no buttons in notifications**
:   The desktop needs a StatusNotifier host and a notification server with actions. **claude-sandbox status** and **claude-sandbox allow** work everywhere.

**"live program control is not available here"**
:   The kernel or system does not allow the extra mount namespace. Set **CLAUDE_PROGRAMS_LIVE=0**; the lists then apply at start.

**"Claude keeps its sign-in without a keyring"**
:   No Secret Service was found; see Keyring.

**Claude does not come back after Restart Claude**
:   The launcher's messages from the restart are in _~/.local/state/claude-desktop-hardened/restart.log_. If the app asked whether to quit and you cancelled, the restart is dropped after five minutes.

**Messages are logged to the journal**
:   **journalctl -t claude-desktop** shows why the launcher refused to start; **journalctl -t claude-sandbox** shows every permission decision.

# Files

_/usr/bin/claude-desktop_
:   The hardened launcher.

_/usr/lib/claude-desktop/claude-desktop.real_
:   The official, unmodified app, mounted as _/usr/lib/claude-desktop/claude-desktop_ inside the sandbox.

_/usr/lib/claude-desktop/claude-desktop_
:   Outside the sandbox: leads to the launcher.

_/etc/claude-desktop/hardened.conf_
:   System configuration.

_~/.config/claude-desktop/hardened.conf_
:   Your configuration; never visible inside the sandbox.

_~/.local/share/claude-desktop-hardened/home_
:   The app's private home directory.

_~/.local/state/claude-desktop-hardened_
:   Launcher state: the app's machine ID and host name, the first-start marker, the app's messages when started from a terminal and the log of the last restart.

_/usr/bin/claude-sandbox_
:   The sandbox manager (tray icon, prompts, audio broker, keyring bridge) and its command line.

_/usr/libexec/claude-desktop/_
:   Helpers: landlock-scope, sandbox-init (first process inside the sandbox; keeps it open while the app restarts itself), seccomp-filter (writes the system call filter), wayland-context (the app's own Wayland socket), netns-init (firewall rules and network agent), mount-helper (live program lists), dbus-filter (the filter for notifications) and the xdg-open replacement used inside the sandbox.

_/usr/share/claude-desktop/hardened.html_
:   This description as a web page.

# Kernel requirements

CONFIG_USER_NS, CONFIG_PID_NS, CONFIG_NET_NS, CONFIG_UTS_NS and CONFIG_IPC_NS for the namespaces; CONFIG_TUN for pasta; CONFIG_NF_TABLES, CONFIG_NF_TABLES_INET, CONFIG_NFT_REJECT and CONFIG_NFT_REJECT_INET for the network rules; CONFIG_SECURITY_LANDLOCK with "landlock" in CONFIG_LSM or in the lsm= boot parameter for IPC scoping (Linux 6.12 or newer); CONFIG_KVM and CONFIG_VHOST_VSOCK for Cowork.

# See also

**bwrap**(1), **pasta**(1), **nft**(8), **xdg-dbus-proxy**(1), **landlock**(7), **seccomp**(2)
