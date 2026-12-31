"""Connect isolated GroupBroadcast or SourceRoom test channels. No audio devices.

Run on the machine with the three client test runners. By default both ends
are loopback only. For a LAN test specify the local and peer private IPv4
addresses on the command line. Endpoints and payloads are never logged.
"""

import argparse
import asyncio
import errno
import ipaddress
import json
import socket
import struct
import sys
import time


def private(value):
    try:
        ip = ipaddress.IPv4Address(value)
    except ValueError:
        raise argparse.ArgumentTypeError("Expected an IPv4 address") from None
    if (not ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_unspecified
            or ip.is_multicast or ip.is_reserved):
        raise argparse.ArgumentTypeError("Expected a private unicast address")
    return str(ip)


class Trace:
    """One monotonic timeline shared by the isolated test channels."""

    def __init__(self):
        self.start = time.monotonic_ns()

    def log(self, index, role, event):
        elapsed = (time.monotonic_ns() - self.start) // 1000
        print(f"us={elapsed} ch={index} role={role} {event}", flush=True)


class Channel:
    # Use only the fixture's allowlist. Never print arbitrary greeting fields.
    roles = {b"Observer": "observer", b"Chosen": "chosen", b"Third": "third",
             b"Silent": "silent", b"Guest": "guest", b"Sender": "probe"}

    def __init__(self, trace, index):
        self.trace, self.index = trace, index
        self.role = "unknown"
        self.header = b""
        self.pending = b""
        self.last = None

    def log(self, event):
        self.trace.log(self.index, self.role, event)

    def data(self, side, block):
        if side == "client" and self.header is not None:
            self.header += block[:201 - len(self.header)]
            line, sep, _ = self.header.partition(b"\n")
            if not sep and len(line) < 201:
                return
            self.header = None
            fields = line.rstrip(b"\r").split(b" ", 4)
            if sep and len(fields) == 5 and fields[:2] == [b"OSCSYNC", b"2"]:
                if fields[2] == b"0":
                    self.role = self.roles.get(fields[4], "unknown")
                elif fields[2] == b"44100" and fields[4] == b"Sender":
                    self.role = "source"
            self.log("hello")
        elif side == "desktop" and self.role == "observer":
            *lines, self.pending = (self.pending + block).split(b"\n")
            if len(self.pending) > 65536:
                self.pending = b""
            for line in lines:
                try:
                    state = json.loads(line)
                except (ValueError, RecursionError):
                    continue
                if not isinstance(state, dict) or not isinstance(state.get("receivers"), list):
                    continue
                phase, rows = state.get("phase"), len(state["receivers"])
                if phase in ("off", "on") and self.last != (phase, rows):
                    self.last = phase, rows
                    self.log(f"phase={phase} rows={rows}")


async def pipe(reader, writer, side, channel):
    peer = "desktop" if side == "client" else "client"
    try:
        while True:
            action = side + ".read"
            block = await reader.read(65536)
            if not block:
                if channel:
                    channel.log(side + ".eof")
                if writer.can_write_eof():
                    action = peer + ".write_eof"
                    try:
                        writer.write_eof()
                    except OSError as exc:
                        # Only a redundant shutdown can be ignored. Still drain the reply.
                        if exc.errno != errno.ENOTCONN:
                            raise
                        if channel:
                            channel.log(action + " ENOTCONN")
                        return True
                return
            if channel:
                channel.data(side, block)
            action = peer + ".write"
            writer.write(block)
            action = peer + ".drain"
            await writer.drain()
    except OSError as exc:
        if channel:
            channel.log(f"{action} {type(exc).__name__} errno={exc.errno}")
        raise


async def bridge(client, desktop, index=1, trace=None):
    pumps = []
    channel = Channel(trace, index) if trace else None
    try:
        # The desktop reader consumes the ready byte before its real v2 handshake.
        desktop[1].write(bytes([1]))
        await desktop[1].drain()
        pumps = [asyncio.create_task(pipe(client[0], desktop[1], "client", channel)),
                 asyncio.create_task(pipe(desktop[0], client[1], "desktop", channel))]
        # A normal half-close must still allow the last reply in the other direction.
        closed = await asyncio.gather(*pumps)
        if any(closed):
            print(f"Channel {index} already closed at write_eof (ENOTCONN), both reads finished", flush=True)
    except OSError as exc:
        if channel and not pumps:
            channel.log(f"desktop.ready {type(exc).__name__} errno={exc.errno}")
        # A departing listener can reset a socket with unread state. Never cancel
        # the observer or other listeners before they see the final roster.
        return type(exc).__name__ if isinstance(exc, ConnectionResetError) else f"{type(exc).__name__} errno={exc.errno}"
    finally:
        for pump in pumps:
            pump.cancel()
        client[1].close()
        desktop[1].close()
        await asyncio.gather(*pumps, return_exceptions=True)


class Entrance:
    def __init__(self, peer, limit=4):
        self.peer = peer
        self.limit = limit
        self.count = 0
        self.waiting = asyncio.Queue()
        self.writers = []

    def accept(self, reader, writer):
        if self.count >= self.limit or writer.get_extra_info("peername")[0] != self.peer:
            writer.close()
            return
        self.count += 1
        self.writers.append(writer)
        self.waiting.put_nowait((reader, writer))


