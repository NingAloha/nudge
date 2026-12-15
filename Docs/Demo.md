# 课堂演示与安装

## 推荐路线

使用自己的 Mac 和虚构日程。课前先运行一次，确认通知权限、投影可读性和小组件。不要在投屏时显示 API Key 或私人日程。当前工程要求 macOS 或 iOS 27.2 及以上。

1. 打开 [工程](../Nudge/Nudge.xcodeproj)，选 Nudge 和 My Mac，按 ⌘R。也可把本机生成的 Release 版 Nudge.app 拖入「应用程序」后打开。演示时只运行一个版本。
2. 发送「明早九点提醒我交报告」，检查日程和时间。接着发「不对，改成明早十点」，检查仍只有一条。这两步使用本地规则。
3. 展开顶部日程，用行尾菜单移入回收站，再从「设置 → 数据管理 → 回收站」恢复。展示用户如何纠错。
4. 网络和模型配置正常时，按[交互验收](HCI.md)演示同名事项追问。小组件由系统安排刷新，课前准备一条未来提醒，避免现场等待。

## 添加「接下来」小组件

先启动一次主应用，再在系统小组件列表搜索 Nudge。可选小号和中号。主应用与扩展通过同一 App Group 读取本机日程摘要，无需 iCloud。

- [Mac](https://support.apple.com/zh-cn/guide/mac-help/mchl52be5da5/mac) 在桌面空白处右键，选「编辑小组件」，搜索 Nudge，拖到桌面。
- [iPhone](https://support.apple.com/zh-cn/guide/iphone/iphb8f1bf206/ios) 长按主屏幕空白处，选「编辑 → 添加小组件」，搜索 Nudge，选择尺寸并添加。

若找不到，先确认启动的是含 NudgeWidget.appex 的主应用，检查主应用与扩展的签名及 App Group 是否匹配。不要单独打开扩展。

## iPhone 和模拟器

- 真机使用数据线连接，解锁并信任 Mac，按系统提示开启开发者模式。在 Xcode 登录 Apple 账户，为 Nudge 和 NudgeWidget 选择同一团队、自动签名，选择手机后按 ⌘R。需为两个目标生成有效的开发描述文件并支持 App Groups。默认保留 NUDGE_ICLOUD=NO。若 Xcode 提示设备未注册或团队权限不足，课堂演示优先用 Mac。
- 模拟器需先在 Xcode Settings 的 Components 下载对应 iOS 运行时。选一台兼容的模拟器再按 ⌘R。通用模拟器构建仅检查编译，不能证明已启动。
- 本地模式下手机和电脑各自保存数据。启用跨端同步另见 [iCloud](iCloud.md)。

## Mac 安装包

在仓库根目录执行 `bash Scripts/package-mac.sh`。脚本构建当前 Mac 架构的 Release 应用，使用 productbuild 生成安装到 /Applications 的本地测试包，展开检查嵌入的扩展和应用签名，并在 dist 下生成校验和。产物不进入 Git。

本机开发签名应用可以直接用于课堂展示。该脚本生成的安装包未签名、未公证，不作为公开下载版本。若要面向其他 Mac 分发，参照 [Apple 的站外分发指南](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)，检查目标架构、系统版本和 App Group，使用 Developer ID Application 签署应用及扩展，使用 Developer ID Installer 签署安装包，完成公证并附加凭据，在另一台 Mac 验证安装。
