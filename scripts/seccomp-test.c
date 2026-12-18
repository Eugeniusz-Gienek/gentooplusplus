/*
 * Test harness for seccomp-filter: loads the filter from a file the same way
 * bubblewrap does (raw struct sock_filter array, PR_SET_NO_NEW_PRIVS, then
 * SECCOMP_SET_MODE_FILTER) and reports what each probe returns.
 *
 * Usage: seccomp-test FILTER.bpf [COMMAND [ARGS...]]
 *   Without COMMAND the built-in probes run. With COMMAND, it is executed
 *   under the filter (to check that ordinary programs still work).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/filter.h>
#include <linux/netlink.h>
#include <linux/seccomp.h>
#include <netinet/in.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

static const char *res(long r)
{
	static char buf[64];
	if (r >= 0)
		snprintf(buf, sizeof(buf), "allowed");
	else
		snprintf(buf, sizeof(buf), "refused: %s", strerrorname_np(errno));
	return buf;
}

static void probe_socket(const char *name, int family, int type, int proto)
{
	int fd = socket(family, type, proto);
	printf("  socket(%-28s %s\n", name, res(fd));
	if (fd >= 0)
		close(fd);
}

/* A socket option on a fresh socket: the result shows whether the call reached
 * the kernel code behind the option (any result but EPERM does). */
static void probe_sockopt(const char *name, int type, int level, int optname, const void *val, socklen_t len, int set)
{
	int fd = socket(AF_INET, type, 0);
	if (fd < 0) {
		printf("  %-38s no socket\n", name);
		return;
	}
	char buf[256] = { 0 };
	socklen_t blen = sizeof(buf);
	long r = set ? setsockopt(fd, level, optname, val, len) : getsockopt(fd, level, optname, buf, &blen);
	if (r >= 0)
		printf("  %-38s passed the filter (accepted)\n", name);
	else if (errno == EPERM)
		printf("  %-38s refused: EPERM\n", name);
	else
		printf("  %-38s passed the filter (%s)\n", name, strerrorname_np(errno));
	close(fd);
}

/* int 0x80 from a 64-bit process uses the i386 system call table. */
static long int80_getpid(void)
{
	long ret;
	__asm__ volatile("int $0x80" : "=a"(ret) : "a"(20L) : "memory");
	return ret;
}

