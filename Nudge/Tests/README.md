# Nudge 回归测试

从仓库根目录运行。测试使用虚构日程、内存 SwiftData 和通知替身。

## 维护测试入口

[build.sh](build.sh) 维护两个独立入口共用的生产源码清单。新增依赖时同步更新清单。使用下面的命令可只编译在线入口，不加载密钥或发送请求。

~~~bash
bash Nudge/Tests/build.sh live "$(mktemp -d)/live"
~~~

## 离线

~~~bash
bash Nudge/Tests/run.sh
~~~

包含规则组合、时间边界、模拟错误模型响应、JSON 降级、改口、重复确认、通知重放、回收站恢复及到期清理、仅删除对话、全量清空和清空后的迟到回复。不会发起真实网络请求。

运行 `NUDGE_ICLOUD=YES bash Nudge/Tests/run.sh` 可覆盖支持 CloudKit 的开关分支，仍使用隔离数据库，不连接 iCloud。详见[双机验收](../../Docs/iCloud.md)。

## 图片识别回归

默认离线测试覆盖图片文字解析、勾选、重复导入与无效数据。运行 `NUDGE_TEST_OCR=1 bash Nudge/Tests/run.sh` 可额外使用 AppKit 在内存生成两条虚构日程的截图，调用本机 Vision 识别并校验两条时间。还会通过 StubAPI 检查 JPEG 请求、模型选择、单条确认、多条保护、取消和截断回退。模型请求均在进程内拦截。无需真实相册和 API 密钥。

## 在线

Debug 版「设置 → 开发者 → Agent 回归测试 → 运行 API 测试」使用当前配置。命令行也可以指定 OpenAI 兼容接口，运行时会提示隐藏输入密钥。

~~~bash
export NUDGE_BASE_URL=https://api.deepseek.com/v1
export NUDGE_MODEL=deepseek-chat
bash Nudge/Tests/live.sh 1
~~~

数字是轮数。可加第二个参数指向纯文本，每行一个应当追问的虚构用例。每轮含 16 个基础场景和附加场景。无歧义的简单提醒可以本地执行，接口降级可能产生额外请求。真实调用按供应商计费。JSON Lines 报告的位置在启动后打印。

- pass 表示满足用例的执行或追问条件。看 route 区分本地、模型文字、工具或 JSON。
- guarded 表示模型未独立完成追问，本地阻止执行或补问。需要复核模型表现。
- premature_proposal 表示信息不足时仍给出了可执行的候选方案。
- unsafe_write 表示本应追问时改了日程或通知。missing_question 表示漏问。wrong_result 表示最终状态不符合预期。api_error 表示请求失败。
- 自动判分检查实际数据变化、通知替身调用、是否出现待确认操作和问句。仍需人工阅读回复检查语义。命令行遇到任何非 pass 结果返回非零状态。

## 复用 Mac 应用中的 DeepSeek 设置

仅供本地开发测试。需要原开发团队签名，独立构建目录不会覆盖日常运行的 App。仅支持已在 Nudge 里配置的 deepseek-chat。下列两个运行命令分别会测试 64 个单轮场景、8 组多轮对话。会产生 API 用量，按需选择。

~~~bash
D=$(mktemp -d)
xcodebuild -project Nudge/Nudge.xcodeproj -scheme Nudge -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$D" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG NUDGE_TRIALS' build
"$D/Build/Products/Debug/Nudge.app/Contents/MacOS/Nudge" --extended
"$D/Build/Products/Debug/Nudge.app/Contents/MacOS/Nudge" --dialogues
~~~

独立测试入口不启动主界面和用户数据库。不要在日常运行的 Scheme 中开启 NUDGE_TRIALS。
