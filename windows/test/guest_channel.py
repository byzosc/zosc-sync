"""Silent connection-loss test with SpeakerGroupTests.testRemoteControlRoom.

The desktop fixture has an isolated settings suite, no audio hardware, a
random loopback port and an expected control sequence. Only forward listener
registration and clock probes. Never forward audio or log peer identities.
"""
import argparse
import asyncio
import ipaddress
import json
import socket
import struct
import uuid

from group_channels import Entrance, private


def require(ok, step):
    if not ok:
        raise ValueError(step)


async def status(reader):
    while True:
        state = json.loads(await reader.readline())
        require("stream" not in state and "pcm" not in state, "unexpected audio")
        if "clock" in state or state.get("flush"):
            continue
        require(state["phase"] == "off" and state["host"]["id"] == "homesound-test-room", "wrong fixture")
        require(not any(row["on"] for row in state["receivers"]), "unexpected selection")
        return state


async def roster(reader, ids):
    while True:
        state = await status(reader)
        if [r["id"] for r in state["receivers"]] == ids:
            return


async def forward(client, host, port, observer, prior):
    reader, writer = client
    source, sink = await asyncio.open_connection(host, port)
    try:
        hello = (await reader.readline()).split(b" ", 4)
        require(hello[:3] == [b"OSCSYNC", b"2", b"0"] and len(hello) == 5, "unexpected role")
        if prior:
            require(hello[3] == prior[0], "listener changed")
        sink.write(b" ".join(hello[:4]) + b" Listener\n")
        initial = await status(source)
        require(initial["receivers"] == [], "stale listener")
        writer.write(json.dumps(initial).encode() + b"\n")
        await writer.drain()

        async def command():
            header = await reader.readexactly(5)
            kind, count = struct.unpack("<BI", header)
            require(kind == 2 and 0 < count <= 200, "unexpected frame")
            data = await reader.readexactly(count)
            return header, data

        header, data = await command()
        require(data == b"listen", "unexpected first command")
        sink.write(header + data)
        while True:
            row = await status(source)
            writer.write(json.dumps(row).encode() + b"\n")
            if "listener" in row:
                break
        fresh = row["listener"]
        require(prior is None or fresh != prior[1], "registration reused")
        await roster(observer, [fresh])
        probes = 0
        while True:
            try:
                header, data = await command()
            except asyncio.IncompleteReadError as exc:
                require(prior and not exc.partial and probes >= 2, "early client exit")
                break
            require(data.startswith(b"clock ") and data[6:].isdigit(), "unexpected guest command")
            sink.write(header + data)
            await sink.drain()
            while True:
                line = json.loads(await source.readline())
                if "clock" in line:
                    require(line["clock"] == int(data[6:]) and set(line) == {"clock", "t2", "t3"}, "probe")
                else:
                    require(line.get("phase") == "off" and line.get("listener") == fresh
                            and "stream" not in line and "pcm" not in line, "not silent")
                writer.write(json.dumps(line).encode() + b"\n")
                await writer.drain()
                if "clock" in line:
                    break
            probes += 1
            if not prior and probes == 2:
                break
            # The client starts another probe on the next periodic host report.
            if prior and probes >= 3:
                require(await reader.read(1) == b"", "late client command")
                break
            state = await status(source)
            writer.write(json.dumps(state).encode() + b"\n")
            await writer.drain()
        print("PASS registration", 2 if prior else 1, "clock replies", probes, flush=True)
        return hello[3], fresh
    finally:
        writer.close()
        sink.close()
        await asyncio.gather(writer.wait_closed(), sink.wait_closed(), return_exceptions=True)


class Announcements(asyncio.DatagramProtocol):
    """Answer only the selected peer's four fixture questions, without advertising on the LAN."""
    def __init__(self, bind, peer, late=False):
        self.peer = peer
        self.late = late
        self.since = None
        self.seen = {}

        def labels(*parts):
            return b"".join(bytes([len(p)]) + p for p in parts) + b"\0"

        def question(owner, kind):
            return struct.pack("!6H", 0, 0, 1, 0, 0, 0) + owner + struct.pack("!HH", kind, 0x8001)

        def answer(owner, kind, value):
            return (struct.pack("!6H", 0, 0x8400, 0, 1, 0, 0) + owner +
                    struct.pack("!HHIH", kind, 1, 60, len(value)) + value)

        service = labels(b"_oscsync", b"_tcp", b"local")
        instance = labels(b"Room.2", b"_oscsync", b"_tcp", b"local")
        host = labels(b"Host", b"local")
        self.replies = {
            question(service, 12): (12, answer(service, 12, instance)),
            question(instance, 33): (33, answer(instance, 33, struct.pack("!HHH", 0, 0, 8791) + host)),
            question(instance, 16): (16, answer(instance.upper(), 16, labels(b"v=2", b"id=homesound-test-room")[:-1])),
            question(host, 1): (1, answer(host.lower(), 1, socket.inet_aton(bind))),
        }

    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        if addr[0] != self.peer or data not in self.replies:
            return
        if self.late:
            now = asyncio.get_running_loop().time()
            if self.since is None:
                self.since = now
            if now - self.since < 2.0:
                return  # No announcement for the page's first 1.7-second search.
        kind, answer = self.replies[data]
        self.seen.setdefault(addr, set()).add(kind)
        self.transport.sendto(answer, addr)


async def run(bind, peer, port, discover=False, late=False):
    host = socket.gethostbyname("localhost")
    require(ipaddress.ip_address(host).is_loopback and port >= 49152, "fixture endpoint")
    observer, control = await asyncio.open_connection(host, port)
    control.write(("OSCSYNC 2 0 " + uuid.uuid4().hex + " Observer\n").encode())
    await roster(observer, [])
    entrance = Entrance(peer, 2)
    async with await asyncio.start_server(entrance.accept, bind, 0) as server:
        link_port = server.sockets[0].getsockname()[1]
        udp = None
        if discover:
            udp, answers = await asyncio.get_running_loop().create_datagram_endpoint(
                lambda: Announcements(bind, peer, late), local_addr=(bind, link_port))
        try:
            print("PC_PORT=" + str(link_port), flush=True)
            previous = None
            for _ in range(2):
                previous = await forward(await entrance.waiting.get(), host, port, observer, previous)
                await roster(observer, [])
                if discover:
                    require(list(answers.seen.values()) == [{12, 33, 16, 1}], "missing DNS-SD question")
                    answers.seen.clear()
                    print("PASS PTR, SRV, TXT and A resolved separately", flush=True)
        finally:
            if udp:
                udp.close()
    print("PASS MacHost roster 0/1/0/1/0, same listener, fresh ids, no audio", flush=True)
    # Complete this fixture's three output-preference assertions while idle.
    for first, second in [(0, 1), (1, 0), (0, 0)]:
        data = f"targets {first} {second}".encode()
        control.write(struct.pack("<BI", 2, len(data)) + data)
        while (await status(observer))["targets"] != {"speaker": bool(first), "pod": bool(second)}:
            pass
        await asyncio.sleep(0.25)
    control.close()
    await control.wait_closed()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--bind", required=True, type=private)
    parser.add_argument("--peer", required=True, type=private)
    parser.add_argument("--room", required=True, type=int)
    parser.add_argument("--discover", action="store_true", help="Test split DNS-SD responses on the private channel")
    parser.add_argument("--late", action="store_true", help="Keep the private responder silent for the first search")
    args = parser.parse_args()
    if args.late and not args.discover:
        parser.error("--late requires --discover")
    asyncio.run(asyncio.wait_for(run(args.bind, args.peer, args.room, args.discover, args.late), 35))
