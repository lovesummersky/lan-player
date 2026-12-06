# LAN Player · 局域网 4K 播放器

一个 Flutter 写的 WebDAV 视频播放器：**片源留在 NAS 上，手机 / 电脑直接串流播放**，不转码、不上传、不依赖任何云服务。

播放内核是 **libmpv**（`media_kit`），所以 4K HEVC / AV1 / HDR、ASS 特效字幕、音轨切换这些它都吃；UI 是纯 Flutter，一套代码跑 Android / iOS / Windows / macOS / Linux。

| 首页 | 文件浏览 | 播放器 |
| --- | --- | --- |
| ![首页](docs/screenshots/home.png) | ![浏览](docs/screenshots/browser.png) | ![播放](docs/screenshots/player.png) |

> 第三张是真的在播：视频通过 HTTP 从 WebDAV 拉流，字幕是同目录的 `.srt` 自动挂上去的。

---

## 功能

**连接**
- 多服务器管理（增 / 删 / 改），配置本地持久化
- 支持 HTTP 与自签名 HTTPS（群晖、威联通默认证书不被信任的情况）
- 添加时「测试连接」，401 / 403 / 404 / 405 都给明确中文提示，不用猜

**浏览**
- 目录逐级浏览，面包屑跳转，返回键回上一级
- 名称 / 大小 / 时间三种排序，列表与网格两种视图
- 当前目录内搜索过滤
- 显示文件大小、修改时间、已看进度
- 长按查看详情、复制直链

**播放**
- 4K 硬解（mpv `hwdec=auto-safe`：Android MediaCodec / iOS VideoToolbox / Windows D3D11）
- **画质标识**：标题下方实时显示 `4K / 2K / 1080P / 720P / SD` 标签 + 分辨率 + 帧率 + HDR + 码率，跟着控制条一起隐藏
- **杜比视界识别**：自己扫容器头的 `dvcC` / `dvvC` 配置记录，标出 `杜比视界 P8` 徽章 + profile / level / 单双层 / 兼容层；P5 这种没有 HDR10 兼容层的会明确告警（见 [docs/杜比视界.md](docs/杜比视界.md)）
- **HDR 动态色调映射**：`tone-mapping=bt.2390` + `hdr-compute-peak=yes`，逐帧按实际峰值压高光，HDR10 / 杜比视界基础层都用这套
- **高质量上采样**：可选开启 `ewa_lanczossharp` 缩放 + 去色带（注意：1080P 不会真的变成 4K，见下方说明）
- 96MB 读缓冲，拖进度条不卡
- 双击左/右快退快进 10 秒，横向拖动精确 seek，右侧上下滑调音量
- 倍速 0.5x–3x、音轨切换、内嵌字幕切换
- **同目录同名字幕自动挂载**（`.srt` / `.ass` / `.vtt` 等），字幕先下载到本地临时目录再交给 libass，绕开 mpv 带鉴权请求头的麻烦
- 播放进度每 5 秒落盘，下次进来问「继续播放 / 从头开始」
- 看完（≥95%）自动清掉记录，不污染「继续观看」
- 当前目录有多集时，播完自动下一集

---

## 快速开始

需要 Flutter 3.24+（本项目在 3.35.4 上验证）。

```bash
flutter pub get
flutter run                 # 接上设备/模拟器直接跑
flutter run -d macos        # 或 windows / linux
```

打包：

```bash
flutter build apk --release --split-per-abi    # Android，产物在 build/app/outputs/flutter-apk/
flutter build ios --release                    # iOS，需 Xcode + 开发者账号签名
tool/build_ios.sh --unsigned                   # 或者用脚本直接出 ipa（只能在 macOS 上跑）
flutter build windows --release
flutter build macos --release
flutter build linux --release                  # Linux 需先装 libmpv-dev
```

**Linux 额外依赖**（只有桌面 Linux 需要，移动端和 Win/macOS 自带）：

```bash
sudo apt install libmpv-dev mpv
```

### 发布签名

`flutter build apk --release` 优先读 `android/key.properties` + 对应的 jks：

```properties
storePassword=你的密码
keyPassword=你的密码
keyAlias=lanplayer
storeFile=lan-player-release.jks
```

**证书和密码不在仓库里**（`android/key.properties`、`*.jks` 都在 `.gitignore` 里）——私钥进了公开仓库，别人就能签出「看起来是你发的」APK。克隆下来自己生成一份就行：

```bash
keytool -genkey -v -keystore android/app/lan-player-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 -alias lanplayer
```

没有 `key.properties` 时构建会自动退回 debug 签名，照样能装，只是不能覆盖升级已发布的正式包。

