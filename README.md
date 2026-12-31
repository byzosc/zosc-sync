# 同响 · zosc sync

让家里的电脑、手机和 HomePod 一起放同一段声音。想只听 HomePod 时，可以在播放前关掉电脑扬声器。

**Play one source through the speakers you choose.** Use a Windows PC or Mac as the host, send audio from a phone or computer, and choose which outputs play. Each speaker has its own volume.

[官网 / Website](https://zosc.com/sync) · [从源码构建](#从源码构建) · [Build from source](#build-from-source) · [协议 / Protocol](docs/protocol.md) · [网络权限 / Security](docs/security.md)

## 第一次使用

1. 在可信的家庭网络中运行 Windows 或 Mac 主机，允许接收其他设备的声音。
2. 在手机上选择这台电脑，核对连接请求。要让另一台电脑当音箱，先在那台电脑上加入主机。
3. 在音源端选好要听的音箱再播放。加入后要经过选择才会出声。只选 HomePod 时，主机仍负责转发，电脑扬声器保持静音。全不选时没有输出。

部分应用限制声音采集。iPhone 发出系统声音需要用户主动开启屏幕广播，锁屏会中断广播。各平台支持的模式见下表。局域网音频与控制协议未加密，请勿把主机端口暴露到公网。

## 从源码构建

这里提供开发中的源码和测试。请保留完整目录，桌面端还要用到网页遥控资源。`OscSync` 是代码、项目文件与协议沿用的名字，界面中也会见到 `ZoscSync`。

| 平台 | 用途 | 构建说明 |
| --- | --- | --- |
| macOS 14.4+ | 主机、音源或额外音箱 | [Mac](mac/README.md) |
| Windows 10 1809+，64 位 | 主机、音源或额外音箱 | [Windows](windows/README.md) |
| iOS / iPadOS 17+ | 遥控、广播音频、前台播放或接收 | [iPhone 与 iPad](ios/README.md) |
| Android 12+ | 遥控、发送音频、直连兼容的 AirPlay 音箱 | [Android](android/README.md) |

## Build from source

Start with a complete checkout. Run each command from the repository root on the appropriate platform. These commands build locally without installing the app.

| Target | Prerequisites | Command |
| --- | --- | --- |
| Mac | Xcode 26+ | `swift build --package-path mac --product OscSync` |
| Windows | 64-bit Windows, Windows PowerShell | `powershell -NoProfile -File windows/build.ps1 -Out out` |
| iOS | Xcode 27.1+ | `xcodebuild -project ios/OscSync.xcodeproj -scheme OscSync -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` |
| Android | JDK 17, Android SDK 36 | `cd android && ./gradlew :app:assembleDebug` |

For a bundled Mac app, see the [Mac build instructions](mac/README.md). The separate iOS Output experiment has its own project and capability requirements. The [command line client](cli/README.md) uses Python 3 and can control a running host.

### Local checks

- **Mac** — `swift test --package-path mac` uses simulated audio and peers.
- **iOS** — `bash ios/tools/dev/check-source.sh` exercises the source connection with a fake host on macOS.
- **Android** — `cd android && ./gradlew :app:testDebugUnitTest` runs JVM tests. Leave live device and integration variables unset.
- **Windows** — see [the Windows checks](windows/README.md#checks) for the simulated host and speaker.

Use a trusted network. The local host protocol carries unencrypted audio and commands. Read the [network and permission notes](docs/security.md) before allowing other devices. Do not expose the host ports to the internet.

## 参与开发 · Contributing

日常修复和功能开发以本仓库的 `main` 为准。反馈问题时请列出应用版本、系统版本、音源和音箱各自的平台、复现步骤，以及预期和实际结果。用“音箱 A”等代称，移除地址、配对信息和个人资料。安全漏洞请私下报告。

Start branches from `main` and include relevant tests in pull requests. For changes to cross-platform behavior, update the [protocol](docs/protocol.md) and cover older clients. Use fictional names in examples and keep signing material, personal data and sensitive reports out of public issues and commits.

## License

Project code is licensed under [Apache-2.0](LICENSE). See [NOTICE](NOTICE) for third-party acknowledgements and [OFL.txt](design/font/OFL.txt) for the fonts. AirPlay and HomePod are trademarks of Apple Inc. This project is independent of Apple.
