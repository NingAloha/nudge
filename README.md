# Nudge

Nudge 是一个用对话记录日程、提醒和完成记录的 macOS / iOS 应用。明确的简单提醒在本机解析，复杂指令可交给 OpenAI 兼容接口生成提案。日程变更由本地 Swift 代码校验和保存。

[课堂演示、手机与电脑安装、小组件添加](Docs/Demo.md)

## 开始开发

用 Xcode 打开 [Nudge.xcodeproj](Nudge/Nudge.xcodeproj)，选择 Nudge 和 My Mac。当前工程的 macOS、iOS 部署目标均为 27.2。签名运行和小组件数据共享需要匹配的开发团队和 App Group。

在仓库根目录执行以下命令即可检查风格、运行离线测试并构建主应用。

```bash
bash Scripts/swift-style.sh lint
bash Nudge/Tests/run.sh
xcodebuild -project Nudge/Nudge.xcodeproj -scheme Nudge -destination 'platform=macOS' build
```

离线测试不需要密钥。要试用模型，在「设置 → AI 模型与接口」配置服务。模型可能收到近期对话和日程上下文，开发时使用虚构数据。

默认使用本地数据库。跨设备同步需要支持 CloudKit 的开发团队，详见 [iCloud 配置与双机验收](Docs/iCloud.md)。

## 维护入口

- [AGENTS.md](AGENTS.md) 规定开发边界和交付检查，接手仓库时先读。
- [开发与维护指南](Docs/Development.md) 说明代码路径、风格规范和排错方法。
- [回归测试](Nudge/Tests/README.md) 区分离线、在线和多轮对话测试。
- [交互验收](Docs/HCI.md) 列出课堂演示、删除语义和设备验收步骤。
- [图标来源](Docs/Icon.md) 记录图标生成方式及原图。
