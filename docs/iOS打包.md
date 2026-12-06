# 打包 iPhone / iPad 版本（ipa）

## 先说结论

**ipa 没法在这台机器上产出。** 不是配置没写，是物理上做不到：

| 需要的东西 | 为什么必须有 | Linux 上有没有 |
| --- | --- | --- |
| Xcode + iOS SDK | 把 Dart / Objective-C 编成 arm64 的 iOS 可执行文件 | ❌ 只有 Apple 授权 macOS 运行 |
| `codesign` | 给二进制签名，iOS 只认签过名的包 | ❌ 同上 |
| CocoaPods + Xcode 工程 | media_kit 的 libmpv 是 `.xcframework`，要靠 Xcode 链进去 | ⚠️ 能装，但没有 Xcode 就编不了 |

所以路线只有三条：**借一台 Mac、借 GitHub 的 Mac、租一台云 Mac**。工程侧我已经按 iOS 的要求配好了（Podfile、Info.plist 权限、签名占位、一键脚本、CI），你拿到 Mac 之后基本是「跑一条命令」的事。

---

## 三条路怎么选

| | 成本 | 出什么 | 适合谁 |
| --- | --- | --- | --- |
| **A. 自己的 Mac** | 0 元（免费 Apple ID）或 688 元/年（开发者账号） | 直接装到真机 / ipa / TestFlight | 手边有 Mac 的人，首选 |
| **B. GitHub Actions** | 公开仓库免费，私有仓库按 macOS 10 倍时长计费 | 未签名 ipa，自己用 Sideloadly 签 | 没有 Mac，只想装自己设备 |
| **C. 云 Mac 按小时租** | 约 1–3 元/小时 | 同 A | 只想出一次包，不想买设备 |

**没有 Mac 又想长期用 → 走 B。** 未签名 ipa + Sideloadly（Windows 也能跑）是最现实的路子，代价是免费 Apple ID 签的包 **7 天过期**，到期要连电脑重签一次。

---

## 路线 A：自己的 Mac

### 1. 装环境（只做一次）

```bash
# Xcode 从 App Store 装（约 10GB），装完必须跑一次：
sudo xcode-select -s /Applications/Xcode.app
sudo xcodebuild -license accept
xcodebuild -runFirstLaunch          # 装 iOS 平台组件，漏了这步编译会报 SDK not found

# CocoaPods
sudo gem install cocoapods
# 或者：brew install cocoapods

# 验证，iOS toolchain 那几行要是绿的
flutter doctor -v
```

### 2. 签名

打开 `ios/Runner.xcworkspace`（**不是** `.xcodeproj`），选中 `Runner` target → `Signing & Capabilities`：

- 勾 `Automatically manage signing`
- `Team` 选你的 Apple ID（免费账号也行，Xcode → Settings → Accounts 里先登录）
- 如果 `com.lanplayer.webdavPlayer` 这个 Bundle ID 被别人占了，改成 `com.你的名字.lanplayer`

免费 Apple ID 的限制：**有效期 7 天、最多 3 个 App、不能上架、不能用 TestFlight**。付费账号（688 元/年）没有这些限制。

### 3. 出包

```bash
# 未签名 ipa（交给 Sideloadly 签）
tool/build_ios.sh --unsigned

# 签好名的 ipa，装自己登记的设备（需要付费账号 + 设备 UDID 已登记）
tool/build_ios.sh --method ad-hoc

# 给 TestFlight / 上架
tool/build_ios.sh --method app-store
```

产物落在 `dist/LANPlayer-1.0.3-ios*.ipa`。脚本会自己跑 `pub get` → `pod install` → 编译 → 打包，中间任何一步失败都会明确告诉你缺什么。

> 只想快速试一下，其实不用出 ipa：Xcode 里选你的 iPhone，直接 `flutter run --release` 就跑起来了，比打包快得多。

---

## 路线 B：GitHub Actions（没有 Mac 时用这条）

仓库里已经放好了 `.github/workflows/build-ios.yml`，跑在 GitHub 的 macOS 机器上。

1. 把代码推到 GitHub（公开仓库最划算，macOS 机器免费）
2. 仓库页 → `Actions` → 左侧 `Build IPA` → `Run workflow`
3. 等 8–15 分钟（第一次要下 libmpv 的 xcframework，会慢一点）
4. 跑完在页面上点 `lan-player-ipa` 下载，解开就是 `LANPlayer-1.0.3-ios-unsigned.ipa`

### 装到 iPhone / iPad 上

