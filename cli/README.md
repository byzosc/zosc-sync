# oscsync.py

Command line and MCP server for ZoscSync. One file, Python 3.8 or later, nothing to install.

```sh
python3 oscsync.py status
python3 oscsync.py --help
```

Run `python3 oscsync.py outputs` to see the primary output selection on a compatible host. To send audio to a HomePod without using the computer speakers, run `python3 oscsync.py outputs homepod`. The other selections are `computer`, `both` and `none`. This leaves playback, volume levels and any extra network speakers unchanged.

How to use it, and how to connect an AI agent: [docs/agents.md](../docs/agents.md).
Tests: `windows/test/test_cli.py`, run by `windows/test/run.sh` against a pretend host.
