"""A retiring sender must not tear down the observer or discard its final reply."""

import asyncio
import errno
import io
from contextlib import redirect_stdout

from group_channels import Trace, bridge


class Writer:
    def __init__(self, error=None):
        self.error = error
        self.data = bytearray()
        self.closed = False
        self.eof = asyncio.Event()

    def write(self, block):
        assert not self.closed
        self.data.extend(block)

    async def drain(self):
        await asyncio.sleep(0)

    def can_write_eof(self):
        return True

    def write_eof(self):
        self.eof.set()
        if self.error:
            raise OSError(self.error, "simulated shutdown")

    def close(self):
        self.closed = True


async def check_trace():
    # Deliberately split both the greeting and the final status across reads.
    # Channel order alone cannot distinguish a sender probe from a stream.
    log = io.StringIO()
    with redirect_stdout(log):
        trace = Trace()
        def pair(index):
            client = asyncio.StreamReader(), Writer()
            host = asyncio.StreamReader(), Writer()
            return client, host, asyncio.create_task(bridge(client, host, index, trace))

        panel, live, observe = pair(2)
        tx, host, send = pair(7)
        for reader in (panel[0], tx[0]):
            reader.feed_data(b"OSCSYNC 2 ")
        await asyncio.sleep(0)
        await asyncio.sleep(0)
        panel[0].feed_data(b"0 private-id Observer\n")
        tx[0].feed_data(b"44100 private-id Sender\nprivate-data")
        await asyncio.sleep(0)
        await asyncio.sleep(0)
        live[0].feed_data(b'{"phase":"on","receivers":[{}]}\n{"phase":"of')
        tx[0].feed_eof()
        await host[1].eof.wait()
        host[0].set_exception(ConnectionResetError(errno.ECONNRESET, "private-error"))
        assert await send == "ConnectionResetError"
        assert not observe.done()
        live[0].feed_data(b'f","receivers":[],"name":"private-name"}\n')
        live[0].feed_eof()
        panel[0].feed_eof()
        assert await observe is None and b'"receivers":[]' in panel[1].data
        for index, name in [(3, b"Sender"), (4, b"private-name"), (5, b"Third")]:
            a, b, task = pair(index)
            a[0].feed_data(b"OSCSYNC 2 0 private-id " + name + b"\n")
            a[0].feed_eof()
            b[0].feed_eof()
            assert await task is None
    lines = log.getvalue()
    assert "private-" not in lines
    assert "ch=7 role=source client.eof" in lines
    failure = lines.index("ch=7 role=source desktop.read ConnectionResetError")
    assert "ch=2 role=observer phase=on rows=1" in lines
    assert failure < lines.index("ch=2 role=observer phase=off rows=0")
    assert "ch=3 role=probe" in lines and "ch=4 role=unknown" in lines
    assert "ch=5 role=third" in lines
    print("PASS traced source EOF, desktop reset, live observer empty, no raw names or payloads")


async def check():
    def pair(error=None):
        client = asyncio.StreamReader(), Writer()
        host = asyncio.StreamReader(), Writer(error)
        return client, host, asyncio.create_task(bridge(client, host))

    for error in (errno.ENOTCONN, errno.EIO):
        observer, panel, other = pair()
        sender, host, source = pair(error)
        sender[0].feed_data(b"stop")
        sender[0].feed_eof()
        await host[1].eof.wait()
        # Release the last reply *after* the other direction reports EOF.
        await asyncio.sleep(0)
        host[0].feed_data(b"last")
        host[0].feed_eof()
        result = await source
        assert host[1].data == b"\x01stop"
        assert sender[1].closed and host[1].closed
        if error == errno.ENOTCONN:
            assert result is None and sender[1].data == b"last" and sender[1].eof.is_set()
        else:
            assert result and str(error) in result, "unexpected I/O error went unreported"
        assert not other.done()
        panel[0].feed_data(b"off")
        panel[0].feed_eof()
        observer[0].feed_eof()
        assert await other is None and observer[1].data == b"off"
        assert panel[1].closed and observer[1].closed
    print("PASS half-close retained final reply, I/O fault reported, observer intact")
    await check_trace()


if __name__ == "__main__":
    asyncio.run(asyncio.wait_for(check(), 4))
