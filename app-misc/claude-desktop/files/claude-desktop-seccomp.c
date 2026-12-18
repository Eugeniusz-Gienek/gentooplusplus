/*
 * seccomp-filter - write the seccomp filter of the Claude Desktop sandbox.
 * Proposed addition to app-misc/claude-desktop[hardened] (gentooplusplus overlay).
 *
 * Writes a classic BPF program to standard output, in the form bubblewrap
 * reads with --seccomp FD. The filter is a short deny list: everything the
 * app, Claude Code and Cowork use stays allowed, including the namespaces
 * Chromium and a nested bubblewrap create. Refused:
 *
 *  - every system call ABI except x86_64 (int 0x80 and x32 would otherwise
 *    reach the kernel without passing the checks below)
 *  - socket(): address families other than UNIX, INET, INET6 and NETLINK
 *    (AF_VSOCK only with --vsock, for Cowork); this covers AF_ALG, AF_PACKET,
 *    AF_BLUETOOTH and the rarely used protocol modules the kernel loads on
 *    demand. INET and INET6 only as stream or datagram sockets with TCP,
 *    UDP, ICMP and MPTCP (no SCTP, DCCP, L2TP, UDP-Lite and similar modules,
 *    and no raw sockets). AF_NETLINK only for routing
 *    information and device events, so nftables, xfrm and generic netlink
 *    are unreachable even from a user namespace created inside the sandbox
 *  - socketpair(): AF_UNIX only (it loads protocol modules as socket() does)
 *  - setsockopt() and getsockopt(): the options that lead to kernel code the
 *    app does not need and that a user namespace created inside the sandbox
 *    would otherwise reach through an ordinary TCP or UDP socket: the legacy
 *    firewall tables (iptables, ip6tables, arptables, ebtables), IPVS and
 *    ipset (level IP, options 64 and above; level IPv6, options 64, 65, 68
 *    and 69), IPsec policies (IP 16 and 17, IPv6 34 and 35), kernel TLS and
 *    other upper layer protocols on TCP (TCP_ULP), and UDP encapsulation
 *    (UDP_ENCAP)
 *  - syslog(2): reading the kernel log
 *  - the kernel keyring (the session keyring is inherited from the caller)
 *  - io_uring, bpf, perf_event_open, userfaultfd
 *  - the new mount API (as Flatpak does); mount(2) stays for bubblewrap
 *  - ioctl TIOCSTI and TIOCLINUX
 *
 * Usage: seccomp-filter [--vsock] >FILE
 *
 * Distributed under the terms of the GNU General Public License v2
 */
#define _GNU_SOURCE
#include <errno.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <netinet/in.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#ifndef __x86_64__
#error "this filter is written for x86_64 only (the package is amd64 only)"
#endif

#ifndef AF_VSOCK
#define AF_VSOCK 40
#endif
#define IPPROTO_MPTCP_ 262
#define SOCK_TYPE_MASK_ 0xf
/* socket options, by level (values from the kernel headers) */
#define SO_IP_IPSEC_POLICY_ 16
#define SO_IP_XFRM_POLICY_ 17
#define SO_NETFILTER_BASE_ 64
#define SO_IPV6_IPSEC_POLICY_ 34
#define SO_IPV6_XFRM_POLICY_ 35
#define SO_TCP_ULP_ 31
#define SO_UDP_ENCAP_ 100
#define NETLINK_ROUTE_ 0
#define NETLINK_KOBJECT_UEVENT_ 15
#define X32_SYSCALL_BIT 0x40000000U

#define OFF_NR offsetof(struct seccomp_data, nr)
#define OFF_ARCH offsetof(struct seccomp_data, arch)
/* low 32 bits of argument N (little endian) */
#define OFF_ARG(n) (offsetof(struct seccomp_data, args) + 8 * (n))

#define ERRNO(e) (SECCOMP_RET_ERRNO | ((e) & SECCOMP_RET_DATA))

#define MAX_INSNS 128
#define MAX_LABELS 32

/* Jump targets are labels, resolved in emit(). */
enum { L_NEXT = -1 };
struct insn {
	struct sock_filter f;
	int jt, jf; /* label numbers, or L_NEXT */
};

static struct insn prog[MAX_INSNS];
static int n_insns;
static int label_pos[MAX_LABELS];

static void add(uint16_t code, uint32_t k, int jt, int jf)
{
	if (n_insns >= MAX_INSNS) {
		fprintf(stderr, "seccomp-filter: program too long\n");
		_exit(1);
	}
	prog[n_insns].f = (struct sock_filter){ .code = code, .k = k };
	prog[n_insns].jt = jt;
	prog[n_insns].jf = jf;
	n_insns++;
}

