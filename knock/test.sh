#!/bin/sh
# Starts small servers with good, bad and strange answers and knocks on each one.
set -u
cd "$(dirname "$0")"
python3 - <<'PY' &
import socket, threading, time
def serve(port, chunks, pause=0):
    s = socket.create_server(("127.0.0.1", port))
    def run():
        while True:
            c, _ = s.accept()
            def one(c=c):
                try:
                    got = b""
                    while b"\r\n\r\n" not in got:
                        got += c.recv(4096)
                    if chunks == "echo":
                        ok = got.startswith(b"GET /health?a=1 HTTP/1.1\r\nHost: localhost\r\n")
                        c.sendall(b"HTTP/1.1 200 OK\r\n\r\n" if ok else b"HTTP/1.1 500 No\r\n\r\n")
                    else:
                        for x in chunks:
                            c.sendall(x)
                            time.sleep(pause)
                except OSError:
                    pass
                c.close()
            threading.Thread(target=one, daemon=True).start()
    threading.Thread(target=run, daemon=True).start()
serve(18101, [b"HTTP/1.1 200 OK\r\n\r\n"])
serve(18102, [b"HTTP/1.0 204 No Content\r\n\r\n"])
serve(18103, [b"HTTP/1.1 302 Found\r\n\r\n"])
serve(18104, [b"HTTP/1.1 503 Busy\r\n\r\n"])
serve(18105, [b"HTTP/1.1 404 Not Found\r\n\r\n"])
serve(18106, [b"SSH-2.0-OpenSSH_9.9\r\n"])
serve(18107, [b"HT", b"TP/1.", b"1 20", b"0 OK\r\n\r\n"], 0.05)
serve(18108, [b"H"] * 20, 1)
serve(18109, [b"HTTP/1.1"])
serve(18110, "echo")
time.sleep(25)
PY
server=$!
sleep 1
bad=0
expect() {
    want=$1; shift
    ./knock "$@" 2>/dev/null
    got=$?
    if [ $got -ne $want ]; then echo "FAILED: knock $* gave $got and not $want"; bad=1; fi
}
expect 0 18101
expect 0 18101 /health
expect 0 18102
expect 0 18103
expect 1 18104
expect 1 18105
expect 1 18106
expect 0 18107
expect 1 18109
expect 0 18110 '/health?a=1'
expect 1 18199
start=$(date +%s)
expect 1 18108
took=$(( $(date +%s) - start ))
[ $took -le 4 ] || { echo "FAILED: a slow answer took $took seconds"; bad=1; }
expect 2
expect 2 0
expect 2 65536
expect 2 99999999999999999999
expect 2 80a
expect 2 ''
expect 2 80 health
expect 2 80 '/a b'
expect 2 80 / more
expect 2 80 "/$(printf 'a%.0s' $(seq 1100))"
expect 1 18199 "/$(printf 'a%.0s' $(seq 1000))"
kill $server 2>/dev/null
[ $bad -eq 0 ] && echo "knock: all checks passed, $(stat -c %s knock) bytes"
exit $bad
