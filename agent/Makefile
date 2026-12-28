ARCH := $(shell uname -m | sed 's/x86_64/x86/; s/aarch64/arm64/')
CFLAGS := -O2 -g -Wall -Wextra -Werror -Wno-unused-parameter -D_FORTIFY_SOURCE=3 -fstack-protector-strong -fPIE
BPFTOOL ?= bpftool

pulse-agent: pulse.c pulse.h pulse.skel.h
	$(CC) $(CFLAGS) -I. -o $@ pulse.c -pie -Wl,-z,relro,-z,now -lbpf -lelf -lz

pulse.skel.h: pulse.bpf.o
	$(BPFTOOL) gen skeleton $< name pulse_bpf > $@

pulse.bpf.o: pulse.bpf.c pulse.h vmlinux.h
	clang -O2 -g -Wall -Werror -fms-extensions -Wno-microsoft-anon-tag -target bpf -D__TARGET_ARCH_$(ARCH) -c $< -o $@
	llvm-strip -g $@

# Describes the structures of the running kernel. The program adapts itself to others.
vmlinux.h:
	$(BPFTOOL) btf dump file /sys/kernel/btf/vmlinux format c > $@

clean:
	rm -f pulse-agent pulse.skel.h pulse.bpf.o vmlinux.h

.PHONY: clean
