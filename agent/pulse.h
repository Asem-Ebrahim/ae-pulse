/* What the kernel part tells the other part. */
#ifndef PULSE_H
#define PULSE_H

enum pulse_kind {
	PULSE_OPEN = 1,
	PULSE_CLOSE,
	PULSE_FAIL,
	PULSE_RETRANSMIT,
	PULSE_EXEC,
	PULSE_OOM,
};

struct pulse_event {
	__u64 id;		/* counts connections, and is not a kernel address */
	__u64 received;
	__u64 sent;
	__u64 lasted_ns;
	__u32 kind;
	__u32 pid;
	__u32 rtt_us;
	__u32 retransmits;
	__u16 family;
	__u16 port;		/* the port of the service, on whichever side it is */
	__u8 incoming;
	__u8 pad[3];
	__u8 peer[16];
	char name[16];
};

struct pulse_owner {
	__u32 pid;
	char name[16];
};

struct pulse_port {
	__u32 netns;
	__u16 port;
	__u16 pad;
};

#endif
