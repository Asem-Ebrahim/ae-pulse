# AE Pulse

I wanted to look at a server and see it breathing, not read another chart. A small program inside the Linux kernel sees every connection, a hub passes it on, and the page draws the server as a living cell. Visitors come in as threads of light, programs talk to each other across its skin, and when something goes wrong it turns red.

**Open the demo:** https://asem-ebrahim.github.io/ae-pulse/

![The cell during a rush, and while its database is gone](docs/pulse.png)

The demo is a recording. The shop in it is made up and runs on a test machine, but the connections and kernel events are real.

## Four parts

| Part | Written in | What it does |
| --- | --- | --- |
| `agent` | C, with eBPF | Runs in the kernel and reports connections, failures, packets sent again, started programs and programs stopped for lack of memory |
| `hub` | Erlang/OTP | Receives the events of up to 20 servers and sends them to every open page, ten times a second |
| `knock` | x86-64 Assembly | Asks a service whether it is healthy. One file of about 9 kB that needs no libraries, not even a shell |
| `web` | GLSL, TypeScript | Draws the cell and every thread on the graphics card |

[DECISIONS.md](DECISIONS.md) has the reasons behind how I built it.

## Start it

You need Linux 5.8 or newer with BTF. Current Ubuntu, Debian and Fedora all have it.

```
sudo apt install clang llvm libbpf-dev libelf-dev zlib1g-dev bpftool erlang-base erlang-crypto nasm make gcc
(cd web && npm ci && npm run build)
make -C agent && make -C hub && make -C knock

export PULSE_TOKEN=$(openssl rand -hex 24)
hub/pulse-hub &
sudo -E agent/pulse-agent --name my-server
```

Then open http://localhost:4870.

`--containers` also watches the containers of the machine. `--print` shows the events in the terminal and needs no hub. `deploy` has service files for systemd.

Ask for health in a script or in a container image, with 0 for healthy and 1 for not:

```
knock/knock 4870 /health
```

## Keep it private

- **The page has no login.** The hub answers only on this machine. To see it from elsewhere, use a tunnel: `ssh -L 4870:localhost:4870 my-server`
- **The agent does not encrypt.** To send events from another server, use a tunnel or a private network such as WireGuard
- **Half of every address is hidden** before it leaves the server. `--full-addresses` changes that
- **It never reads what's inside.** The agent sees that a connection exists, how long it takes and how big it is. It reports the names of started programs but not their arguments, because people put passwords in there
- **The agent gives up root** as soon as the kernel part is loaded

## Settings of the hub

| Variable | Without it |
| --- | --- |
| `PULSE_TOKEN` or `PULSE_TOKEN_FILE` | The hub does not start. At least 16 characters |
| `PULSE_HTTP_BIND`, `PULSE_HTTP_PORT` | 127.0.0.1, 4870 |
| `PULSE_AGENT_BIND`, `PULSE_AGENT_PORT` | 127.0.0.1, 4871 |
| `PULSE_HOSTS` | Only `localhost`. Other names under which a browser may open the page |
| `PULSE_RECORD` | Nothing is saved. A file for a recording |

## Limits

- Connections that were already open before the agent started won't show up
- Only TCP. HTTP/3 and DNS mostly use UDP
- You see now and the last minute. It keeps no history and sends no alerts
- `knock` is for x86-64 only and speaks HTTP without encryption
- I've tested it on kernel 6.18 in Ubuntu 26.04

## Tests

```
make -C knock test
make -C hub test
(cd web && npm run check && npm test)
```

`demo/record.sh` makes a new recording in a network of its own.

MIT license, except for `agent`, which is under GPL-2.0 because the kernel requires it. Built by Asem Ebrahim.
