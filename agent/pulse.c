// SPDX-License-Identifier: GPL-2.0
/*
 * Loads the kernel part, gives up every privilege it no longer needs and sends
 * what happens to the hub, one line of JSON for each event.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <getopt.h>
#include <grp.h>
#include <linux/types.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <bpf/bpf.h>
#include <bpf/libbpf.h>
#include "pulse.h"
#include "pulse.skel.h"

#define NOBODY 65534
#define BUFFER (256 * 1024)

static volatile sig_atomic_t stop;
static struct {
	const char *host, *port, *name;
	char token[256];
	bool addresses, everywhere, print;
} options = { .host = "127.0.0.1", .port = "4871", .name = "server" };

static int hub = -1;
static char buffer[BUFFER];
static size_t filled;
static unsigned long long dropped;

static void on_signal(int number)
{
	(void)number;
	stop = 1;
}

static double now(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

/* ---- Connection to the hub */

static void hang_up(void)
{
	if (hub >= 0)
		close(hub);
	hub = -1;
	filled = 0;
}

static void flush(void)
{
	size_t at = 0;

	while (hub >= 0 && at < filled) {
		ssize_t n = send(hub, buffer + at, filled - at, MSG_NOSIGNAL);

		if (n > 0) {
			at += n;
		} else if (n < 0 && errno == EINTR) {
			continue;
		} else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
			break;		/* The hub is slow. Keep the rest. */
		} else {
			fprintf(stderr, "The hub hung up. Trying again.\n");
			hang_up();
			return;
		}
	}
	memmove(buffer, buffer + at, filled - at);
	filled -= at;
}

/* Adds one line. An event that has no room is counted and dropped, never half sent. */
__attribute__((format(printf, 1, 2)))
static void say(const char *format, ...)
{
	char line[768];
	va_list list;
	int n;

	va_start(list, format);
	n = vsnprintf(line, sizeof(line), format, list);
	va_end(list);
	if (n < 0 || n >= (int)sizeof(line))
		return;
	if (options.print) {
		puts(line);
		return;
	}
	if (hub < 0 || filled + n + 1 > sizeof(buffer)) {
		dropped++;
		return;
	}
	memcpy(buffer + filled, line, n);
	filled += n;
	buffer[filled++] = '\n';
}

/* Names come from programs, so they may contain anything. */
static const char *quoted(const char *text, size_t max, char *out, size_t size)
{
	size_t o = 0;

	for (size_t i = 0; i < max && text[i] && o + 7 < size; i++) {
		unsigned char c = text[i];

		if (c == '"' || c == '\\') {
			out[o++] = '\\';
			out[o++] = c;
		} else if (c < 0x20 || c >= 0x7f) {
			out[o++] = '?';
		} else {
			out[o++] = c;
		}
	}
	out[o] = 0;
	return out;
}

static void dial(void)
{
	struct addrinfo hints = { .ai_family = AF_UNSPEC, .ai_socktype = SOCK_STREAM }, *list, *a;
	struct timeval limit = { .tv_sec = 3 };
	char name[128], token[512];
	int one = 1;

	if (getaddrinfo(options.host, options.port, &hints, &list))
		return;
	for (a = list; a && hub < 0; a = a->ai_next) {
		int s = socket(a->ai_family, a->ai_socktype | SOCK_CLOEXEC, a->ai_protocol);

		if (s < 0)
			continue;
		setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit));
		setsockopt(s, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof(one));
		if (connect(s, a->ai_addr, a->ai_addrlen) == 0)
			hub = s;
		else
			close(s);
	}
	freeaddrinfo(list);
	if (hub < 0)
		return;
	dropped = 0;			/* The hub starts anew, so nothing is missing there. */
	limit = (struct timeval){ .tv_usec = 20000 };
	setsockopt(hub, SOL_SOCKET, SO_SNDTIMEO, &limit, sizeof(limit));
	fprintf(stderr, "Connected to the hub at %s:%s.\n", options.host, options.port);
	say("{\"t\":\"hello\",\"token\":\"%s\",\"name\":\"%s\"}",
	    quoted(options.token, sizeof(options.token), token, sizeof(token)),
	    quoted(options.name, 60, name, sizeof(name)));
	flush();
}

/* ---- Events */

