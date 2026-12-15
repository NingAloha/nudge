# Nudge 开发与维护指南

从[仓库首页](../README.md)开始。下文命令在仓库根目录运行。当前验证环境为 Xcode 27.2，自带 swift-format 6.4.4。主应用和独立回归程序使用 Swift 5 语言模式及默认 MainActor 隔离，小组件使用 Swift 6。编译器版本和目标的语言模式是两个独立设置。

## 按问题定位代码

| 要改的行为 | 从哪里开始 | 关联检查 |
| --- | --- | --- |
| 启动、主数据库、到期清理 | [NudgeApp](../Nudge/Nudge/App/NudgeApp.swift)、[AppEnvironment](../Nudge/Nudge/App/AppEnvironment.swift) | 保留旧库、启动失败、前后台切换 |
| 跨设备同步、签名和远端删除 | [CloudSync](../Nudge/Nudge/Services/CloudSync.swift)、[AppEnvironment](../Nudge/Nudge/App/AppEnvironment.swift) | [iCloud 配置与双机验收](iCloud.md) |
| 普通提醒与改口 | [SimpleReminder](../Nudge/Nudge/Services/SimpleReminder.swift)、[OfflineReplyResolver](../Nudge/Nudge/Services/OfflineReplyResolver.swift) | [ReminderChecks](../Nudge/Tests/ReminderChecks.swift) 中的边界和反例 |
| 模型误解、追问、确认失效 | [NudgeOrchestrator](../Nudge/Nudge/Services/NudgeOrchestrator.swift)、[TurnReview](../Nudge/Nudge/Services/TurnReview.swift) | [AgentChecks](../Nudge/Tests/AgentChecks.swift) 中的错误响应和并发场景 |
| 新增工具、参数或时间表达 | [Prompts](../Nudge/Nudge/Prompts)、[AIContracts](../Nudge/Nudge/Models/AIContracts.swift)、[NudgeKernel](../Nudge/Nudge/Services/NudgeKernel.swift) | 工具调用和 JSON 降级两条路径 |
| 保存、提醒丢失或重复 | [ScheduleCommit](../Nudge/Nudge/Services/ScheduleCommit.swift)、[NotificationManager](../Nudge/Nudge/Services/NotificationManager.swift) | 数据库状态、请求标识、系统通知权限 |
| 误删、恢复、保留期限 | [ScheduleClear](../Nudge/Nudge/Services/ScheduleClear.swift)、[NudgeItem](../Nudge/Nudge/Models/NudgeItem.swift) | [TrashChecks](../Nudge/Tests/TrashChecks.swift) 和清空对话测试 |
| 小组件显示旧内容 | [AgendaPublisher](../Nudge/Nudge/Services/AgendaPublisher.swift)、[AgendaSnapshot](../Nudge/Shared/AgendaSnapshot.swift)、[NudgeWidget](../Nudge/Widget/NudgeWidget.swift) | App Group、快照内容与 WidgetKit 时间线 |
| 聊天或设置导航 | [RootChatView](../Nudge/Nudge/Views/RootChatView.swift)、[SettingsView](../Nudge/Nudge/Views/Settings/SettingsView.swift) | [交互验收](HCI.md)、菜单栏和主窗口入口 |

## 一轮指令如何执行

1. 主窗口、菜单栏或通知将输入交给 NudgeOrchestrator。先检查本地确认、撤销、清理、改口和明确提醒等规则。通知回复还需核对原事项与通知标识。
2. 需要模型时，使用上下文快照构造请求。工具调用由 NudgeKernel 解析为提案。兼容端点的 JSON 结果也要经过 TurnReview。模型的自然语言回复不能证明日程写入成功。
3. 无法确定目标或时间时追问。需要预览时，将确认绑定到当前消息。用户改口、记录改变或时间过期后重新判断。异步调用返回时检查 generation，防止旧回复在清空后重新写入。
4. ScheduleCommit 中的 TurnReview.commit 再次核对版本，保存消息和事项，随后更新系统通知。数据库保存和系统投递并非同一事务。排查漏提醒时分别核对权限、提醒日期、标识和通知对账。
5. 回收站和清空对话走独立本地流程。全量清空还会重置草稿和小组件快照。可选的钥匙串删除发生在记录清空后，失败时应提示用户配置仍然保留。

新增一条语言规则时，至少准备一条应执行的指令和一条必须追问的反例。例如「明早九点提醒我交报告」应只写入一次，「明早九点或十点提醒我交报告」要检查没有新记录、没有新通知且出现追问。时间测试尽量注入固定的 now、日历和时区。

## 编码与注释

遵循 [Google Swift Style Guide](https://google.github.io/swift/) 和 [Swift API Design Guidelines](https://www.swift.org/documentation/api-design-guidelines/)。自动格式化处理排版，命名、职责、错误语义和注释仍需人工审查。

- 使用 UTF-8、两空格缩进和 100 列目标宽度。保留不可拆分的 URL、正则、协议示例和多行提示词。提示词缩进变化可能改变请求正文。
- 按调用处的语义命名。布尔值读作判断，例如 isProcessing、needsConfirmation。避免把不同含义的时间合并成 date，明确区分 targetDate 和 reminderDate。
- 用最小可见范围，优先 let 和提前返回。外部输入、模型参数和数据库记录需显式校验。可恢复错误提供处理路径，避免用强制解包或忽略异常掩盖失败。
- 用三斜线概括类型或函数契约。必要时补充 Parameters、Returns、Throws 和副作用。普通注释解释为什么要这么做。项目注释以中文为主，保留标准 API 和协议名。

例如 [TurnReview.isCurrent](../Nudge/Nudge/Services/TurnReview.swift) 比较整个事项集合。注释说明新增同名事项可能使原目标产生歧义，便于后来者判断能否缩小检查范围。

## 构建与验证

```bash
# 只读检查。需要统一全仓格式时才使用 format。
bash Scripts/swift-style.sh lint
bash Nudge/Tests/run.sh

xcodebuild -project Nudge/Nudge.xcodeproj -scheme Nudge \
  -destination 'platform=macOS' SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build
xcodebuild -project Nudge/Nudge.xcodeproj -scheme Nudge -configuration Release \
  -destination 'platform=macOS' SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build
xcodebuild -project Nudge/Nudge.xcodeproj -scheme Nudge \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO \
  SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build
```

只格式化正在修改的文件可执行以下命令。替换文件路径后检查差异。

```bash
xcrun swift-format format --configuration .swift-format --in-place Nudge/Nudge/Services/TurnReview.swift
```

完整格式化使用 `bash Scripts/swift-style.sh format`。工具覆盖主应用、共享模块、小组件和测试。升级 Xcode 后先核对 `xcrun swift-format --version`，单独审查工具版本带来的格式变化。

[在线回归](../Nudge/Tests/README.md)单独运行。交接时记录测试环境和分母，区分规则组合、真实 API 请求、保守拦截和错误写入。构建不会验证系统通知投递、麦克风权限或小组件刷新。