用 [Sideloadly](https://sideloadly.io/)（Windows / macOS 都有）：

1. 数据线连上设备，信任这台电脑
2. 把 ipa 拖进 Sideloadly，`Apple ID` 填自己的，点 Start
3. 输入 Apple ID 密码（会走 Apple 的服务器换一个临时签名，密码只在你本机用）
4. 装完去 **设置 → 通用 → VPN与设备管理**，信任那个开发者证书
5. 打开 App；7 天后闪退就重复第 2 步

AltStore 也能用，好处是同一个 WiFi 下能自动续签，不用每周插线。

---

## 路线 C：云 Mac

MacinCloud、MacStadium、AWS EC2 Mac 实例都行，按小时计费。流程和路线 A 完全一样，只是通过远程桌面操作。租之前确认机器上 Xcode 版本 ≥ 15，不然 Flutter 3.35 编不过。

---

## iOS 上这个 App 的特殊之处

| 点 | 说明 |
| --- | --- |
| **本地网络权限** | 首次打开会弹「想要查找并连接到本地网络上的设备」，**必须允许**。拒绝了不会报错，表现是列表加载不出来 / 一点播放就失败。改回来在 设置 → LAN Player → 本地网络 |
| **明文 HTTP** | `Info.plist` 里 `NSAllowsLocalNetworking` 放行了局域网明文请求，群晖那种 `http://192.168.x.x:5005` 能直连，不用配 HTTPS。注意这只覆盖局域网 / `.local`：换成公网 IP 的明文 HTTP 仍会被 ATS 拦（`NSAllowsArbitraryLoads` 在声明了 `NSAllowsLocalNetworking` 时会被系统忽略），要那样用就得上 HTTPS |
| **Bonjour** | 已声明 `_webdav._tcp` / `_webdavs._tcp`，配合本地网络权限使用 |
| **4K 硬解** | 走 VideoToolbox。A12 及以后的芯片放 4K HEVC 10bit 没问题；更老的机型会退回软解，4K 可能卡 |
| **杜比视界** | iOS 侧和 Android 一样：**能识别 profile，P7 / P8 按 HDR10 兼容层正确播放，P5 偏色**。原因同 Android——media_kit 用的 libmpv 没编 libplacebo，解不了动态元数据。见 [杜比视界.md](杜比视界.md) |
| **后台播放** | 没开 `UIBackgroundModes`，锁屏 / 切后台会暂停。想开的话在 `Info.plist` 加 `UIBackgroundModes → audio`，但上架审核会问用途 |
| **屏幕方向** | iPhone 竖屏 + 左右横屏；iPad 四个方向都支持（iPad 多任务要求） |
| **体积** | libmpv + ffmpeg 的 xcframework 下载约 20MB、解压约 61MB，其中真机 arm64 切片约 21MB；加上 Flutter 引擎，ipa 大致 **25–40MB**（跟 Android 版 30MB 是一个量级）。App Store 上限 4GB，完全够 |

---

## 常见报错

| 报错 | 原因 / 处理 |
| --- | --- |
| `Building for iOS, but the linked framework 'Mpv.xcframework' was built for iOS Simulator` | 选错 destination。命令行用 `flutter build ios`（真机），模拟器用 `flutter build ios --simulator` |
| `platform :ios, '12.0' is not compatible with media_kit...` | Podfile 里 `platform :ios, '13.0'` 被注释掉了。本仓库的 `ios/Podfile` 已经写死 13.0，别删 |
| `Signing for "Runner" requires a development team` | Xcode 里没选 Team，见路线 A 第 2 步 |
| `Could not build module 'Flutter'` | `ios/Flutter/Generated.xcconfig` 是旧的。`rm -rf ios/Flutter/Generated.xcconfig ios/Pods && flutter pub get && cd ios && pod install` |
| `Cannot find type 'FlutterSceneLifeCycleDelegate'` / `no member 'addSceneDelegate'` | `volume_controller` ≥3.4.2 用了 Flutter 3.36+ 的 Scene API，和本工程的 Flutter 3.35.4 不兼容。`pubspec.yaml` 里已用 `dependency_overrides` 钉到 3.4.1，别删那几行 |
| `pod install` 卡在下载 libmpv | 从 GitHub Releases 拉 ~20MB，国内网络容易断。挂代理，或重跑几次（有缓存会续） |
| 装完点开闪退 | 免费账号签名过期（7 天），重签；或设备没在描述文件里登记 |
| 列表出不来，但浏览器能访问 NAS | 本地网络权限被拒了，去设置里打开 |

---

## 我这边验过什么 / 没验过什么

**验过：**
- `Info.plist` 是合法 plist，本地网络权限、ATS、Bonjour、iPad 四方向都在
- `ios/Podfile` 的 Ruby 语法和 `platform :ios, '13.0'` 正确，`IPHONEOS_DEPLOYMENT_TARGET` 与工程里的 13.0 一致
- 工程 Bundle ID `com.lanplayer.webdavPlayer`、`TARGETED_DEVICE_FAMILY = "1,2"`（iPhone + iPad 同一个包）
- `tool/build_ios.sh` 语法通过 `bash -n`，CI 的 YAML 能正常解析
- Dart 侧没有任何只能在 Android 跑的调用（`dart:io` 只用于字幕临时文件，iOS 可用）

**没验过（需要 Mac）：**
- 真机编译能不能一次过——media_kit 的 xcframework 链接、Swift 版本这些只有 Xcode 说了算
- 签名 / 描述文件流程
- 实际 ipa 体积和启动表现

所以第一次跑 `tool/build_ios.sh` 如果报错，把日志贴给我，我按报错改。