static const char *kind_of(const struct pulse_event *e)
{
	const __u8 *p = e->peer;
	struct in6_addr six;

	memcpy(&six, p, sizeof(six));
	if (e->family == AF_INET6) {
		if (IN6_IS_ADDR_LOOPBACK(&six))
			return "local";
		if (!IN6_IS_ADDR_V4MAPPED(&six))
			return IN6_IS_ADDR_LINKLOCAL(&six) || (p[0] & 0xfe) == 0xfc ? "private" : "public";
		p += 12;
	}
	if (p[0] == 127)
		return "local";
	if (p[0] == 10 || (p[0] == 172 && (p[1] & 0xf0) == 16) || (p[0] == 192 && p[1] == 168) ||
	    (p[0] == 169 && p[1] == 254) || (p[0] == 100 && (p[1] & 0xc0) == 64))
		return "private";
	return "public";
}

/* Half of the address is enough to see that two visitors are different. */
static const char *peer_of(const struct pulse_event *e, char *out, size_t size)
{
	struct in6_addr six;
	const __u8 *four = NULL;

	memcpy(&six, e->peer, sizeof(six));
	if (e->family == AF_INET)
		four = e->peer;
	else if (IN6_IS_ADDR_V4MAPPED(&six))
		four = e->peer + 12;
	if (options.addresses) {
		if (!inet_ntop(four ? AF_INET : AF_INET6, four ? four : e->peer, out, size))
			*out = 0;
	} else if (four) {
		snprintf(out, size, "%u.%u.x.x", four[0], four[1]);
	} else {
		snprintf(out, size, "%x:%x:x", e->peer[0] << 8 | e->peer[1], e->peer[2] << 8 | e->peer[3]);
	}
	return out;
}

static int on_event(void *context, void *data, size_t size)
{
	const struct pulse_event *e = data;
	char name[40], peer[INET6_ADDRSTRLEN];

	(void)context;
	if (size < sizeof(*e))
		return 0;
	quoted(e->name[0] ? e->name : "unknown", sizeof(e->name), name, sizeof(name));
	switch (e->kind) {
	case PULSE_OPEN:
	case PULSE_FAIL:
		say("{\"t\":\"%s\",\"id\":%llu,\"in\":%s,\"proc\":\"%s\",\"port\":%u,\"peer\":\"%s\",\"kind\":\"%s\"}",
		    e->kind == PULSE_OPEN ? "open" : "fail", e->id, e->incoming ? "true" : "false", name, e->port,
		    peer_of(e, peer, sizeof(peer)), kind_of(e));
		break;
	case PULSE_CLOSE:
		say("{\"t\":\"close\",\"id\":%llu,\"in\":%s,\"proc\":\"%s\",\"port\":%u,\"received\":%llu,\"sent\":%llu,"
		    "\"ms\":%llu,\"rtt\":%u,\"again\":%u}",
		    e->id, e->incoming ? "true" : "false", name, e->port, e->received, e->sent, e->lasted_ns / 1000000,
		    e->rtt_us, e->retransmits);
		break;
	case PULSE_RETRANSMIT:
		say("{\"t\":\"again\",\"id\":%llu,\"proc\":\"%s\",\"port\":%u}", e->id, name, e->port);
		break;
	case PULSE_EXEC:
		say("{\"t\":\"exec\",\"proc\":\"%s\"}", name);
		break;
	case PULSE_OOM:
		say("{\"t\":\"oom\",\"proc\":\"%s\"}", name);
		break;
	}
	return 0;
}

static void measure(struct pulse_bpf *b)
{
	static unsigned long long last_total, last_idle;
	unsigned long long v[8] = { 0 }, total = 0, idle, memory = 0, available = 0, lost = dropped;
	char line[256];
	double load = 0;
	FILE *f = fopen("/proc/stat", "r");

	if (f) {
		if (fscanf(f, "cpu %llu %llu %llu %llu %llu %llu %llu %llu", v, v + 1, v + 2, v + 3, v + 4, v + 5, v + 6, v + 7) < 8)
			memset(v, 0, sizeof(v));
		fclose(f);
	}
	for (int i = 0; i < 8; i++)
		total += v[i];
	idle = v[3] + v[4];
	f = fopen("/proc/meminfo", "r");
	while (f && fgets(line, sizeof(line), f)) {
		sscanf(line, "MemTotal: %llu", &memory);
		sscanf(line, "MemAvailable: %llu", &available);
	}
	if (f)
		fclose(f);
	f = fopen("/proc/loadavg", "r");
	if (f) {
		if (fscanf(f, "%lf", &load) != 1)
			load = 0;
		fclose(f);
	}
	if (b->bss)
		lost += b->bss->lost;
	if (last_total && total > last_total && memory)
		say("{\"t\":\"stat\",\"cpu\":%.1f,\"mem\":%.1f,\"load\":%.2f,\"lost\":%llu}",
		    100.0 * (1.0 - (double)(idle - last_idle) / (total - last_total)),
		    100.0 * (1.0 - (double)available / memory), load, lost);
	last_total = total;
	last_idle = idle;
}

