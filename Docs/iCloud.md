# iCloud 同步与验收

## 开发前提

默认构建的 NUDGE_ICLOUD 为 NO。应用显式使用本地 SwiftData，设置里显示未配置。免费 Personal Team 无法签发本项目所需的 iCloud 和推送权限。不要通过只修改 Swift 编译标记来开启同步。

1. 在 Xcode 给应用和小组件选择有相应权限的开发团队。确认 App ID、App Group 和签名一致。若更换团队，核对 macOS 组名前缀和 [AgendaSnapshot](../Nudge/Shared/AgendaSnapshot.swift) 中的标识。
2. 给主应用配置 CloudKit、推送及共享的私有容器 `iCloud.com.ningaloha.Nudge`。若容器名不可用，需要同时更新 [服务配置](../Nudge/Nudge/Services/CloudSync.swift)、[macOS 权限](../Nudge/NudgeMac.entitlements) 和 [iOS 权限](../Nudge/NudgeMobile.entitlements)。小组件继续只读本机快照。
3. 在主应用 Build Settings 将 NUDGE_ICLOUD 设为 YES。工程据此选择签名文件、NUDGE_CLOUDKIT 编译条件及 iOS 远程通知后台模式。不要覆盖继承的编译条件。
4. 先在开发环境验证数据结构，再按 [Apple 的 SwiftData 同步指南](https://developer.apple.com/documentation/swiftdata/syncing-model-data-across-a-persons-devices) 初始化并在发行前部署生产架构。不要将测试数据写进生产环境。

## 使用与风险

在两端使用同一 iCloud 账户、同一容器和相同的 CloudKit 环境。分别打开「设置 → 数据管理 → iCloud 同步」，确认后完全退出并重启。首次同步会合并已有记录，独立创建的同名日程可能同时保留。系统决定传输时机。账户可用不代表数据已到达另一端。

- 同步日程、完成记录、回收站和聊天记录。API Key、偏好、草稿留在本机。每台设备独立安排本地提醒，可能两端都收到通知。
- 删除会同步。清空对话仍保留日程。批量清空仅作用于执行时已载入的记录，尚未同步的远端记录可能稍后出现。
- 关闭开关后，重启前仍会同步。重启后继续使用同一份本地数据，不主动删除云端记录。再次启用可能同步停用期间的修改。切换 iCloud 账户前谨慎处理本地数据。
- 云端导入完成会使旧确认、撤销和未完成的模型请求失效，并重新检查通知和小组件。若无法打开同步库，可在启动页选择本地恢复，禁止自动删除数据库。

## 离线验证与双机验收

```bash
bash Nudge/Tests/run.sh
NUDGE_ICLOUD=YES bash Nudge/Tests/run.sh
```

两次测试均不连接 iCloud。它们检查模型属性默认值、关系、开关在重启前后的行为、确认失效和提醒标识。无签名编译可检查代码路径，无法验证服务器或设备投递。

使用隔离的测试账户和虚构事项。先在 Mac 新增未来提醒，在 iPhone 检查时间和对话，再从手机改期并检查 Mac 端旧通知被替换。依次验证完成、回收站、恢复、仅清空对话。最后让一台设备离线修改，重连后核对两端结果。记录系统版本、同步耗时、冲突结果与通知数量。永久清空只在可丢弃的测试库中验证。