> 注意 `android/gradle.properties` 里把 Gradle 堆内存压到了 3G。默认模板的 `-Xmx8G` 在 8G 内存的容器 / 小内存机器上会被 OOM Killer 干掉，构建直接报「Gradle build daemon disappeared」。

**不想装环境？** 仓库自带 GitHub Actions（`.github/workflows/build-apk.yml`），推到 GitHub 后 Actions 里直接下 APK。

### iPhone / iPad 的 ipa

ipa 必须由 macOS + Xcode 产出，Linux / Windows 上没有任何替代方案。仓库里已经把 iOS 侧配好了，拿到 Mac 之后跑一条命令：

```bash
tool/build_ios.sh --unsigned              # 未签名 ipa，用 Sideloadly 自签安装（免费 Apple ID，7 天有效）
tool/build_ios.sh --method ad-hoc         # 签好名，装自己登记的设备（需付费账号）
tool/build_ios.sh --method app-store      # 给 TestFlight / 上架
```

没 Mac 的话用 `.github/workflows/build-ios.yml`：推到 GitHub → Actions → `Build IPA` → 下 artifact，同样是未签名 ipa，Windows 上用 Sideloadly 也能签着装。

完整步骤、签名概念、常见报错见 [docs/iOS打包.md](docs/iOS打包.md)。

---

## 怎么连上你的 NAS

| 服务 | 地址填法 | 说明 |
| --- | --- | --- |
| 群晖 DSM | `http://192.168.1.10:5005` | 套件中心装「WebDAV Server」，端口 5005/5006 |
| 威联通 QTS | `http://192.168.1.10:5005` | 控制台 → 应用服务 → Web 服务器 → WebDAV |
| Alist | `http://192.168.1.10:5244/dav` | 注意要带 `/dav` 后缀 |
| nginx-dav | `http://192.168.1.10/dav` | `dav_methods PUT DELETE MKCOL COPY MOVE;` |
| Windows | `http://192.168.1.10:8080` | 用 `wsgidav` 之类起一个，IIS 的 WebDAV 默认只读且限制多 |

> 地址可以只写 `192.168.1.10:5005`，程序会自动补 `http://`。子路径（如 `/dav`）会被正确识别，中文目录名也会按 UTF-8 正确解码。

**连不上先排查这三点**：手机和 NAS 是否同一网段、NAS 防火墙是否放行端口、WebDAV 服务是否真的开了（浏览器访问该地址应返回 401 或目录列表，而不是 404）。

### 自检脚本：确认服务器真的能读写

不想在 app 里瞎试？直接跑这个（会真的连服务器）：

```bash
WEBDAV_TEST_URL=http://192.168.1.10:5005 \
WEBDAV_TEST_USER=admin WEBDAV_TEST_PASS=你的密码 \
flutter test test/webdav_live_test.dart
```

它逐项检查：PROPFIND 握手、目录排序、子目录、404 报错、中文文件名取内容、**Range 请求（决定能不能拖进度条）**、Basic 认证、错误密码是否报 401、子路径当根地址、地址漏写 `http://`。

不传 `WEBDAV_TEST_USER/PASS` 就是匿名访问。想测「非 WebDAV 地址」的报错，再加 `WEBDAV_TEST_PLAIN_URL=http://127.0.0.1:8090`。


---

## 4K 能不能播，取决于三件事

1. **解码**：libmpv 走硬解，H.265/HEVC 10bit、AV1、VP9 基本通吃。但老设备（比如 2018 年前的电视盒子芯片）没有 HEVC 硬解，软解 4K 会掉帧——这不是播放器的问题。
2. **带宽**：4K 原盘码率 60–100 Mbps，Wi-Fi 5 实测跑不满，建议**有线千兆或 Wi-Fi 6**。5GHz 下 4K 重编码（15–25 Mbps）没问题。
3. **HDR**：mpv 会把 HDR 正确输出给支持的屏幕；不支持的屏幕会做色调映射（tonemap），颜色会比原片灰一点，属正常。
4. **杜比视界**：P7 / P8 能正常看（基础层就是 HDR10），P5 会偏色 —— 这是内核限制，详见下节。

---

## 杜比视界：能做什么、做不到什么

先说结论：**认得出、P7 / P8 画面正确、P5 放不了。**

杜比视界是「一条普通视频 + 一层动态元数据（RPU）」。基础层是什么，决定了不支持 DV 的设备能不能看：

| Profile | 基础层 | 不支持 DV 时 |
| --- | --- | --- |
| 5 | IPT-PQ | ❌ 颜色发紫 / 发绿，没法看 |
| 7 / 8.1 | HDR10 | ✅ 正常，只是少逐帧亮度映射 |
| 8.4 | HLG | ✅ 正常 |

App 做的事：