static void load(uint32_t off) { add(BPF_LD | BPF_W | BPF_ABS, off, L_NEXT, L_NEXT); }
static void ret(uint32_t value) { add(BPF_RET | BPF_K, value, L_NEXT, L_NEXT); }
static void jeq(uint32_t k, int jt, int jf) { add(BPF_JMP | BPF_JEQ | BPF_K, k, jt, jf); }
static void jge(uint32_t k, int jt, int jf) { add(BPF_JMP | BPF_JGE | BPF_K, k, jt, jf); }
static void and_k(uint32_t k) { add(BPF_ALU | BPF_AND | BPF_K, k, L_NEXT, L_NEXT); }
static void label(int l) { label_pos[l] = n_insns; }

static int resolve(int at, int target)
{
	if (target == L_NEXT)
		return 0;
	int off = label_pos[target] - (at + 1);
	if (off < 0 || off > 255) {
		fprintf(stderr, "seccomp-filter: jump out of range\n");
		_exit(1);
	}
	return off;
}

enum { L_ALLOW, L_ENOSYS, L_EPERM, L_EAFNOSUPPORT, L_EPROTONOSUPPORT, L_ESOCKTNOSUPPORT, L_SOCKET,
       L_INET, L_INET_PROTO, L_NETLINK, L_SOCKETPAIR, L_IOCTL, L_SOCKOPT, L_SO_IP, L_SO_IP6, L_SO_TCP,
       L_SO_UDP };

