# 云音播放器

第三方客户端，仅供学习。主 App 最低支持 iOS 16.0，灵动岛与锁屏歌词扩展最低支持 iOS 16.1。界面使用 SwiftUI，AVKit 的内嵌图层及逐行位图渲染使用系统 UIKit 桥接。工程没有 SwiftPM、CocoaPods 或第三方 API 中转服务。

## GitHub Actions 一键云打包

将源码包内 CloudLyric/ 的内容提交到 GitHub 仓库默认分支，包含隐藏的 .github 目录。工作流位于 [.github/workflows/ios-package.yml](.github/workflows/ios-package.yml)。进入仓库的 **Actions → iOS 云打包 → Run workflow**，选择以下模式，然后从该次运行的 **Artifacts** 下载 IPA 压缩包。

| 模式 | 用法 |
| --- | --- |
| unsigned（默认） | 无需签名配置。输出包含 Widget 的 iPhone 真机 IPA，供后续签名。iPhone 安装前需要对主 App 和 Widget 签名。 |
| ad-hoc | 使用 Apple Distribution 证书和两份 Ad Hoc 描述文件，导出可用于文件所列注册设备的 IPA。两份描述文件都需要包含目标 iPhone 的 UDID。 |

### 一次性配置 Ad Hoc 签名

在仓库 **Settings → Secrets and variables → Actions → Variables** 中设置 IOS_BUNDLE_ID，例如 com.example.cloudlyric。如果每次手填工作流的 bundle_id，则可以省略这个变量。主 App 和 Widget 的 App ID 分别为该值与该值加 .LyricWidget。

在同一页面的 **Secrets** 中添加以下四项。证书和描述文件均由同一 Apple Team 生成，两份描述文件均选择与 .p12 匹配的 Apple Distribution 证书。工作流从描述文件读取 Team ID。

| Repository Secret | 值 |
| --- | --- |
| IOS_P12_BASE64 | 含证书和私钥的 .p12 文件，Base64 文本 |
| IOS_P12_PASSWORD | .p12 的导出密码 |
| IOS_APP_PROFILE_BASE64 | 主 App 的 Ad Hoc .mobileprovision，Base64 文本 |
| IOS_WIDGET_PROFILE_BASE64 | Widget 的 Ad Hoc .mobileprovision，Base64 文本 |

Windows 可以用下面的 PowerShell 命令把文件的 Base64 复制到剪贴板，再粘贴至对应 Secret。将路径替换成对应的 .p12 或 .mobileprovision 文件。

~~~powershell
Set-Clipboard -Value ([Convert]::ToBase64String([IO.File]::ReadAllBytes((Resolve-Path '.\certificate.p12').Path)))
~~~

