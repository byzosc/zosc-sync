# zosc sync for Windows

The Windows app can play local or incoming sound, send it to a HomePod and other speakers, and join a host as an additional speaker. A web remote is embedded at build time.

## Build

Use 64-bit Windows 10 version 1809 or later. Run this in Windows PowerShell at the repository root. The compiler and Windows metadata come from Windows.

```powershell
powershell -NoProfile -File windows/build.ps1 -Out out
```

The result is `out/OscSync.exe`. The build does not install the app or change startup and firewall settings. Installation scripts are separate and can change those settings. Read the [network notes](../docs/security.md) before allowing connections.

## Checks

The Linux harness uses Mono with the C# 5 compiler, Python 3 with the dependencies of [the simulated HomePod](test/fake_homepod.py), and Node.js for the web checks. It expects an unpacked Mono tree containing `usr/bin/mono-sgen` and `usr/lib/mono/4.5/mcs.exe`. Set `OSCSYNC_MONO` to its absolute root. PowerShell 7 is optional for the mocked installer tests.

```sh
bash windows/test/run.sh
```

The harness compiles against stand-ins for Windows APIs. A native build is still required to check the real Windows SDK bindings.
