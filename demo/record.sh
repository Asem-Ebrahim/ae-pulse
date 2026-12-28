#!/bin/bash
# Records the demo of the page: a made-up shop, real connections and real kernel events.
# Everything runs in two network namespaces of its own and is removed at the end.
#
#   sudo demo/record.sh demo.jsonl
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?Usage: record.sh FILE}")
[ "$(id -u)" = 0 ] || { echo "This needs root."; exit 2; }
work=$(mktemp -d)
pids=()
clean() {
    for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
    ip netns del pulse-server 2>/dev/null || true
    ip netns del pulse-visitors 2>/dev/null || true
    rm -rf "$work"
}
trap clean EXIT
rm -f "$out"

ip netns add pulse-server
ip netns add pulse-visitors
ip link add eth0 netns pulse-server type veth peer name eth0 netns pulse-visitors
ip -n pulse-server addr add 10.99.0.1/24 dev eth0
ip -n pulse-visitors addr add 10.99.0.2/24 dev eth0
for n in pulse-server pulse-visitors; do ip -n $n link set lo up; ip -n $n link set eth0 up; done
# Addresses that are reserved for tests and examples. They belong to nobody.
for net in 198.18.1 198.18.2 198.18.3 198.19.1 198.19.2 198.19.3 203.0.113 198.51.100 192.0.2; do
    ip -n pulse-server route add $net.0/24 via 10.99.0.2
    for i in $(seq 10 29); do ip -n pulse-visitors addr add $net.$i/32 dev eth0; done
done
# Visitors are far away, and some packets get lost.
tc -n pulse-visitors qdisc add dev eth0 root netem delay 35ms 3ms loss 1.5% 2>/dev/null || echo "This kernel has no netem, so nothing is lost on the way."
tc -n pulse-server qdisc add dev eth0 root netem delay 35ms 3ms loss 1.5% 2>/dev/null || true

# "ip netns exec" would hide the tracing files that the agent needs.
run() { nsenter --net=/run/netns/pulse-server "$@" & pids+=($!); }
export PULSE_TOKEN=only-for-this-recording
for s in gateway shop-api cache; do run python3 demo/shop.py $s; done
run python3 demo/shop.py shop-db; db=$!
PULSE_RECORD=$out run hub/pulse-hub
sleep 1.5
run agent/pulse-agent --name shop-1
sleep 1.5
ip netns exec pulse-visitors python3 demo/shop.py visit 44 &
pids+=($!)
printf '#!/bin/sh\nsleep 2\n' > "$work/nightly-backup"; chmod +x "$work/nightly-backup"
sleep 9;  nsenter --net=/run/netns/pulse-server "$work/nightly-backup" &
sleep 17; kill $db                                             # the database is gone for 6 seconds
sleep 6;  run python3 demo/shop.py shop-db
sleep 15
echo "Recorded $(wc -l < "$out") batches."
