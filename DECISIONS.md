# Decisions

## Watch from the kernel

Reading `/proc/net/tcp` every second misses almost everything: most connections of a busy server live for a few milliseconds. The kernel calls the agent at the moment when a connection changes, so nothing has to be asked for repeatedly, and programs do not need to be changed or restarted.

The kernel checks the agent before it runs. A program that could read the wrong memory or never end is refused. It is compiled once and adapts itself to the structures of other kernels.

## Finding out whose connection it is

When a visitor arrives, the kernel is handling a network packet, and no program is running that could be asked. So the agent remembers who listens on which port. Services that were already running are found once at the start.

## Erlang for the hub

The hub holds many connections that can all fail at any time. In Erlang each one is a process of its own that shares nothing with the others. If one crashes, its supervisor cleans up and the rest does not notice.

The facts live in tables that belong to the supervisor. The process that works with them can crash, and its successor continues with the same facts and the same connected servers. A test kills it to prove this.

The hub uses nothing except what comes with Erlang.

## What happens when it is too much

- The kernel part drops events when its buffer is full, and counts them
- The agent drops whole events when the hub is slow. It never waits, so the server does not suffer
- The hub sends at most 1,500 events in one message and remembers at most 5,000 open connections
- A page that cannot keep up is disconnected, connects again and starts with the current state

The page says how many events are missing.

## Trusting nobody

The agent runs on other machines, so the hub checks every line: its size, known fields only, types and ranges, and visible characters only. The page writes names as text and never as HTML. Requests with an unknown host name are refused, because otherwise a foreign website could read the hub through the browser.

## Assembly for one small thing

Images without a shell or curl have no simple way to check their own health. `knock` does only this. Assembly is not needed for speed here. It keeps the file at about 9 kB and free of any library, and the job is small enough to read completely.