int main(int argc, char **argv)
{
	if (argc < 2) {
		fprintf(stderr, "usage: %s FILTER.bpf [COMMAND...]\n", argv[0]);
		return 2;
	}
	int fd = open(argv[1], O_RDONLY);
	struct stat st;
	if (fd < 0 || fstat(fd, &st) != 0 || st.st_size == 0 || st.st_size % sizeof(struct sock_filter)) {
		fprintf(stderr, "cannot use %s as a filter\n", argv[1]);
		return 1;
	}
	struct sock_filter *insns = malloc((size_t)st.st_size);
	if (read(fd, insns, (size_t)st.st_size) != st.st_size)
		return 1;
	close(fd);
	struct sock_fprog fprog = { .len = (unsigned short)(st.st_size / sizeof(struct sock_filter)), .filter = insns };
	printf("filter: %u instructions\n", fprog.len);
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 || syscall(__NR_seccomp, SECCOMP_SET_MODE_FILTER, 0, &fprog) != 0) {
		perror("installing the filter");
		return 1;
	}

	if (argc > 2) {
		execvp(argv[2], argv + 2);
		perror(argv[2]);
		return 127;
	}

	printf("address families:\n");
	probe_socket("AF_UNIX, SOCK_STREAM)", AF_UNIX, SOCK_STREAM, 0);
	probe_socket("AF_INET, SOCK_STREAM)", AF_INET, SOCK_STREAM, 0);
	probe_socket("AF_INET6, SOCK_DGRAM)", AF_INET6, SOCK_DGRAM, 0);
	probe_socket("AF_INET, STREAM|NONBLOCK|CLOEXEC)", AF_INET, SOCK_STREAM | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
	probe_socket("AF_INET, SOCK_DGRAM, ICMP)", AF_INET, SOCK_DGRAM, IPPROTO_ICMP);
	probe_socket("AF_INET, SOCK_STREAM, MPTCP)", AF_INET, SOCK_STREAM, 262);
	probe_socket("AF_INET, SOCK_SEQPACKET, 0)", AF_INET, SOCK_SEQPACKET, 0);
	probe_socket("AF_INET, SOCK_STREAM, SCTP)", AF_INET, SOCK_STREAM, 132);
	probe_socket("AF_INET6, SOCK_DCCP, 0)", AF_INET6, 6, 0);
	probe_socket("AF_INET, SOCK_RAW, UDP)", AF_INET, SOCK_RAW, IPPROTO_UDP);
	probe_socket("AF_INET, SOCK_DGRAM, UDPLITE)", AF_INET, SOCK_DGRAM, 136);

	/* Socket options. Without capabilities the kernel itself answers EPERM
	 * for the firewall tables: run this part as root of a user namespace
	 * (unshare -Urn) to see the difference the filter makes. */
	int one = 1;
	char tables[128] = { 0 };
	probe_sockopt("setsockopt TCP_NODELAY", SOCK_STREAM, IPPROTO_TCP, 1, &one, sizeof(one), 1);
	probe_sockopt("setsockopt TCP_CONGESTION cubic", SOCK_STREAM, IPPROTO_TCP, 13, "cubic", 5, 1);
	probe_sockopt("setsockopt IP_TOS", SOCK_DGRAM, IPPROTO_IP, 1, &one, sizeof(one), 1);
	probe_sockopt("setsockopt IP_RECVERR", SOCK_DGRAM, IPPROTO_IP, 11, &one, sizeof(one), 1);
	probe_sockopt("setsockopt IP_MTU_DISCOVER", SOCK_DGRAM, IPPROTO_IP, 10, &one, sizeof(one), 1);
	probe_sockopt("setsockopt SO_REUSEADDR", SOCK_STREAM, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one), 1);
	probe_sockopt("getsockopt SO_ERROR", SOCK_STREAM, SOL_SOCKET, SO_ERROR, NULL, 0, 0);
	probe_sockopt("setsockopt TCP_ULP tls", SOCK_STREAM, IPPROTO_TCP, 31, "tls", 4, 1);
	probe_sockopt("setsockopt UDP_ENCAP", SOCK_DGRAM, IPPROTO_UDP, 100, &one, sizeof(one), 1);
	probe_sockopt("setsockopt IP_XFRM_POLICY", SOCK_DGRAM, IPPROTO_IP, 17, tables, sizeof(tables), 1);
	probe_sockopt("setsockopt IPT_SO_SET_REPLACE", SOCK_DGRAM, IPPROTO_IP, 64, tables, sizeof(tables), 1);
	probe_sockopt("getsockopt IPT_SO_GET_INFO", SOCK_DGRAM, IPPROTO_IP, 64, NULL, 0, 0);
	probe_sockopt("setsockopt ARPT_SO_SET_REPLACE", SOCK_DGRAM, IPPROTO_IP, 96, tables, sizeof(tables), 1);
	probe_sockopt("setsockopt EBT_SO_SET_ENTRIES", SOCK_DGRAM, IPPROTO_IP, 128, tables, sizeof(tables), 1);
	probe_sockopt("getsockopt SO_IP_SET", SOCK_DGRAM, IPPROTO_IP, 83, NULL, 0, 0);
	probe_sockopt("setsockopt IP_VS_SO_SET_ADD", SOCK_DGRAM, IPPROTO_IP, 1154, tables, sizeof(tables), 1);
	probe_socket("AF_NETLINK, NETLINK_ROUTE)", AF_NETLINK, SOCK_RAW, NETLINK_ROUTE);
	probe_socket("AF_NETLINK, KOBJECT_UEVENT)", AF_NETLINK, SOCK_RAW, NETLINK_KOBJECT_UEVENT);
	probe_socket("AF_NETLINK, NETFILTER)", AF_NETLINK, SOCK_RAW, NETLINK_NETFILTER);
	probe_socket("AF_NETLINK, GENERIC)", AF_NETLINK, SOCK_RAW, NETLINK_GENERIC);
	probe_socket("AF_NETLINK, XFRM)", AF_NETLINK, SOCK_RAW, NETLINK_XFRM);
	probe_socket("AF_ALG, SOCK_SEQPACKET)", AF_ALG, SOCK_SEQPACKET, 0);
	probe_socket("AF_PACKET, SOCK_RAW)", AF_PACKET, SOCK_RAW, 0);
	probe_socket("AF_VSOCK, SOCK_STREAM)", AF_VSOCK, SOCK_STREAM, 0);
	probe_socket("AF_BLUETOOTH, SOCK_RAW)", AF_BLUETOOTH, SOCK_RAW, 0);
	probe_socket("AF_TIPC, SOCK_RDM)", AF_TIPC, SOCK_RDM, 0);
	/* High bits set in the 64-bit register: the kernel still sees AF_ALG. */
	errno = 0;
	long r = syscall(__NR_socket, 0x100000000L | AF_ALG, SOCK_SEQPACKET, 0);
	printf("  socket(%-28s %s\n", "AF_ALG | 1<<32, ...)", res(r));

	int sv[2];
	printf("other calls:\n");
	printf("  %-36s %s\n", "socketpair(AF_UNIX)", res(socketpair(AF_UNIX, SOCK_STREAM, 0, sv)));
	printf("  %-36s %s\n", "keyctl(KEYCTL_GET_KEYRING_ID)", res(syscall(__NR_keyctl, 0, -3, 0)));
	printf("  %-36s %s\n", "add_key", res(syscall(__NR_add_key, "user", "x", "y", 1, -3)));
	printf("  %-36s %s\n", "io_uring_setup", res(syscall(__NR_io_uring_setup, 4, NULL)));
	printf("  %-36s %s\n", "bpf", res(syscall(__NR_bpf, 0, NULL, 0)));
	printf("  %-36s %s\n", "perf_event_open", res(syscall(__NR_perf_event_open, NULL, 0, -1, -1, 0)));
	printf("  %-36s %s\n", "userfaultfd", res(syscall(__NR_userfaultfd, 0)));
	printf("  %-36s %s\n", "fsopen", res(syscall(__NR_fsopen, "tmpfs", 0)));
	printf("  %-36s %s\n", "open_tree", res(syscall(__NR_open_tree, AT_FDCWD, "/", 0)));
	printf("  %-36s %s\n", "ioctl(0, TIOCSTI)", res(ioctl(0, TIOCSTI, "x")));
	printf("  %-36s %s\n", "ioctl(0, TIOCSTI | 1<<32)", res(syscall(__NR_ioctl, 0, 0x100000000UL | TIOCSTI, "x")));
	struct winsize ws;
	printf("  %-36s %s\n", "ioctl(1, TIOCGWINSZ) (harmless)", ioctl(1, TIOCGWINSZ, &ws) == 0 || errno == ENOTTY ? "allowed" : res(-1));
	printf("  %-36s %s\n", "getpid", res(getpid()));

	/* What Chromium's sandbox and a nested bubblewrap need must still work. */
	fflush(stdout);
	pid_t pid = fork();
	if (pid == 0) {
		int ok = unshare(CLONE_NEWUSER | CLONE_NEWNS | CLONE_NEWPID | CLONE_NEWNET) == 0;
		printf("  %-36s %s\n", "unshare(user|mount|pid|net)", ok ? "allowed" : res(-1));
		if (ok) {
			int nl = socket(AF_NETLINK, SOCK_RAW, NETLINK_NETFILTER);
			printf("  %-36s %s\n", "  then socket(NETLINK_NETFILTER)", res(nl));
		}
		fflush(stdout);
		_exit(0);
	}
	waitpid(pid, NULL, 0);

	printf("other system call ABIs:\n");
	fflush(stdout);
	pid = fork();
	if (pid == 0) {
		long v = int80_getpid();
		if (v < 0)
			printf("  %-36s refused: %s\n", "int 0x80 getpid (i386 table)", strerrorname_np((int)-v));
		else
			printf("  %-36s allowed (returned %ld)\n", "int 0x80 getpid (i386 table)", v);
		errno = 0;
		v = syscall(0x40000000 + 39); /* x32 getpid */
		printf("  %-36s %s\n", "x32 getpid", res(v));
		fflush(stdout);
		_exit(0);
	}
	int status;
	waitpid(pid, &status, 0);
	if (WIFSIGNALED(status))
		printf("  (probe process ended with signal %d: no 32-bit emulation in this kernel)\n", WTERMSIG(status));
	return 0;
}
