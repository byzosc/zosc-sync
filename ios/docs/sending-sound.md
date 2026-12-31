# iPhone 正在放的声音，怎么送到电脑

查于 2026-12-24（iOS 27.3，Xcode 27.1）。标【苹果】的是苹果自己写的，英文是原句，自己打开核过；标【别人】的是别的开发者的真机结果，没有自己验过。

## 结论

| | 现在做的：录屏扩展 | 以后做的：Media Device 扩展 | 不做的：ScreenCaptureKit | 只遥控 |
|---|---|---|---|---|
| 系统 | iOS 17 起都行 | iOS 27 起 | iOS 27 起 | 都行 |
| 每次点几下 | 两下，再等 3 秒 | 控制中心里选一次，像选音箱 | 两下，默认那项是错的（仅本 App） | – |
| 锁屏以后 | **停** | 接着放 | **停** | – |
| Apple Music | 多半没声音 | 有 | 多半没声音 | – |
| 正在放视频的 App | 有的没声音 | 常连不上 | 有 | – |
| 录屏提示 | 有 | 没有 | 有 | – |
| 要向苹果要权限 | 不用 | 要登记，别人说不用等批 | 不用 | 不用 |
| 审核风险 | 中 | 中，得另做一个 App | 低到中 | 低到中 |
| 模拟器 | 能编、能单测，跑不了 | 编都编不了 | 编都编不了 | 能 |

1. **主 App 用录屏扩展**：老系统新系统都能用，点的那两下最不容易点错。
2. **下一步值得做 Media Device 扩展**：不用开 App、能锁屏、Apple Music 也行、没有录屏红点，是最像样的一种。苹果要求它单独一个 App，见下面。
3. AirPlay 是另一条路，归电脑程序，不归 iPhone：让电脑假装成 AirPlay 音箱。Mac 系统自带；Windows 没有授权办法，协议靠猜，系统一升级就可能坏。

## 1. 录屏扩展（ReplayKit Broadcast Upload Extension）——已经做了

- 用户点按钮，系统弹窗里点「开始直播」。系统把整个手机的画面和声音交给我们的扩展，扩展第一步就丢掉画面，只把声音发给电脑。
- 【苹果】iOS 27 的 SDK 里标了过时：`RPSystemBroadcastPickerView`：`API_DEPRECATED("Use ScreenCaptureKit SCContentSharingPicker instead", ios(12.0, 27.0))`；[ScreenCaptureKit 首页](https://developer.apple.com/documentation/screencapturekit)："ScreenCaptureKit replaces ReplayKit for screen streaming and mirroring. A broadcast extension is no longer necessary." 没写哪一版会拿掉。
- 【别人】iOS 27 上照样能用：[LiveKit](https://github.com/livekit/client-sdk-swift/pull/1145)（27.0.1 真机）、[LensLink](https://github.com/MyNamesEMurray/LensLink/pull/161)，Zoom 到 12 月也还在用它。
- 限制：
  - **锁屏就停。**【别人】[按下锁屏键约 0.7 秒后结束，解锁不会自己恢复](https://github.com/Penrose0v0/Amai/blob/main/docs/references/ios-screen-capture.md)。所以 App 里写明了，停了也说原因。
  - 内存约 50 MB（大家都这么说，苹果没公开写过）。只碰声音，离得远。
  - 有的 App 没声音。【苹果】["ReplayKit is incompatible with AVPlayer content."](https://developer.apple.com/documentation/replaykit) 哪些 App 真的没声，各家说法打架，要真机一个个试。
  - 没声音的时候：【苹果】["audio buffers whose samples represent continuous silence"](https://developer.apple.com/documentation/replaykit/rpbroadcastsamplehandler/processsamplebuffer(_:with:))。万一一段都不来，我们每 3 秒发一个空包，电脑不会当成断线。
- 审核（[条款](https://developer.apple.com/app-store/review/guidelines/)，2026-10-16 版）：
  - 2.5.1 "phase out any deprecated features, frameworks or technologies that will no longer be supported in future versions of an OS"：现在能过，以后系统真拿掉就得换。
  - 2.5.14 "Apps must request explicit user consent and provide a clear visual and/or audible indication when recording"：系统弹窗算同意，正在放的时候 App 里一直有「停下」。
  - 2.5.4 后台服务只能用在本来的用途：App 不出声，所以一个后台模式都没声明（第一版写了 `audio`，会被拒，去掉了）。
  - 不用代码替用户按系统那个按钮：有人因为这个被自动审查拒过。我们把系统按钮盖在自己的样子上面，手指真的点到它。

## 2. Media Device 扩展（iOS 27）——没做，值得做

- 【苹果】["Let people stream media from any iOS app to your playback hardware through the media device picker."](https://developer.apple.com/documentation/mediadevice) 电脑会跟 AirPlay 音箱排在同一个列表里，选中以后声音直接去电脑，手机不响，音量键和锁屏都归系统管。
- 怎么做：[Creating a media device extension](https://developer.apple.com/documentation/mediadevice/creating-a-media-device-extension)。扩展里要放一块虚拟声卡，系统把声音写进去。
- **得另做一个 App。** 【苹果】[权限说明](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.media-device-extension)："The container app’s sole purpose must be the delivery and installation of the media device extension."；[开发者协议](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/) 3.3.7(L) 也写了。有人没照做也过了审，但白纸黑字，苹果随时能管。
- 权限 `com.apple.developer.media-device-extension`：【别人】在开发者后台自己登记，不用等批，要付费账号。苹果没写怎么拿。没看到只限欧盟的字样。
- 限制：正在放视频的 App 常被系统踢掉，多数游戏的声音过不来。
- 模拟器里没有这个框架，只能真机。

## 3. ScreenCaptureKit（iOS 27）——试过，不用

第一版的「放 iPhone 声音」是照它写的，这次拿掉了：
- 跟录屏扩展一样锁屏就停，只有 iOS 27 能用，弹窗默认选中的是「仅本 App」，用户得自己改成「整个屏幕」。
- 切到后台还收不收得到，说法不一：[projectM](https://github.com/Coastrnaut/projectm-ios/blob/main/docs/test-reports/t041-lifecycle.md) 真机 53 秒没断，[LensLink](https://github.com/MyNamesEMurray/LensLink/pull/161) 说会被系统停掉。
- 苹果哪天真的拿掉录屏扩展，就换它。要加 `UIBackgroundModes` = `screen-capture` 和 `NSScreenCaptureUsageDescription`。

## 4. 只遥控

离了电脑程序，App 是空的，最可能被问的是 4.2.3 "Your app should work on its own without requiring installation of another app to function"。所以 App 里有演示，不用电脑也能点着看，审核备注里写了怎么进。

## 要真机才知道的

- 一个个 App 试有没有声音：Apple Music、网易云、QQ 音乐、Spotify、YouTube、哔哩哔哩、游戏。
- 手机音量调到最小时，电脑那边还响不响。
- 连着放半小时断不断；自动锁屏会不会把它停掉。