/* ---- Services that were already listening */

static __u32 netns_of(const char *pid)
{
	char path[64];
	struct stat s;

	snprintf(path, sizeof(path), "/proc/%.20s/ns/net", pid);
	return stat(path, &s) ? 0 : (__u32)s.st_ino;
}

static void listeners_of(const char *pid, int map, __u32 netns)
{
	static const char *tables[] = { "tcp", "tcp6" };
	unsigned long inodes[256], inode;
	size_t count = 0;
	char path[320], line[512], target[64];
	struct pulse_owner owner = { .pid = (__u32)atoi(pid) };
	struct dirent *d;
	DIR *dir;
	FILE *f;

	snprintf(path, sizeof(path), "/proc/%.20s/fd", pid);
	dir = opendir(path);
	if (!dir)
		return;
	while ((d = readdir(dir)) && count < 256) {
		ssize_t n;

		snprintf(path, sizeof(path), "/proc/%.20s/fd/%.20s", pid, d->d_name);
		n = readlink(path, target, sizeof(target) - 1);
		if (n <= 0)
			continue;
		target[n] = 0;
		if (sscanf(target, "socket:[%lu]", &inode) == 1)
			inodes[count++] = inode;
	}
	closedir(dir);
	if (!count)
		return;
	snprintf(path, sizeof(path), "/proc/%.20s/comm", pid);
	f = fopen(path, "r");
	if (!f)
		return;
	if (fgets(owner.name, sizeof(owner.name), f))
		owner.name[strcspn(owner.name, "\n")] = 0;
	fclose(f);
	for (int t = 0; t < 2; t++) {
		snprintf(path, sizeof(path), "/proc/%.20s/net/%s", pid, tables[t]);
		f = fopen(path, "r");
		while (f && fgets(line, sizeof(line), f)) {
			unsigned int port, state;

			if (sscanf(line, " %*d: %*[0-9A-Fa-f]:%x %*[0-9A-Fa-f]:%*x %x %*s %*s %*s %*s %*s %lu", &port, &state, &inode) != 3 || state != 10)
				continue;
			for (size_t i = 0; i < count; i++) {
				struct pulse_port key = { .netns = netns, .port = (__u16)port };

				if (inodes[i] == inode)
					bpf_map_update_elem(map, &key, &owner, BPF_NOEXIST);
			}
		}
		if (f)
			fclose(f);
	}
}

static void find_listeners(int map, __u32 only)
{
	DIR *dir = opendir("/proc");
	struct dirent *d;

	while (dir && (d = readdir(dir))) {
		__u32 netns;

		if (!isdigit((unsigned char)d->d_name[0]))
			continue;
		netns = netns_of(d->d_name);
		if (netns && (!only || netns == only))
			listeners_of(d->d_name, map, netns);
	}
	if (dir)
		closedir(dir);
}

/* ---- Start */

static bool drop_privileges(void)
{
	if (geteuid() == 0 && (setgroups(0, NULL) || setresgid(NOBODY, NOBODY, NOBODY) || setresuid(NOBODY, NOBODY, NOBODY)))
		return false;
	return prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) == 0 && (geteuid() != 0 && setuid(0) != 0);
}

static bool read_token(const char *path)
{
	const char *given = getenv("PULSE_TOKEN");

	if (path) {
		FILE *f = fopen(path, "r");

		if (!f || !fgets(options.token, sizeof(options.token), f)) {
			fprintf(stderr, "Could not read the token from %s.\n", path);
			if (f)
				fclose(f);
			return false;
		}
		fclose(f);
		options.token[strcspn(options.token, "\r\n")] = 0;
	} else if (given) {
		snprintf(options.token, sizeof(options.token), "%s", given);
	}
	unsetenv("PULSE_TOKEN");
	if (!options.print && strlen(options.token) < 16) {
		fprintf(stderr, "Set PULSE_TOKEN or --token-file to the token of the hub. It has at least 16 characters.\n");
		return false;
	}
	return true;
}