async def run(bind, peer, test, replay=False, mixed=False, check_reset=False, replace=False, trace=False):
    loopback = socket.gethostbyname("localhost")
    if not ipaddress.ip_address(loopback).is_loopback:
        raise RuntimeError("No loopback")
    # A replacement listener opens one more connection between the two plays.
    count = 10 if replace else 9 if mixed else 8 if replay else 4
    client, desktop = Entrance(loopback, count), Entrance(peer or loopback, count)
    tasks, bridges = [], []
    timeline = Trace() if trace else None
    reset = asyncio.Event() if check_reset else None
    async with await asyncio.start_server(client.accept, loopback, 0) as left, \
            await asyncio.start_server(desktop.accept, bind or loopback, 0) as right:
        client_port = left.sockets[0].getsockname()[1]
        pc_port = right.sockets[0].getsockname()[1]
        if not test:
            key = "HOMESOUND_SOURCE_PORT" if replay or mixed or replace else "HOMESOUND_GROUP_PORT"
            print(f"{key}={client_port} PC_PORT={pc_port}", flush=True)
        try:
            for i in range(count):
                if test:
                    tasks.append(asyncio.create_task(probe(loopback, client_port, pc_port, i, reset)))
                source, host = await client.waiting.get(), await desktop.waiting.get()
                pair = asyncio.create_task(bridge(source, host, i + 1, timeline))
                bridges.append(pair)
                tasks.append(pair)
            left.close()
            right.close()
            await asyncio.gather(*tasks)
            faults = {i: pair.result() for i, pair in enumerate(bridges) if pair.result()}
            for index, reason in faults.items():
                print(f"Channel {index + 1} closed after {reason}", flush=True)
            if check_reset and faults != {0: "ConnectionResetError"}:
                raise RuntimeError("Expected exactly one reset")
            if faults and not check_reset:
                # Report the transport failure only after all other channels finish.
                raise RuntimeError("Unexpected channel loss")
        finally:
            for task in tasks:
                task.cancel()
            for writer in client.writers + desktop.writers:
                writer.close()
            await asyncio.gather(*tasks, return_exceptions=True)
    label = {4: "Four", 8: "Eight", 9: "Nine", 10: "Ten"}[count]
    print(f"{label} test channels closed", flush=True)


async def reset_probe(loopback, client_port, pc_port):
    # On Windows the asyncio transport can shut down cleanly even on abort().
    # Close an established probe socket directly to actually exercise a reset.
    loop = asyncio.get_running_loop()
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as departing:
        departing.setblocking(False)
        await loop.sock_connect(departing, (loopback, client_port))
        reader, writer = await asyncio.open_connection(loopback, pc_port)
        try:
            if await reader.readexactly(1) != bytes([1]):
                raise ValueError("Ready byte")
            await loop.sock_sendall(departing, b"x")
            if await reader.readexactly(1) != b"x":
                raise ValueError("Wrong connection")
            fmt = "HH" if sys.platform == "win32" else "ii"
            departing.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack(fmt, 1, 0))
            departing.close()
            if await reader.read(1):
                raise ValueError("Expected EOF")
        finally:
            writer.close()


async def probe(loopback, client_port, pc_port, index, reset=None):
    # Exercise stream boundaries in both directions without starting any app.
    if reset is not None and index == 0:
        await reset_probe(loopback, client_port, pc_port)
        reset.set()
        return
    a, b = await asyncio.open_connection(loopback, client_port)
    c, d = await asyncio.open_connection(loopback, pc_port)
    try:
        if await c.readexactly(1) != bytes([1]):
            raise ValueError("Ready byte")
        if reset is not None:
            await reset.wait()
        for source, sink, tag in [(b, c, index), (d, a, 16 + index)]:
            data = bytes([tag]) * 70000
            source.write(data)
            await source.drain()
            if await sink.readexactly(len(data)) != data:
                raise ValueError("Stream mismatch")
    finally:
        b.close()
        d.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bind", type=private)
    parser.add_argument("--peer", type=private)
    parser.add_argument("--trace", action="store_true", help="Show test roles, roster changes and shutdown order")
    check = parser.add_mutually_exclusive_group()
    check.add_argument("--check", action="store_true")
    check.add_argument("--check-reset", action="store_true", help="Check isolation after one loopback reset")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--source-replay", action="store_true", help="Use eight connections for SourceRoom")
    mode.add_argument("--mixed-replay", action="store_true", help="Use nine connections for mixed-room")
    mode.add_argument("--replace-replay", action="store_true", help="Allow one new listener between plays")
    args = parser.parse_args()
    testing = args.check or args.check_reset
    if bool(args.bind) != bool(args.peer) or (testing and args.bind):
        parser.error("Checks are loopback-only. For LAN tests supply both --bind and --peer.")
    try:
        asyncio.run(asyncio.wait_for(run(args.bind, args.peer, testing, args.source_replay, args.mixed_replay,
                                         args.check_reset, args.replace_replay, args.trace), timeout=10 if testing else 210))
    except (OSError, ValueError, RuntimeError, asyncio.TimeoutError, asyncio.IncompleteReadError) as exc:
        raise SystemExit(type(exc).__name__) from None
