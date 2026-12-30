# 产品页头部横幅（Product Page Header）

App Store 产品页顶部宣传横幅，覆盖 App 支持的全部 **13 种语言**（ar de en es fr ja ko ms pt th vi zh-Hans zh-Hant），与 `DualMirrorRecorder/Localization.swift` 的 `splashWordmark` / `splashTagline` 文案同源。

## 规格

- 尺寸 **3840 × 1646 px**（21:9），PNG **无 alpha**
- 安全区内容锁：`left:1097px; top:493px; width:1646px; height:661px`（Apple 艺术安全区）
- 仅 iOS 27+ 用户可见；走 ASC 网页端「素材库 → 产品页头部横幅」按语言上传，有独立素材审核，不影响版本提审状态（无公开 API）

## 文件

- `banner_<locale>.html` × 13：各语言母版；`zh-Hans` / `zh-Hant` / `en-US` 为独立母版，其余 10 个由 `gen_banners.js` 从 `en-US` 派生
- `assets/icon.png`：App 图标（HTML 引用）
- `png/header-banner-<locale>-3840x1646.png` × 13：最终渲染成品

## 13 语言副标语（源自 splashTagline）

| locale | tagline |
| --- | --- |
| zh-Hans | 前后双摄 · 同录同拍 |
| zh-Hant | 前後雙攝 · 同錄同拍 |
| en-US | Dual-camera video and photos. |
| ja | 前後カメラ同時録画・分割画面 |
| ko | 전후면 동시 녹화 · 분할 화면 |
| de-DE | Dualkamera · Splitscreen · Vlog |
| fr-FR | Caméras avant et arrière · Vlog |
| es-ES | Cámara frontal y trasera · Vlog |
| pt-BR | Câmera frontal e traseira · 4K |
| ar-SA | كاميرا أمامية وخلفية · تسجيل متزامن |
| vi | Quay video và chụp ảnh hai camera cùng lúc. |
| ms | Video dan foto dengan dua kamera serentak. |
| th | กล้องหน้า-หลัง บันทึกวิดีโอและถ่ายภาพพร้อมกัน |

vi / ms / th 文案与 App 内置译文一致（Localization.swift `splashTagline`），泰语使用 Thonburi 字体栈。

## 重新生成

```bash
cd promo/banner
node gen_banners.js          # 派生 10 个语言 HTML
"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
  --headless=new --user-data-dir=/tmp/chrome-banner-prof --hide-scrollbars \
  --force-device-scale-factor=1 --allow-file-access-from-files \
  --window-size=3840,1646 --screenshot=png/header-banner-<locale>-3840x1646.png \
  "file://$PWD/banner_<locale>.html" --virtual-time-budget=4000
```

渲染后用 `sips -g pixelWidth -g pixelHeight -g hasAlpha` 校验 3840×1646 / 无 alpha，并目视检查文字（泰文声调符号、越南语变音符号）完整无裁切。