- **自己认片源**。打包的 libmpv（v0.36 系列）还没有 `dolby-vision-profile` 属性，问不出来。所以播放开始时用 `Range` 请求读文件头 3MB，扫 MP4 的 `dvcC` / `dvvC` box、MKV 的 `BlockAddIDType`，解析出 profile / level / 单双层 / 兼容层 ID。服务器不认 `Range` 回整个文件时，读到 3MB 主动断开，不会把整部片拖下来。
- **标出来**。标题下方金色徽章 `杜比视界 P8`，P5 是橙色 + 叹号；画质面板里有 profile / level / 兼容层明细；列表长按「详情」也能看。
- **色调映射按 bt.2390 走**，P7 / P8 的 HDR10 基础层在 SDR 屏上比默认的固定峰值好看得多。

做不到的部分，以及为什么：

> 杜比视界的动态元数据要靠 libplacebo 处理（mpv 里是 `vo=gpu-next`）。而打包的 libmpv 编译参数是 `-Dlibplacebo=disabled` —— `gpu-next` 这段代码压根没进二进制。media_kit 在移动端固定 `vo=gpu`（OpenGL ES），桌面端固定 `vo=libmpv`，都不过 libplacebo。

要真解 RPU 只有两条路：换一个带 libplacebo 的 libmpv（自编译 mpv + libplacebo + shaderc，还得重新对 Flutter 纹理链路，没法在无真机的情况下验证），或者换播放后端接系统 DV 解码器（等于重写播放页）。都不在这次范围内。

拿到偏色的 P5 片源，实际可行的办法：**找 P8 版本**，或者**交给电视 / 盒子的 DV 解码器放**。细节和自查命令见 [`docs/杜比视界.md`](docs/杜比视界.md)。

---

## 工程结构

```
lib/
├── main.dart                 # MediaKit 初始化 + 启动
├── app.dart                  # MaterialApp + Provider
├── core/
│   ├── theme.dart            # 暗色主题
│   ├── format.dart           # 字节/时长/日期格式化
│   ├── dolby_vision.dart     # 杜比视界识别（容器头扫描 + 兼容性判断）
│   └── video_formats.dart    # 扩展名判定
├── data/
│   ├── server_config.dart    # 服务器配置模型（含 URL 归一化）
│   ├── webdav_entry.dart     # 目录条目模型
│   ├── webdav_parser.dart    # PROPFIND XML 解析（纯函数，可单测）
│   ├── webdav_client.dart    # PROPFIND / GET / 鉴权 / 错误映射
│   ├── history_entry.dart    # 播放记录
│   └── app_store.dart        # ChangeNotifier 全局状态 + 持久化
└── ui/
    ├── home_page.dart        # 服务器列表 + 继续观看
    ├── server_edit_page.dart # 添加/编辑 + 测试连接
    ├── browser_page.dart     # 文件浏览
    └── player_page.dart      # 播放器
```

**为什么 WebDAV 自己写而不用现成包**：`webdav_client` 这类包对 `href` 的解析假设太强——群晖返回 `/dav/xxx/`，Alist 返回绝对 URL，Apache 返回带端口的完整地址，还有的服务器用 `d:` 而不是 `D:` 前缀。这里统一按 XML 的 `localName` 匹配，忽略命名空间前缀，再把 href 归一到相对路径，兼容性明显更好。

---

## 技术选型

