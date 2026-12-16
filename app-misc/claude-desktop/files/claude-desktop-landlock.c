/*
 * landlock-scope - apply Landlock IPC scoping, then run a command.
 * Part of app-misc/claude-desktop[hardened] (gentooplusplus overlay).
 *
 * With Landlock ABI 6 (Linux 6.12+) the command and everything it starts
 * can no longer connect to abstract UNIX sockets created outside, such as
 * the Xwayland or an abstract D-Bus socket, nor send signals to processes
 * outside. Filesystem access is left to bubblewrap.
 *
 * Usage: landlock-scope [--require] [--] COMMAND [ARGS...]
 *   --require  fail instead of warning when scoping is unavailable
 *
 * Distributed under the terms of the GNU General Public License v2
 */
#define _GNU_SOURCE
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef __NR_landlock_create_ruleset
#define __NR_landlock_create_ruleset 444
#endif
#ifndef __NR_landlock_restrict_self
#define __NR_landlock_restrict_self 446
#endif

#define LL_CREATE_RULESET_VERSION (1U << 0)
#define LL_SCOPE_ABSTRACT_UNIX_SOCKET (1ULL << 0)
#define LL_SCOPE_SIGNAL (1ULL << 1)

/* struct landlock_ruleset_attr as of ABI 6 */
struct ll_ruleset_attr {
	uint64_t handled_access_fs;
	uint64_t handled_access_net;
	uint64_t scoped;
};

static int apply_scope(void)
{
	long abi = syscall(__NR_landlock_create_ruleset, NULL, 0, LL_CREATE_RULESET_VERSION);
	if (abi < 0) {
		fprintf(stderr, "claude-desktop: Landlock is not available (%s)\n", strerror(errno));
		return -1;
	}
	if (abi < 6) {
		fprintf(stderr, "claude-desktop: Landlock ABI %ld has no IPC scoping (needs Linux 6.12+)\n", abi);
		return -1;
	}

	struct ll_ruleset_attr attr = {
		.scoped = LL_SCOPE_ABSTRACT_UNIX_SOCKET | LL_SCOPE_SIGNAL,
	};
	int fd = (int)syscall(__NR_landlock_create_ruleset, &attr, sizeof(attr), 0);
	if (fd < 0) {
		fprintf(stderr, "claude-desktop: landlock_create_ruleset: %s\n", strerror(errno));
		return -1;
	}
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 ||
	    syscall(__NR_landlock_restrict_self, fd, 0) != 0) {
		fprintf(stderr, "claude-desktop: landlock_restrict_self: %s\n", strerror(errno));
		close(fd);
		return -1;
	}
	close(fd);
	return 0;
}

int main(int argc, char **argv)
{
	int require = 0, i = 1;

	if (i < argc && strcmp(argv[i], "--require") == 0) {
		require = 1;
		i++;
	}
	if (i < argc && strcmp(argv[i], "--") == 0)
		i++;
	if (i >= argc) {
		fprintf(stderr, "usage: %s [--require] [--] COMMAND [ARGS...]\n", argv[0]);
		return 2;
	}

	if (apply_scope() != 0) {
		if (require)
			return 1;
		fprintf(stderr, "claude-desktop: continuing without Landlock scoping: abstract "
		        "UNIX sockets outside the sandbox stay reachable\n");
	}

	execvp(argv[i], &argv[i]);
	fprintf(stderr, "claude-desktop: cannot run %s: %s\n", argv[i], strerror(errno));
	return 127;
}
