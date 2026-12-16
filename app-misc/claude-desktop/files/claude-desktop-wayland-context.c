/*
 * wayland-context - a Wayland socket of its own for the Claude Desktop sandbox.
 * Part of app-misc/claude-desktop[hardened] (gentooplusplus overlay).
 *
 * Asks the compositor (wp_security_context_v1) to listen on a new socket and
 * to treat every client that connects there as sandboxed. The launcher mounts
 * that socket in the sandbox in place of the compositor's own. Compositors
 * hide their privileged interfaces from such clients: screen capture, input
 * injection, clipboard managers, window lists, screen lockers (KWin, and
 * wlroots compositors such as sway). On the compositor's own socket every
 * client is trusted with them.
 *
 * The compositor listens until this helper ends. The helper ends when the
 * launcher closes the other end of --fd (as with xdg-dbus-proxy), which is
 * when the launcher itself ends.
 *
 * Usage: wayland-context --fd=N COMPOSITOR-SOCKET NEW-SOCKET APP-ID INSTANCE-ID
 *   Writes "y" to N when the new socket is ready, "n" when the compositor
 *   has no security context support (exit status 3).
 *
 * Build: wayland-scanner client-header and private-code from
 *   wayland-protocols/staging/security-context/security-context-v1.xml,
 *   link with wayland-client (see src_compile in the ebuild).
 *
 * Distributed under the terms of the GNU General Public License v2
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>
#include <wayland-client.h>

#include "security-context-v1-client-protocol.h"

#define ENGINE "org.gentooplusplus.claude-desktop"

static struct wp_security_context_manager_v1 *manager;

static void on_global(void *data, struct wl_registry *registry, uint32_t name,
		      const char *interface, uint32_t version)
{
	(void)data;
	(void)version;
	if (strcmp(interface, wp_security_context_manager_v1_interface.name) == 0)
		manager = wl_registry_bind(registry, name, &wp_security_context_manager_v1_interface, 1);
}

static void on_global_remove(void *data, struct wl_registry *registry, uint32_t name)
{
	(void)data;
	(void)registry;
	(void)name;
}

static const struct wl_registry_listener registry_listener = {
	.global = on_global,
	.global_remove = on_global_remove,
};

static int fail(const char *what)
{
	fprintf(stderr, "claude-desktop: wayland-context: %s: %s\n", what, strerror(errno));
	return 1;
}

static int unix_socket(const char *path, struct sockaddr_un *addr)
{
	if (strlen(path) >= sizeof(addr->sun_path)) {
		errno = ENAMETOOLONG;
		return -1;
	}
	memset(addr, 0, sizeof(*addr));
	addr->sun_family = AF_UNIX;
	strcpy(addr->sun_path, path);
	return socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
}

int main(int argc, char **argv)
{
	int ready_fd = -1;

	if (argc != 6 || sscanf(argv[1], "--fd=%d", &ready_fd) != 1 || ready_fd < 0) {
		fprintf(stderr, "usage: %s --fd=N COMPOSITOR-SOCKET NEW-SOCKET APP-ID INSTANCE-ID\n", argv[0]);
		return 2;
	}
	const char *compositor = argv[2], *path = argv[3], *app_id = argv[4], *instance = argv[5];
	signal(SIGPIPE, SIG_IGN);

	/* Connect to exactly this socket (wl_display_connect would prefer WAYLAND_SOCKET). */
	struct sockaddr_un addr;
	int fd = unix_socket(compositor, &addr);
	if (fd < 0 || connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0)
		return fail(compositor);
	struct wl_display *display = wl_display_connect_to_fd(fd);
	if (!display)
		return fail("wl_display_connect_to_fd");

	struct wl_registry *registry = wl_display_get_registry(display);
	wl_registry_add_listener(registry, &registry_listener, NULL);
	if (wl_display_roundtrip(display) < 0)
		return fail("reading the compositor's interfaces");
	if (!manager) {
		/* Also the case when the launcher itself runs inside a security context. */
		if (write(ready_fd, "n", 1) != 1)
			return fail("--fd");
		return 3;
	}

	unlink(path);
	int listen_fd = unix_socket(path, &addr);
	if (listen_fd < 0)
		return fail(path);
	mode_t old = umask(0177);
	int rc = bind(listen_fd, (struct sockaddr *)&addr, sizeof(addr));
	umask(old);
	if (rc != 0 || listen(listen_fd, 16) != 0)
		return fail(path);

	/* The compositor stops listening when the other end of this pipe closes,
	 * that is, when this helper ends. */
	int closing[2];
	if (pipe2(closing, O_CLOEXEC) != 0)
		return fail("pipe");

	struct wp_security_context_v1 *context =
		wp_security_context_manager_v1_create_listener(manager, listen_fd, closing[1]);
	wp_security_context_v1_set_sandbox_engine(context, ENGINE);
	wp_security_context_v1_set_app_id(context, app_id);
	wp_security_context_v1_set_instance_id(context, instance);
	wp_security_context_v1_commit(context);
	wp_security_context_v1_destroy(context);
	/* A protocol error (invalid metadata, nested context) shows up here. */
	if (wl_display_roundtrip(display) < 0) {
		unlink(path);
		return fail("creating the security context");
	}
	/* The compositor has its own copies now; the context outlives this connection. */
	close(listen_fd);
	close(closing[1]);
	wl_display_disconnect(display);

	if (write(ready_fd, "y", 1) != 1) {
		unlink(path);
		return fail("--fd");
	}

	/* Wait until the launcher goes away. */
	struct pollfd watch = { .fd = ready_fd, .events = 0 };
	for (;;) {
		int n = poll(&watch, 1, -1);
		if (n < 0 && errno == EINTR)
			continue;
		if (n < 0 || (watch.revents & (POLLERR | POLLHUP | POLLNVAL)))
			break;
	}
	unlink(path);
	return 0;
}
