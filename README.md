# AirSpeaker 1.2 — iPad 无线音响与电脑麦克风

把 Windows 电脑的实时系统音频通过局域网 Wi-Fi 低延迟传输到 iPad，让 iPad 变成无线音响。
同一套 Windows 发送端同时支持：
- **网页版（iPad Safari 即开即用，零安装）**
- **原生 iPad App（Swift + AVAudioEngine + UDP，支持锁屏/后台播放，另有前台麦克风模式）**

仅在可信的专用局域网使用。设备列表按 IP 保存，不是身份验证。音频和控制消息未加密，不要将端口映射到公网。

---

## 1. 立即体验（Windows + iPad 网页版）

1. 有编译产物时，先从托盘完全退出旧版，再双击 `start.bat`。从源码构建需要 Windows、.NET 8 SDK 8.0.425 或兼容更新版、Rust stable MSVC（1.88+）及 Visual Studio C++ 构建工具和 Windows SDK。在 `windows-sender` 目录执行 `dotnet run -c Release`，会自动构建并复制 `airspeaker.dll`。
2. 如果 Windows 防火墙弹窗，请勾选**专用网络**并点击**允许访问**（需放行 TCP `8080` 与 UDP `5555/5556`）。
3. 在 WinAirAudio 窗口复制类似 `http://192.168.1.100:8080` 的地址。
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
项目默认关闭代码签名。直接安装到真机需在本地启用签名、选择开发团队和可用的 Bundle ID。

---

## 3. 用 iPad 给 Windows 当麦克风

1. 安装 [VB-CABLE 官方虚拟音频线](https://vb-audio.com/Cable/)，按驱动提示重启。在 Windows 声音设置中保留正常的耳机或扬声器为默认播放设备。
2. 在新版 WinAirAudio 中刷新设备，在 **iPad 麦克风** 下选择 **CABLE Input**。不要把它设为系统音频采集源。
3. 原生 App 连上电脑后，打开「用作电脑麦克风」并允许录音。电脑端同一时间仅接收一台设备，关闭推流也能单独使用麦克风。
4. 在 Windows 录音机或会议软件把麦克风设为 **CABLE Output**，说话确认电平变化。关闭 iPad 开关后，确认电平归零、扬声器恢复。

麦克风默认关闭，不会自动重开。防止回声，发送语音期间 iPad 暂停本机播放；关闭麦克风、断开、锁屏或切到后台会停止录音。电脑端可从托盘关闭接收。Safari 版只接收音频，不录音。

## 4. 端口与协议说明

| 端口 | 协议 | 用途 |
| --- | --- | --- |
| `8080` | TCP (HTTP + WS) | 网页版接收端页面与 PCM WebSocket 音频流 |
| `5555` | UDP | Windows → iPad `WAA1`：48 kHz PCM16LE 立体声、5 ms；iPad → Windows `MIC1`：48 kHz PCM16LE 单声道、10 ms |
| `5556` | UDP 广播 | 局域网自动发现 Windows 主机 |

Windows 的 Rust 核心用 WASAPI 采集，经过有界队列交给网络线程发送。WPF 负责控制、局域网发现和网页服务。原有 `HELLO|名称`、`ACK`、`BYE` 和 16 字节 `WAA1` 包头不变。麦克风用同一 UDP 端点发送 `MIC?`，仅在收到 `MIC+` 时启动；`MIC-` 表示不可用。每秒续约，`MIC!` 释放。`MIC1` 后跟 32 位小端序号和 960 字节音频。续约失败时 iPad 自动停止，不会向旧版发送语音。

## 5. 验证

- `cargo test --locked --manifest-path audio-core/Cargo.toml`：切帧、静音、增益、序号回绕、本机 UDP 收发及麦克风控制。
- macOS 下进入 `ipad-app`，执行 `swiftc AirSpeaker/MicEncoder.swift Tests/MicEncoderTest.swift -o /tmp/airspeaker-mic-test && /tmp/airspeaker-mic-test`，验证不同采样率和回调边界下的麦克风分包。
