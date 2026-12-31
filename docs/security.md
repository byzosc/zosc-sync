# Security

ZoscSync is made for a home network. This page says who can connect to a host, what they can do there, how that can be abused, and what is and isn't taken care of. It describes the Windows host, version of 2026-12-24.

## Who can connect

A host listens on TCP 8791 (apps, command line) and TCP 8788 (web remote). The installer opens both in the Windows firewall for the local subnet and for Tailscale addresses, and one program-bound UDP rule for the HomePod's clock, for the local subnet only.

On Windows, if another service owns 8788, the v2 web remote can share the
app listener on 8791 for the rest of this run. Both use the existing network
and device permission checks. The app displays only addresses it has bound.
Use the current code or address on the computer. A saved address can belong
to a different service after a restart. Browser storage is separate per port.

| Where the connection comes from | |
|---|---|
| the host itself | let in |
| your Tailscale network | let in. Only over the Tailscale adapter: internet providers use the same address range, and those are refused |
| a private address on the local network | has to be allowed once |
| anything else | refused without an answer |

There are two ways to allow a device:

- **Click Allow on the host.** The window shows the device's name, its address and a four-digit number. The device shows the same number. The window stays for 90 seconds, so there is time to walk over, and the phone may go to sleep on the way.
- **Scan the QR code** in the host's window. It holds a key that works once, for five minutes, while that window is open. The host shows a notice with the name and address of whoever used it.

A device that was allowed is recognized by its id, a random string it made up. *Allowed devices*, in the settings of the host's window, lists them and takes the permission back; that also ends connections that are open. With *Ask me about new devices* switched off, all new ones are turned away.

A browser keeps its id in the storage of the page. Safari clears that after a week without a visit, and a computer with a new address counts as a new page: then the host asks again.

## What they can do

**Without permission**, someone on your network can see the computer's name (it is announced so that apps can find it), load the empty web page, and make the Allow window appear, at most three times in ten minutes.

**With permission**, a device can do what is in [protocol.md](protocol.md): see what is playing and which speakers there are, control the player, change volumes, switch the default speaker, start the alignment (test sounds, and the host listens to its microphone for a few seconds; the recording is measured and thrown away, it is never sent), and play any sound. It cannot reach files, start programs or read anything else on the computer.

## How it can be abused

These are known and not solved. If one of them matters where you are, don't leave ZoscSync running there.

- **The traffic is not encrypted.** Someone who can read the traffic on your network, which on Wi-Fi can include anyone who knows the password, can hear what a phone sends to the host and can read device ids. With an id they can control the host like the device it belongs to, until you remove that device.
- **A false host.** Someone on your network can announce a computer with the same name. An app that connects to it has given away its id, with the same result.
- **A false HomePod.** HomePods don't prove who they are to ZoscSync. Someone on your network can pretend to be yours and receive whatever the computer plays, calls included. The host keeps to the address that worked last, which stops latecomers, not someone who takes over that address.
- **Programs that pass connections on** make strangers look like the host itself: a proxy that is open to the network, SSH port forwarding, frp, a web server used as a proxy, Docker Desktop, WSL in mirrored mode. Web proxies that say so (`X-Forwarded-For` and the like) are noticed, and the device has to be allowed. The others can't be told apart.
- **Tailscale** counts as you. If you share the computer with somebody, or others use the same tailnet, they are let in as well. Tailscale's own access rules can limit that.
- **Everyone and everything on the host** can control it. There is no password between users of one computer.
- **Whoever scans first is in.** If the notice shows a device that isn't yours, remove it.
- **The number only helps when it is compared.** Names are chosen by the device: "iPhone" can be anybody's.
- **Networks that are not yours.** On a public network the host still announces its name and still asks about new devices.

**Planned:** ids that a device proves with a signature instead of sending them, so that reading along is no longer enough. Old and new versions will go on working together.

## What is taken care of

- **Other websites** can't use your browser as a remote. The host only answers under its own address or name, wants a header that other sites can't send, gives no permission across sites, can't be framed, and runs only its own script (matched by its hash). Titles and names are shown as text.
- **The Allow window** closes by itself after 90 seconds, or earlier when the device is gone, comes at most three times in ten minutes for nothing, leaves a pause between two devices, starts with *Don't allow* selected, and shows names without control characters or tricks with the writing direction.
- **Floods.** Connections that haven't been recognized yet have their own small room: eight per address, and when it is full the oldest goes. Slow and oversized requests are cut off. Devices that were allowed, and the host itself, have their own places.
- **Broken input.** Commands are checked against a short list, and anything unknown or out of range changes nothing. Discovery takes answers from port 5353 only, keeps at most 64 names, and stops on time.
- **Installing.** The program goes to Program Files, where only administrators can write, and runs with your normal rights, not as administrator or as a service.
- **Settings** are in `%APPDATA%\OscSync`, readable for you only, with the ids of allowed devices. They are written to a new file first, so that a power cut doesn't lose them.
- **A locked screen stays locked.** When a remote desktop session ends, Windows has no speakers until the session is back at the computer's own screen. ZoscSync brings it back and locks it at once.

## What you can do

- Open the settings now and then and look at *Allowed devices*.
- Turn off questions about new devices once all of yours are in. The QR code still works.
- Keep the ids of scripts and agents out of repositories and screenshots.
- On a laptop, quit ZoscSync when you leave home.

## Found something?

Until the first release: tell the author. An address for reports will be here before that.