签名流程使用 GitHub 托管的 macOS runner。签名文件保存在该次运行的临时目录，下载产物只有 IPA。 [GitHub Actions 签名说明](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) · [Apple Ad Hoc 描述文件说明](https://developer.apple.com/help/account/provisioning-profiles/create-an-ad-hoc-provisioning-profile/)

## 手动云构建

在 macOS 构建节点安装 Xcode 26 或更新版本。解压源码后进入含 CloudLyric.xcodeproj 的目录。主 App 的共享 scheme 会自动构建并嵌入 LyricWidget 扩展。

先执行不签名的模拟器编译。

~~~sh
xcodebuild -project CloudLyric.xcodeproj -scheme CloudLyric \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
~~~

真机归档需要为主 App 和 Widget Extension 准备匹配的签名。将下方占位符替换为自己的 Team ID 和唯一 Bundle ID。只覆盖 BASE_BUNDLE_IDENTIFIER，Widget 会自动带上 .LyricWidget 后缀。

~~~sh
xcodebuild -project CloudLyric.xcodeproj -scheme CloudLyric \
  -configuration Release -destination 'generic/platform=iOS' \
  -archivePath build/CloudLyric.xcarchive \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID BASE_BUNDLE_IDENTIFIER=com.example.cloudlyric \
  archive
~~~

云平台使用自动管理签名时，可以按其要求启用签名资产下载。归档后通过平台提供的签名与导出流程生成 IPA，或在 Xcode Organizer 中导出。重新打包时保持两 target 的版本号一致。Live Activity 仅使用本地更新，无需 APNs 或 App Group。

## 功能与行为

- 登录页可切换裸表单与 eapi。二维码轮询仅在前台发生，切到官方 App 后可回到本 App 继续，二维码过期则重新获取。803 时读取 Set-Cookie，登录凭据和安装级设备标识保存在本机 Keychain。已有会话回到前台时会校验，接近过期时刷新，有服务端续期 Cookie 时也会持久化。8821 会显示风控状态。
- 1.0.1 起，按下获取二维码会立即显示请求进度，本机登录恢复可以被主动扫码请求接替。失败时会区分 HTTP 响应、网络连接、返回格式和二维码生成阶段。
- 已有本人有效凭据时，可选择「使用 MUSIC_U 登录」并在遮挡输入框中粘贴 MUSIC_U 的值或 MUSIC_U=… 项。应用直连网易云验证账号，成功后才保存到钥匙串。
- API 请求仅发往 music.163.com 或 interface.music.163.com。AVPlayer 直接读取网易云返回的自有 HTTPS 流媒体地址。高音质没有可用的完整音源时自动向下尝试。
- 播放时以 250 ms 的 AVPlayer 时间观察在本地切换歌词行。LRC 按曲目请求，网络失败后等待 2 秒最多重试一次，暂停会停掉观察和未完成的歌词请求。副歌词可显示翻译或罗马音。
- App 内悬浮歌词在设置中开启，使用原生 SwiftUI overlay 和实时安全区。iPhone 17 Pro Max 竖屏面板约 374 pt 宽，距底部安全区 16 pt；横屏采用安全区内可用宽度的 60%，默认靠右。
- 音乐开始播放后，点击迷你播放器的画中画图标启动桌面歌词。PiP 在歌词内容变化时供帧，上限 5 fps，暂停保留上一帧。歌词画面本身只有文字，AVKit 仍可能显示系统播放、关闭或还原控件。
- 灵动岛与锁屏歌词在设置中开启。前台播放时请求 Live Activity，切行时提交当前行与下一行，停止播放、退出登录或关闭开关时结束。ActivityKit 会节流本地更新，设备上可出现延迟。
- 音频会话按需激活，始终使用 mixWithOthers。控制中心与锁屏媒体命令已接入，系统会按音频会话优先级选择当前卡片。Apple 将非混音会话列为成为 Now Playing App 的条件，因此混音模式下锁屏媒体卡片和耳机命令投递取决于系统选择。

## 验证记录

以工程相同的表单、eapi 摘要规则和设备头直连网易云。两条路径都返回 HTTP 200、业务码 200 并生成 unikey，首次轮询都返回 801。工程文件、扩展嵌入、共享源码、配置、安全区计算和源代码压缩包通过静态检查。Windows 环境没有 Xcode，Swift 编译、803 确认后的凭据写入、实际播放和系统界面仍需在云端或 iPhone 上验证。

## 真机验收

1. 在 iPhone 17 Pro Max 上分别测试 A、B 扫码，确认点击后的进度、出码、已扫码、确认、过期和重启后恢复。另用本人的有效 MUSIC_U 验证凭据登录，并确认无效输入会提示失败。
2. 进入音乐库，打开个人歌单和每日推荐。搜索歌曲并播放，检查切歌、拖动进度、音质回退、歌词与副歌词。后台及锁屏后检查音频能继续播放。
3. 让另一 App 先播放，再启动本 App 的歌曲，确认两边共存。按暂停或停止，检查另一 App 的播放。插拔耳机并模拟来电，检查自动暂停和系统允许时恢复。
4. 开启 App 内悬浮歌词，在竖屏和横屏分别拖到四边，检查顶部与左右灵动岛安全区。开启 PiP 后进入桌面和其他 App，检查换行及暂停时保留画面。
5. 开启灵动岛歌词后从前台开始播放，检查紧凑态、长按展开和锁屏卡片。验证无歌词时的 ♪、停止播放后的消失，以及切换开关的行为。

## 工程参考

- [kumone Swift API 实现](https://github.com/missuo/kumone/tree/main/Sources/Kumone/Core/API)
- [Apple · AVKit 画中画](https://developer.apple.com/documentation/avkit/avpictureinpicturecontroller)
- [Apple · ActivityKit Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)
- [Apple · Now Playing 系统条件](https://developer.apple.com/videos/play/wwdc2022/110338/?time=779)
