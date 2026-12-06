#!/usr/bin/env bash
#
# 打 iPhone / iPad 的 ipa 包。
#
#   tool/build_ios.sh --unsigned        # 不出签名，产出一个可以交给 Sideloadly / AltStore 自签的 ipa
#   tool/build_ios.sh                   # 用 Xcode 里的开发者账号签名，导出 ad-hoc（装自己设备）
#   tool/build_ios.sh --method app-store   # 导出给 TestFlight / App Store
#
# 只能在 macOS 上跑：ipa 里的二进制是 arm64 的 iOS 可执行文件 + 签名，
# 这两样都只能由 Xcode 产出，Linux / Windows 上没有替代方案。
#
# 环境要求：
#   - macOS 13+，Xcode 15+（xcode-select --install 之后还要在 Xcode 里装一次 iOS 平台）
#   - CocoaPods：sudo gem install cocoapods（或 brew install cocoapods）
#   - Flutter 3.35.x，且 `flutter doctor` 的 iOS toolchain 是绿的

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

METHOD="ad-hoc"
UNSIGNED=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --unsigned) UNSIGNED=1; shift ;;
    --method)
      METHOD="${2:?--method 后面要跟 app-store / ad-hoc / development / enterprise}"
      case "$METHOD" in
        app-store|ad-hoc|development|enterprise) ;;
        *) echo "--method 只认 app-store / ad-hoc / development / enterprise，收到：$METHOD" >&2; exit 2 ;;
      esac
      shift 2 ;;
    -h|--help) awk 'NR==1{next} /^#/{print; next} {exit}' "$0"; exit 0 ;;
    *) echo "未知参数：$1（--unsigned / --method app-store|ad-hoc|development|enterprise）" >&2; exit 2 ;;
  esac
done

VERSION="$(grep -E '^version:' pubspec.yaml | awk '{print $2}' | cut -d+ -f1)"
NAME="LANPlayer-${VERSION}-ios"

say() { printf '\033[36m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31m错误：\033[0m %s\n' "$*" >&2; exit 1; }

# ---------- 环境自检 ----------
[[ "$(uname -s)" == "Darwin" ]] || die "iOS 包只能在 macOS 上打，当前是 $(uname -s)。见 docs/iOS打包.md 里的 CI 方案。"

command -v xcodebuild >/dev/null 2>&1 || die "找不到 xcodebuild，先装 Xcode 并执行 sudo xcode-select -s /Applications/Xcode.app"
command -v pod >/dev/null 2>&1 || die "找不到 CocoaPods，执行 sudo gem install cocoapods 或 brew install cocoapods"
command -v flutter >/dev/null 2>&1 || die "找不到 flutter，确认 PATH 里有 Flutter SDK"

xcodebuild -version | head -1
pod --version | sed 's/^/CocoaPods /'
say "目标版本 ${VERSION}，签名方式 $([[ $UNSIGNED -eq 1 ]] && echo '未签名' || echo "$METHOD")"

# ---------- 依赖 ----------
say "拉取 Dart 依赖"
flutter pub get

# Pods 交给 flutter build ios 自己处理（内部会跑 pod install）。
# 它会在这一步从 GitHub 下 libmpv 的 xcframework（约 20MB），第一次会慢一点，
# 失败多半是网络问题，重跑一次通常就好。
mkdir -p dist

# ---------- 构建 ----------
if [[ $UNSIGNED -eq 1 ]]; then
  say "编译（不签名）"
  flutter build ios --release --no-codesign

  APP="build/ios/iphoneos/Runner.app"
  [[ -d "$APP" ]] || die "没找到 $APP，编译没成功"

  say "打包成 ipa"
  rm -rf build/ios/iphoneos/Payload
  mkdir -p build/ios/iphoneos/Payload
  cp -R "$APP" build/ios/iphoneos/Payload/
  rm -f "dist/${NAME}-unsigned.ipa"
  (cd build/ios/iphoneos && zip -qry "${ROOT}/dist/${NAME}-unsigned.ipa" Payload)
  rm -rf build/ios/iphoneos/Payload

  OUT="dist/${NAME}-unsigned.ipa"
else
  say "编译并导出（$METHOD）"
  # --export-method 对应 Xcode 的 signing method：
  #   development → 装自己登记过的设备（免费账号只支持这个）
  #   ad-hoc      → 打包给已登记的 100 台设备
  #   app-store   → TestFlight / 上架
  flutter build ipa --release --export-method "$METHOD"

  SRC="$(ls -t build/ios/ipa/*.ipa 2>/dev/null | head -1 || true)"
  [[ -n "$SRC" ]] || die "没生成 ipa，检查 Xcode 的 Signing & Capabilities 里 Team 是否选好"
  OUT="dist/${NAME}.ipa"
  cp "$SRC" "$OUT"
fi

SIZE="$(du -h "$OUT" | cut -f1)"
say "完成：$OUT（$SIZE）"
cat <<EOF

下一步：
  - 未签名 ipa → 用 Sideloadly / AltStore 注入自己的 Apple ID 后安装（7 天要重签一次）
  - ad-hoc ipa  → 直接在 Finder / Apple Configurator 里拖进已登记的设备
  - app-store   → Transporter 上传，然后 TestFlight 分发

首次打开会弹「LAN Player 想要查找并连接到本地网络上的设备」，必须点允许，
否则列表能出来但一点播放就失败。
EOF