int main(int argc, char **argv)
{
	int vsock = 0;

	for (int i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--vsock") == 0) {
			vsock = 1;
		} else {
			fprintf(stderr, "usage: %s [--vsock] >FILE\n", argv[0]);
			return 2;
		}
	}
	if (isatty(STDOUT_FILENO)) {
		fprintf(stderr, "seccomp-filter: refusing to write a binary filter to a terminal\n");
		return 2;
	}

	static const uint32_t enosys[] = {
		__NR_add_key, __NR_keyctl, __NR_request_key,
		__NR_io_uring_setup, __NR_io_uring_enter, __NR_io_uring_register,
		__NR_open_tree, __NR_move_mount, __NR_fsopen, __NR_fsconfig,
		__NR_fsmount, __NR_fspick, __NR_mount_setattr,
	};
	static const uint32_t eperm[] = {
		__NR_bpf, __NR_perf_event_open, __NR_userfaultfd, __NR_syslog,
	};

	/* Only the x86_64 ABI: the numbers below mean something else elsewhere. */
	load(OFF_ARCH);
	jeq(AUDIT_ARCH_X86_64, L_NEXT, L_ENOSYS);
	load(OFF_NR);
	jge(X32_SYSCALL_BIT, L_ENOSYS, L_NEXT);

	jeq(__NR_socket, L_SOCKET, L_NEXT);
	jeq(__NR_socketpair, L_SOCKETPAIR, L_NEXT);
	jeq(__NR_ioctl, L_IOCTL, L_NEXT);
	jeq(__NR_setsockopt, L_SOCKOPT, L_NEXT);
	jeq(__NR_getsockopt, L_SOCKOPT, L_NEXT);
	for (size_t i = 0; i < sizeof(enosys) / sizeof(enosys[0]); i++)
		jeq(enosys[i], L_ENOSYS, L_NEXT);
	for (size_t i = 0; i < sizeof(eperm) / sizeof(eperm[0]); i++)
		jeq(eperm[i], L_EPERM, L_NEXT);

	/* Everything else is allowed. (Jumps only go forward: L_ALLOW is below.) */
	ret(SECCOMP_RET_ALLOW);

	/* socket(family, type, protocol): the kernel uses the low 32 bits. */
	label(L_SOCKET);
	load(OFF_ARG(0));
	jeq(AF_UNIX, L_ALLOW, L_NEXT);
	jeq(AF_INET, L_INET, L_NEXT);
	jeq(AF_INET6, L_INET, L_NEXT);
	if (vsock)
		jeq(AF_VSOCK, L_ALLOW, L_NEXT);
	jeq(AF_NETLINK, L_NETLINK, L_EAFNOSUPPORT);

	/*
	 * INET/INET6 type: stream and datagram only (the flags SOCK_NONBLOCK and
	 * SOCK_CLOEXEC are above the mask). With protocol 0 the type chooses the
	 * protocol: SOCK_SEQPACKET would be SCTP and SOCK_DCCP would be DCCP,
	 * both loaded on demand. Raw sockets are not needed either.
	 */
	label(L_INET);
	load(OFF_ARG(1));
	and_k(SOCK_TYPE_MASK_);
	jeq(SOCK_STREAM, L_INET_PROTO, L_NEXT);
	jeq(SOCK_DGRAM, L_INET_PROTO, L_ESOCKTNOSUPPORT);

	/* INET/INET6 protocol: 0 (default), ICMP, TCP, UDP, ICMPv6, MPTCP. */
	label(L_INET_PROTO);
	load(OFF_ARG(2));
	jeq(0, L_ALLOW, L_NEXT);
	jeq(IPPROTO_ICMP, L_ALLOW, L_NEXT);
	jeq(IPPROTO_TCP, L_ALLOW, L_NEXT);
	jeq(IPPROTO_UDP, L_ALLOW, L_NEXT);
	jeq(IPPROTO_ICMPV6, L_ALLOW, L_NEXT);
	jeq(IPPROTO_MPTCP_, L_ALLOW, L_EPROTONOSUPPORT);

	label(L_NETLINK);
	load(OFF_ARG(2));
	jeq(NETLINK_ROUTE_, L_ALLOW, L_NEXT);
	jeq(NETLINK_KOBJECT_UEVENT_, L_ALLOW, L_EPROTONOSUPPORT);

	/* socketpair(family, ...): only UNIX makes sense, and others load modules. */
	label(L_SOCKETPAIR);
	load(OFF_ARG(0));
	jeq(AF_UNIX, L_ALLOW, L_EAFNOSUPPORT);

	/* ioctl(fd, request, ...): request is an unsigned int in the kernel. */
	label(L_IOCTL);
	load(OFF_ARG(1));
	jeq(TIOCSTI, L_EPERM, L_NEXT);
	jeq(TIOCLINUX, L_EPERM, L_ALLOW);

	/*
	 * setsockopt/getsockopt(fd, level, optname, ...). Inside a user and
	 * network namespace of its own the app holds CAP_NET_ADMIN, and these
	 * options then reach the legacy firewall tables, IPVS, ipset and IPsec
	 * policies through any IPv4 or IPv6 socket. TCP_ULP and UDP_ENCAP need no
	 * capability at all; TCP_ULP loads the kernel TLS module on demand.
	 */
	label(L_SOCKOPT);
	load(OFF_ARG(1));
	jeq(IPPROTO_IP, L_SO_IP, L_NEXT);
	jeq(IPPROTO_IPV6, L_SO_IP6, L_NEXT);
	jeq(IPPROTO_TCP, L_SO_TCP, L_NEXT);
	jeq(IPPROTO_UDP, L_SO_UDP, L_ALLOW);

	/* IP: 16, 17 IPsec policy; 64 and above belong to netfilter and IPVS
	 * (the options of IP itself end below 64; multicast routing, at 200,
	 * needs a raw socket). */
	label(L_SO_IP);
	load(OFF_ARG(2));
	jeq(SO_IP_IPSEC_POLICY_, L_EPERM, L_NEXT);
	jeq(SO_IP_XFRM_POLICY_, L_EPERM, L_NEXT);
	jge(SO_NETFILTER_BASE_, L_EPERM, L_ALLOW);

	/* IPv6: 34, 35 IPsec policy; 64, 65, 68, 69 ip6tables. 66 and 67 are
	 * IPV6_RECVTCLASS and IPV6_TCLASS, which QUIC uses. */
	label(L_SO_IP6);
	load(OFF_ARG(2));
	jeq(SO_IPV6_IPSEC_POLICY_, L_EPERM, L_NEXT);
	jeq(SO_IPV6_XFRM_POLICY_, L_EPERM, L_NEXT);
	jeq(64, L_EPERM, L_NEXT);
	jeq(65, L_EPERM, L_NEXT);
	jeq(68, L_EPERM, L_NEXT);
	jeq(69, L_EPERM, L_ALLOW);

	label(L_SO_TCP);
	load(OFF_ARG(2));
	jeq(SO_TCP_ULP_, L_EPERM, L_ALLOW);

	label(L_SO_UDP);
	load(OFF_ARG(2));
	jeq(SO_UDP_ENCAP_, L_EPERM, L_ALLOW);

	label(L_ALLOW);
	ret(SECCOMP_RET_ALLOW);
	label(L_ENOSYS);
	ret(ERRNO(ENOSYS));
	label(L_EPERM);
	ret(ERRNO(EPERM));
	label(L_EAFNOSUPPORT);
	ret(ERRNO(EAFNOSUPPORT));
	label(L_EPROTONOSUPPORT);
	ret(ERRNO(EPROTONOSUPPORT));
	label(L_ESOCKTNOSUPPORT);
	ret(ERRNO(ESOCKTNOSUPPORT));

	for (int i = 0; i < n_insns; i++) {
		struct sock_filter f = prog[i].f;
		if (BPF_CLASS(f.code) == BPF_JMP) {
			f.jt = (uint8_t)resolve(i, prog[i].jt);
			f.jf = (uint8_t)resolve(i, prog[i].jf);
		}
		if (fwrite(&f, sizeof(f), 1, stdout) != 1) {
			perror("seccomp-filter: write");
			return 1;
		}
	}
	return fflush(stdout) == 0 ? 0 : 1;
}
