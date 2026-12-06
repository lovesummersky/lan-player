# 变更记录

版本号跟着 `pubspec.yaml` 的 `version` 走（`1.0.3+4` 里的 `+4` 是 Android 的 versionCode）。

## 1.0.3

**杜比视界：认得出来，P7 / P8 画面正确，P5 会偏色。**

新增
- `lib/core/dolby_vision.dart`：用 HTTP Range 读文件头 3MB（扫不到再读文件尾 4MB），找 MP4 的 `dvcC` / `dvvC` box、MKV 的 `BlockAddIDType`，解析 24 字节的 DolbyVisionConfigurationRecord（profile / level / BL / EL / RPU / 兼容层 ID），按路径缓存。
- `WebDavClient.readRange()` / `readTail()`：只取文件的一段。服务器不认 `Range` 回 200 时读到上限就断开（不会把整部片拖下来）；服务器收下 Range 却不发数据时有 15 秒空闲超时兜底。
- 播放器：标题下金色 `杜比视界 P8` 徽章，P5 是橙色 + 叹号；画质面板增加 `杜比视界` / `兼容层` 两行和一段说明；文件列表长按详情也能看到。
- 画质面板新增「HDR 动态色调映射」开关，默认开：`tone-mapping=bt.2390` + `hdr-compute-peak=yes`。
- `docs/杜比视界.md`：三种 profile 的区别、为什么解不了动态元数据、P5 片源怎么办、自查命令。

iOS 打包（不涉及 App 代码改动）
- 新增 `ios/Podfile`：把 `platform :ios` 显式钉在 13.0（官方模板里这行是注释状态，CocoaPods 靠工程推断版本，显式写出来更稳）。
- `Info.plist` 补 `ITSAppUsesNonExemptEncryption = false`，省掉 TestFlight 每次问出口合规。
- `tool/build_ios.sh`：macOS 上一键出 ipa，支持未签名 / ad-hoc / app-store 三种方式。
- `.github/workflows/build-ios.yml`：没有 Mac 也能在 GitHub 的 macOS 机器上出未签名 ipa。
- `docs/iOS打包.md`：三条路线对比、签名流程、iOS 上本地网络权限等坑、常见报错表。

变更
- 杜比视界探测挪到首帧出来之后再做，避免 3MB 读流和起播缓冲抢带宽。
- 修复 macOS / iOS 上连不上服务器时提示不对：`ECONNREFUSED` 在 BSD 是 errno 61（Linux 是 111），之前只认 111，用户看到的是「Connection refused」而不是「端口可能写错」。60 / 65 / 51 三个 BSD errno 一并补上。
- 修复 iOS 编译失败：`volume_controller` 3.4.2+ 用了 Flutter 3.36 才有的 Scene API，而工程锁在 3.35.4。用 `dependency_overrides` 钉到 3.4.1。

已知限制
- 打包的 libmpv 编译参数含 `-Dlibplacebo=disabled`，没有 `vo=gpu-next`，解不了 DV 动态元数据。P5 片源颜色会偏，这是内核层面的限制。

## 1.0.2

- 画质标识：标题下显示 `4K` / `1080P` 等标签 + 分辨率 + 帧率 + HDR + 码率，跟控制条一起淡出。
- 画质面板：右下角 HD 图标，显示完整参数 + 高质量上采样开关。
- 高质量上采样：`ewa_lanczossharp` + deband。
- 修复 `video-bitrate` 单位（bit/s 被当成 kbit/s，显示成「6261 Mbps」）。

## 1.0.1

- 修复 mpv 不认自签名证书（`tls-verify=no`）：之前是「连接测试成功、目录能列，一点播放就黑屏」。
- 修复 http 被 301 跳到 https 时报「不是 WebDAV 响应」。
- 请求固定带 User-Agent（Windows IIS 的 WebDAV 会拒绝 Dart 默认 UA）。
- 网络错误按 errno 分类给中文提示。
- 「测试连接」显示根目录条目数。