static void help(FILE *to)
{
	fputs("Usage: pulse-agent [options]\n\n"
	      "  --hub HOST:PORT    where the hub listens (127.0.0.1:4871)\n"
	      "  --name NAME        what the page calls this server\n"
	      "  --token-file FILE  file with the token. The variable PULSE_TOKEN works as well\n"
	      "  --containers       watch every container and not only this machine\n"
	      "  --full-addresses   send complete addresses of visitors. Without it half is hidden\n"
	      "  --print            print the events here and send nothing\n"
	      "  --help             show this\n", to);
}

int main(int argc, char **argv)
{
	static const struct option list[] = {
		{ "hub", required_argument, NULL, 'h' }, { "name", required_argument, NULL, 'n' },
		{ "token-file", required_argument, NULL, 't' }, { "containers", no_argument, NULL, 'c' },
		{ "full-addresses", no_argument, NULL, 'a' }, { "print", no_argument, NULL, 'p' },
		{ "help", no_argument, NULL, '?' }, { 0 },
	};
	const char *token_file = NULL;
	struct ring_buffer *ring = NULL;
	struct pulse_bpf *b;
	struct stat ns;
	double next_dial = 0, next_stat = 0;
	int option, result = 1;

	while ((option = getopt_long(argc, argv, "", list, NULL)) != -1) {
		char *colon;

		switch (option) {
		case 'h':
			colon = strrchr(optarg, ':');
			if (!colon || colon == optarg || atoi(colon + 1) < 1 || atoi(colon + 1) > 65535) {
				fprintf(stderr, "--hub needs an address like 127.0.0.1:4871.\n");
				return 2;
			}
			*colon = 0;
			options.host = optarg;
			options.port = colon + 1;
			break;
		case 'n': options.name = optarg; break;
		case 't': token_file = optarg; break;
		case 'c': options.everywhere = true; break;
		case 'a': options.addresses = true; break;
		case 'p': options.print = true; break;
		default:
			if (optopt) {
				help(stderr);
				return 2;
			}
			help(stdout);
			return 0;
		}
	}
	if (optind < argc) {
		help(stderr);
		return 2;
	}
	if (!read_token(token_file))
		return 2;
	setvbuf(stdout, NULL, _IOLBF, 0);

	b = pulse_bpf__open();
	if (!b || stat("/proc/self/ns/net", &ns)) {
		fprintf(stderr, "Could not open the kernel part: %s\n", strerror(errno));
		return 1;
	}
	b->rodata->only_netns = options.everywhere ? 0 : (__u32)ns.st_ino;
	b->rodata->own_pid = getpid();
	b->rodata->hub_port = options.print ? 0 : atoi(options.port);
	/* Older kernels lack some hooks. The rest still works. */
	bpf_program__set_autoattach(b->progs.on_oom, false);
	if (pulse_bpf__load(b) || pulse_bpf__attach(b)) {
		fprintf(stderr, "The kernel did not accept the program. It needs Linux 5.8 or newer with BTF, and root.\n");
		goto end;
	}
	b->links.on_oom = bpf_program__attach(b->progs.on_oom);
	if (!b->links.on_oom)
		fprintf(stderr, "This kernel does not report programs that are stopped for lack of memory.\n");
	find_listeners(bpf_map__fd(b->maps.listeners), b->rodata->only_netns);
	ring = ring_buffer__new(bpf_map__fd(b->maps.events), on_event, NULL, NULL);
	if (!ring) {
		fprintf(stderr, "Could not read events from the kernel.\n");
		goto end;
	}
	if (!drop_privileges()) {
		fprintf(stderr, "Could not give up root.\n");
		goto end;
	}
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	fprintf(stderr, "Watching %s.\n", options.everywhere ? "this machine and its containers" : "this machine");

	while (!stop) {
		int n = ring_buffer__poll(ring, 50);

		if (n < 0 && n != -EINTR) {
			fprintf(stderr, "Reading events failed: %s\n", strerror(-n));
			goto end;
		}
		if (!options.print && hub < 0 && now() >= next_dial) {
			dial();
			next_dial = now() + 2;
		}
		if (now() >= next_stat) {
			measure(b);
			next_stat = now() + 1;
		}
		flush();
	}
	result = 0;
end:
	hang_up();
	ring_buffer__free(ring);
	pulse_bpf__destroy(b);
	return result;
}
