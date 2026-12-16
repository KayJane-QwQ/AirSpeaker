# WinAirAudio & AirSpeaker — Windows 到 iPad 低延迟 Wi-Fi 无线音响

把 Windows 电脑的实时系统音频通过局域网 Wi-Fi 低延迟传输到 iPad，让 iPad 变成无线音响。
同一套 Windows 发送端同时支持：
- **网页版（iPad Safari 即开即用，零安装）**
- **原生 iPad App（Swift + AVAudioEngine + UDP，支持锁屏/后台播放，延迟更低）**

---

## 1. 立即体验（Windows + iPad 网页版）

1. 双击根目录的 `start.bat`（或在 `windows-sender` 目录执行 `dotnet run -c Release`）。
2. 如果 Windows 防火墙弹窗，请勾选**专用网络**并点击**允许访问**（需放行 TCP `8080` 与 UDP `5555/5556`）。
3. 控制台会打印类似 `http://192.168.1.100:8080` 的地址。
4. 用同一 Wi-Fi 下的 iPad 打开 Safari 访问该地址，点击**开始接收**即可出声。

---

## 2. 编译并安装原生 iPad App（AirSpeaker）

### 方式 A：没有 Mac（推荐，免费使用 GitHub Actions）
1. 把本文件夹推送到你的 GitHub 仓库。
2. 打开仓库的 **Actions** -> 选择 **Build iPad IPA (AirSpeaker)** -> 点击 **Run workflow**。
3. 等待约 2~3 分钟编译完成后，下载产物 `AirSpeaker-unsigned-ipa` 并解压得到 `AirSpeaker-unsigned.ipa`。
4. 用 **SideStore**（推荐，后续可在 iPad 上无线一键续签）或 **Sideloadly** 将 `.ipa` 安装到 iPad。

### 方式 B：有 Mac + Xcode
```bash
cd ipad-app
brew install xcodegen
xcodegen generate
open AirSpeaker.xcodeproj
```
在 Xcode 中选择你的 Apple ID 团队并直接运行到 iPad 即可。

---

## 3. 端口与协议说明

| 端口 | 协议 | 用途 |
| --- | --- | --- |
| `8080` | TCP (HTTP + WS) | 网页版接收端页面与 PCM WebSocket 音频流 |
| `5555` | UDP | 原生 iPad App 音频流（48kHz / 16-bit 立体声 PCM，5ms 分包） |
| `5556` | UDP 广播 | 局域网自动发现 Windows 主机 |
