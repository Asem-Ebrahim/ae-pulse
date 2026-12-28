// SPDX-License-Identifier: GPL-2.0
/*
 * Runs inside the Linux kernel. It is called when a connection changes its state,
 * when a packet has to be sent again, when a program starts and when the kernel
 * runs out of memory. It never sees the contents of a connection.
 */
#include "vmlinux.h"
#include <bpf/bpf_core_read.h>
#include <bpf/bpf_endian.h>
#include <bpf/bpf_helpers.h>
#include <bpf/bpf_tracing.h>
#include "pulse.h"

#define AF_INET 2
#define AF_INET6 10

char LICENSE[] SEC("license") = "GPL";

/* Set before loading. 0 watches every network namespace, so containers too. */
const volatile __u32 only_netns = 0;
/* The connection to the hub is not news. */
const volatile __u32 own_pid = 0;
const volatile __u16 hub_port = 0;

struct connection {
	struct pulse_owner owner;
	__u32 incoming;
	__u64 id;
	__u64 since;
	__u16 port;
	__u8 open;
};

struct {
	__uint(type, BPF_MAP_TYPE_RINGBUF);
	__uint(max_entries, 1 << 20);
} events SEC(".maps");

/* LRU: a missed end can never fill the table. */
struct {
	__uint(type, BPF_MAP_TYPE_LRU_HASH);
	__uint(max_entries, 32768);
	__type(key, __u64);
	__type(value, struct connection);
} connections SEC(".maps");

struct {
	__uint(type, BPF_MAP_TYPE_LRU_HASH);
	__uint(max_entries, 4096);
	__type(key, struct pulse_port);
	__type(value, struct pulse_owner);
} listeners SEC(".maps");

__u64 lost = 0;
__u64 last_id = 0;

static __always_inline struct pulse_event *start(__u32 kind)
{
	struct pulse_event *e = bpf_ringbuf_reserve(&events, sizeof(*e), 0);

	if (!e) {
		__sync_fetch_and_add(&lost, 1);
		return NULL;
	}
	__builtin_memset(e, 0, sizeof(*e));
	e->kind = kind;
	return e;
}

static __always_inline __u32 netns_of(const struct sock *sk)
{
	return BPF_CORE_READ(sk, __sk_common.skc_net.net, ns.inum);
}

static __always_inline void owner_now(struct pulse_owner *o)
{
	struct task_struct *task = (struct task_struct *)bpf_get_current_task();

	o->pid = bpf_get_current_pid_tgid() >> 32;
	/* The name of the program. The current one may only be the name of a thread. */
	BPF_CORE_READ_STR_INTO(&o->name, task, group_leader, comm);
}

static __always_inline void put_peer(struct pulse_event *e, struct trace_event_raw_inet_sock_set_state *ctx)
{
	e->family = ctx->family;
	if (ctx->family == AF_INET6)
		bpf_probe_read_kernel(e->peer, 16, ctx->daddr_v6);
	else
		bpf_probe_read_kernel(e->peer, 4, ctx->daddr);
}

