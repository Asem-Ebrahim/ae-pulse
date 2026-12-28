"""A made-up shop that makes real connections. record.sh runs it in its own network."""
import asyncio, ctypes, os, random, signal, sys

SERVICES = {"gateway": 443, "shop-api": 3000, "cache": 6379, "shop-db": 5432}
random.seed(7)


def rename(name):
    ctypes.CDLL(None).prctl(15, name.encode(), 0, 0, 0)


async def ask(port, size=200, host="127.0.0.1", source=None):
    r, w = await asyncio.wait_for(asyncio.open_connection(host, port, local_addr=source), 4)
    try:
        w.write(size.to_bytes(4, "big") + bytes(size))
        answer = await asyncio.wait_for(r.read(), 6)
        if not answer:
            raise ConnectionError
        return answer
    finally:
        w.close()


async def serve(name):
    rename(name)

    async def handle(r, w):
        try:
            size = int.from_bytes(await r.readexactly(4), "big")
            await r.readexactly(size)
            if name == "gateway":
                await ask(3000)
                answer = random.randint(4_000, 90_000)
            elif name == "shop-api":
                if random.random() < 0.7:
                    await ask(6379, 60)
                if random.random() < 0.45:
                    await ask(5432, 300)
                await asyncio.sleep(random.uniform(0.01, 0.15))
                answer = random.randint(800, 9_000)
            else:
                await asyncio.sleep(random.uniform(0.001, 0.03 if name == "cache" else 0.25))
                answer = random.randint(100, 5_000)
            w.write(bytes(answer))
            await w.drain()
        except (OSError, asyncio.TimeoutError, asyncio.IncompleteReadError):
            pass
        w.close()

    server = await asyncio.start_server(handle, "0.0.0.0" if name == "gateway" else "127.0.0.1", SERVICES[name])
    async with server:
        await server.serve_forever()


async def visit(seconds):
    rename("visitor")
    loop = asyncio.get_running_loop()
    start, tasks = loop.time(), set()

    async def one():
        net = random.choice(["198.18.%d", "198.19.%d", "203.0.113", "198.51.100", "192.0.2"])
        net = net % random.randint(1, 3) if "%" in net else net
        try:
            await ask(443, random.randint(100, 900), "10.99.0.1", (f"{net}.{random.randint(10, 29)}", 0))
        except (OSError, asyncio.TimeoutError):
            pass

    while (t := loop.time() - start) < seconds:
        rate = 9 if t < 14 else 55 if t < 24 else 14
        task = asyncio.create_task(one())
        tasks.add(task)
        task.add_done_callback(tasks.discard)
        await asyncio.sleep(random.expovariate(rate))
    await asyncio.sleep(3)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    asyncio.run(visit(float(sys.argv[2])) if sys.argv[1] == "visit" else serve(sys.argv[1]))