| 需求 | 选型 | 理由 |
| --- | --- | --- |
| 播放内核 | [media_kit](https://github.com/media-kit/media-kit)（libmpv） | 跨平台一致，格式覆盖最全，硬解和字幕渲染都是 mpv 现成的能力 |
| 状态管理 | provider + ChangeNotifier | 状态量小，没必要上 Riverpod/BLoC |
| WebDAV | 自己实现（http + xml） | 见上，兼容性优先 |
| 持久化 | shared_preferences | 只有两份 JSON，杀鸡不用牛刀 |

参考的同类项目：[media_kit 官方示例](https://github.com/media-kit/media-kit/tree/main/examples/video_player)、[mpv](https://github.com/mpv-player/mpv)、[Just Player](https://github.com/moneytoo/Player)（Android 端的交互参考）。

---

## 验证情况

不是「能编译就算完」，下面这些是真跑过的：

| 项目 | 结果 |
| --- | --- |
| `flutter analyze` | No issues found |
| `flutter test` | 63 个离线单测（10 解析 + 11 诊断回归 + 26 画质解析 + 16 杜比视界解析）全通过；10 个真机自检在没配 `WEBDAV_TEST_URL` 时自动跳过，不会让 CI 变红 |
| `flutter build linux --release` | 构建通过 |
| 端到端联调 | 起本地 WebDAV 服务（匿名 + Basic 认证两套）→ 添加服务器 → 测试连接成功 → 浏览中文目录 → 播放测试片 → 外挂字幕自动挂载 → 进度落盘 → 「继续观看」显示 57% |
| 中文子路径 | baseUrl 填 `http://IP:8080/%E7%94%B5%E5%BD%B1` 能正常列目录并播放 |
| HTTPS 自签名 | 起带自签证书的 WebDAV → 不开开关报「证书校验失败」→ 打开开关后正常列目录、拉流、挂字幕 |
| 画质标识 | 4K 测试片显示 `4K` 紫标 + `3840×2160 · 30 fps`；1080P 测试片显示白标 + `1920×1080 · 23.98 fps · 11.5 Mbps` |
| 杜比视界识别 | 16 个单测：P5 / P7 / P8.1 / P8.4 / Level 13 的解析、假标记与载荷截断的误判防护、真起 HTTP 服务验证「头扫不到就扫尾」和缓存；`readRange` 另有 3 个单测，含「服务器不认 Range 时读到上限就断开」 |

联调过程中修掉的真 Bug：
- 首页把普通 `SizedBox` 直接塞进 `CustomScrollView` 的 slivers 列表，运行时抛 `RenderConstrainedBox is not a subtype of RenderSliver`
- 添加服务器后没写 `shared_preferences`，重启就丢配置
- 目录 href 带尾斜杠导致路径变成 `/电影/`，拼 URL 会多一条斜杠
- 「看完」判定用固定 10 秒，短片会被误判成已看完
- `Uri.path` 返回的是 percent-encoded 路径，`baseUrl` 带中文子目录时前缀剥离失效（目录看着是空的）
- **`允许自签名证书` 只放行了 Dart 的 HTTP 客户端，mpv 仍然自己校验证书** —— 表现为「连接测试成功、目录能列，一点播放就黑屏」
- **http 被 301 跳到 https 时报「不是 WebDAV 响应」** —— Dart 跟随 301 会把 PROPFIND 降级成 GET，拿回 HTML。现在跨协议重定向直接提示改成 https
- **请求没带 User-Agent**，Windows IIS 的 WebDAV 会回 404，看着像路径不存在

连不上时先看 [`docs/连接排查.md`](docs/连接排查.md)，按提示文字对号入座。

---

## 关于「把 1080P 提升到 4K」

**做不到，任何播放器都做不到。** 1080P 一帧只有 1920×1080 个像素，放大到 3840×2160 需要多出 3 倍的像素，这些像素只能靠插值猜出来，不会凭空长出真实细节。宣传「AI 超分到 4K」的软件，本质是用模型猜纹理，猜得好看但仍是猜。

这个 app 提供的是**高质量放大**，不是超分：

| | 默认 | 开启「高质量上采样」 |
|---|---|---|
| 缩放算法 | bilinear（双线性，糊） | ewa_lanczossharp（锐利，接近传统视频处理器的 Lanczos） |
| 色度 | bilinear | ewa_lanczossharp |
| 降采样 | linear | correct-downscaling + mitchell |
| 去色带 | 关 | deband 开 |
| GPU 负载 | 低 | 明显上升，低端机可能掉帧 |

**在 4K 屏上放大 1080P 时差别肉眼可见**：文字边缘、头发丝、织物纹理都会清楚不少。但画面本身的细节上限还是 1080P。

开启方式：播放器右下角 `HD` 图标 → 打开「高质量上采样」。开启后顶部画质行会多一个小图标。

> 如果你想要真正的 4K，只有一条路：换 4K 片源。原盘 4K 一般 50–100 Mbps，压制版 15–30 Mbps，这个 app 都能直接拉。

---

## 已知限制

- **字幕编码**：mpv/libass 对 GBK 编码的 `.srt` 支持不好，中文会乱码。用 UTF-8 保存，或先转码：`iconv -f gbk -t utf-8 a.srt > b.srt`。
- **密码只做了 base64 混淆**，没加密。要更安全可以换 `flutter_secure_storage`（Keychain / Keystore）。
- **没有缩略图**：WebDAV 没有取帧接口，硬做要本地解码，成本太高。
- **iOS 后台播放**未配置 `UIBackgroundModes`，锁屏会暂停。
- **iOS 版没有实机验证过**：当前构建环境是 Linux，没有 Xcode，`tool/build_ios.sh` 只做了静态校验。首次在 Mac 上编译如果报错，多半是签名或 CocoaPods 版本问题，按 [docs/iOS打包.md](docs/iOS打包.md) 的报错表处理。
- **不支持 WebDAV 直链分享**：链接需要带 Basic Auth 头，浏览器直接打开会 401（app 内播放没问题）。
- 大文件（>20GB 的原盘 ISO）拖动进度条依赖服务端支持 `Range` 请求，群晖/Alist 都支持，个别简易实现不支持。

---

## License

MIT。随便改，随便发。
