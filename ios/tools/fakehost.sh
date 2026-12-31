#!/bin/bash
# Runs a pretend computer on this Mac for the app in the simulator. It plays nothing. Options: --ask, --old, --name <name>, --port <port>
set -e; cd "$(dirname "$0")/.."; B="${TMPDIR:-/tmp}/oscsync-fakehost"; mkdir -p "$B"
if [ ! -x "$B/fakehost" ] || [ TestSupport/FakeHost.swift -nt "$B/fakehost" ] || [ tools/fakehost.swift -nt "$B/fakehost" ]; then
  cp tools/fakehost.swift "$B/main.swift"; xcrun swiftc -swift-version 5 -O -o "$B/fakehost" TestSupport/FakeHost.swift "$B/main.swift"
fi
exec "$B/fakehost" "$@"