SEC("tracepoint/sock/inet_sock_set_state")
int on_state(struct trace_event_raw_inet_sock_set_state *ctx)
{
	const struct sock *sk = ctx->skaddr;
	__u64 key = (__u64)sk;
	struct connection *c, fresh = {};
	struct pulse_event *e;
	__u32 netns;

	if (ctx->protocol != IPPROTO_TCP || (ctx->family != AF_INET && ctx->family != AF_INET6))
		return 0;
	netns = netns_of(sk);
	if (only_netns && netns != only_netns)
		return 0;
	if (hub_port && (ctx->sport == hub_port || ctx->dport == hub_port))
		return 0;

	switch (ctx->newstate) {
	case TCP_LISTEN: {
		struct pulse_port p = { .netns = netns, .port = ctx->sport };
		struct pulse_owner o = {};

		owner_now(&o);
		bpf_map_update_elem(&listeners, &p, &o, BPF_ANY);
		return 0;
	}
	case TCP_SYN_SENT:
		/* The program that connects is running right now. Later it may not be. */
		owner_now(&fresh.owner);
		if (fresh.owner.pid == own_pid)
			return 0;
		fresh.since = bpf_ktime_get_ns();
		fresh.port = ctx->dport;
		fresh.id = __sync_fetch_and_add(&last_id, 1) + 1;
		bpf_map_update_elem(&connections, &key, &fresh, BPF_ANY);
		return 0;
	case TCP_ESTABLISHED:
		if (ctx->oldstate == TCP_SYN_RECV) {
			struct pulse_port p = { .netns = netns, .port = ctx->sport };
			struct pulse_owner *o = bpf_map_lookup_elem(&listeners, &p);

			if (o)
				fresh.owner = *o;
			fresh.incoming = 1;
			fresh.open = 1;
			fresh.since = bpf_ktime_get_ns();
			fresh.port = ctx->sport;
			fresh.id = __sync_fetch_and_add(&last_id, 1) + 1;
			bpf_map_update_elem(&connections, &key, &fresh, BPF_ANY);
			c = &fresh;
		} else {
			c = bpf_map_lookup_elem(&connections, &key);
			if (!c)
				return 0;
			c->open = 1;
		}
		e = start(PULSE_OPEN);
		if (!e)
			return 0;
		break;
	case TCP_CLOSE: {
		const struct tcp_sock *tp = (const struct tcp_sock *)sk;

		c = bpf_map_lookup_elem(&connections, &key);
		if (!c)
			return 0;
		e = start(c->open ? PULSE_CLOSE : PULSE_FAIL);
		if (!e) {
			bpf_map_delete_elem(&connections, &key);
			return 0;
		}
		e->received = BPF_CORE_READ(tp, bytes_received);
		e->sent = BPF_CORE_READ(tp, bytes_acked);
		e->rtt_us = BPF_CORE_READ(tp, srtt_us) >> 3;
		e->retransmits = BPF_CORE_READ(tp, total_retrans);
		e->lasted_ns = bpf_ktime_get_ns() - c->since;
		break;
	}
	default:
		return 0;
	}

	e->id = c->id;
	e->pid = c->owner.pid;
	e->port = c->port;
	e->incoming = c->incoming;
	__builtin_memcpy(e->name, c->owner.name, sizeof(e->name));
	put_peer(e, ctx);
	bpf_ringbuf_submit(e, 0);
	if (ctx->newstate == TCP_CLOSE)
		bpf_map_delete_elem(&connections, &key);
	return 0;
}

SEC("tracepoint/tcp/tcp_retransmit_skb")
int on_retransmit(struct trace_event_raw_tcp_retransmit_skb *ctx)
{
	__u64 key = (__u64)ctx->skaddr;
	struct connection *c = bpf_map_lookup_elem(&connections, &key);
	struct pulse_event *e;

	if (!c)
		return 0;
	e = start(PULSE_RETRANSMIT);
	if (!e)
		return 0;
	e->id = c->id;
	e->pid = c->owner.pid;
	e->port = c->port;
	e->incoming = c->incoming;
	__builtin_memcpy(e->name, c->owner.name, sizeof(e->name));
	bpf_ringbuf_submit(e, 0);
	return 0;
}

SEC("tracepoint/sched/sched_process_exec")
int on_exec(void *ctx)
{
	struct task_struct *task = (struct task_struct *)bpf_get_current_task();
	struct pulse_event *e;

	if (only_netns && BPF_CORE_READ(task, nsproxy, net_ns, ns.inum) != only_netns)
		return 0;
	e = start(PULSE_EXEC);
	if (!e)
		return 0;
	/* Only the name. The arguments of a program often contain passwords. */
	e->pid = bpf_get_current_pid_tgid() >> 32;
	bpf_get_current_comm(e->name, sizeof(e->name));
	bpf_ringbuf_submit(e, 0);
	return 0;
}

SEC("kprobe/oom_kill_process")
int on_oom(struct pt_regs *ctx)
{
	struct oom_control *oc = (struct oom_control *)PT_REGS_PARM1_CORE(ctx);
	struct pulse_event *e = start(PULSE_OOM);

	if (!e)
		return 0;
	e->pid = BPF_CORE_READ(oc, chosen, tgid);
	BPF_CORE_READ_STR_INTO(&e->name, oc, chosen, comm);
	bpf_ringbuf_submit(e, 0);
	return 0;
}
