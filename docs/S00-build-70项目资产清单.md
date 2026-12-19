# S00 · build-70 项目资产清单

> 依据：《Sage重新规划-6.3版》S00「build-70 基线审计与失败可见」。
> 基线：远程 main `8a66ead0c9dbcd013fc3548907429bf2fbbf93ab`（2026-12-19 推送前 `git ls-remote` 核对与本地一致），版本 v1.7.3，Bundle ID `com.qixi.personalstudyapp`。
> 规划写「48 个 Swift 文件 / 21 张表」，实测为 **56 个 Swift 文件 / 40,633 行 / 25 张普通表 + 2 张 FTS5 虚拟表**（规划数字已过时，以实测为准，见《S00-数据库现状与迁移清单》）。

## 1. 工程形态

- 单 target iOS App（`project.yml`，XcodeGen 生成工程），iOS 17.0+，Swift 5.0，iPhone+iPad 竖屏为主。
- 无本地 Xcode 编译环境：推送 main 后由 GitHub Actions（macos-15）云编译未签名 IPA 并发 Release（`build-<run_number>`），用户用全能签签名覆盖安装。
- 数据全本地：GRDB/SQLite（Application Support/PersonalStudyApp/study.sqlite，WAL）+ 图片文件（ImageStore）+ Keychain（AI 密钥）+ UserDefaults（设置/轻量记录）。无账号、无服务器。
- AI 通道：B.AI（OpenAI 兼容接口），多线路（主+备用）配置，密钥按线路存 Keychain。

## 2. 第三方依赖（project.yml）

| 包 | 版本 | 用途 | 引用文件 |
|---|---|---|---|
| GRDB.swift | from 6.29.0 | SQLite/迁移/FTS5 | 14 个文件 import |
| SwiftMath | from 1.8.0 | LaTeX 公式渲染 | MathView 等 2 个文件 |
| swift-fsrs | exact 6.0.0 | FSRS-6 复习调度 | FSRSScheduler |
| sherpa-onnx | exact 2.0.4 | Kokoro 离线 TTS | KokoroVoicePack |

系统框架：SwiftUI(33 文件)、Foundation(30)、UIKit(19)、CryptoKit(6)、AVFoundation(5)、PhotosUI(4)、PDFKit(4)、VisionKit(3)、UserNotifications(3)、UniformTypeIdentifiers(3)、Combine(3)、Vision(1)、Speech(1)、Security(1)、Network(1)、NaturalLanguage(1)、CoreML(1)。

## 3. 文件清单（56 个，按层）

### 入口（1）
- `PersonalStudyApp.swift`（52 行）：App 入口；启动补算（CatchUpService）、任务续跑（resumePendingTasks）、语义索引调度；`onOpenURL` 处理「用学习打开」导入；scenePhase 回前台补算。

### Database（6，5,001 行）
| 文件 | 行数 | 职责 |
|---|---|---|
| AppDatabase.swift | 671 | 连接池、迁移 v1–v13、迁移前自动备份、schemaVersion=13 |
| Records.swift | 1167 | 全部 GRDB Record 模型与枚举（科目/错因/掌握度等） |
| AppDatabaseQueries.swift | 475 | 资料/错题/统计基础查询 |
| KnowledgeQueries.swift | 655 | 知识卡/知识点/薄弱点查询 |
| Phase3Queries.swift | 1380 | 目标/考前清单/Agent/题库知识库查询与写入 |
| SemanticSearch.swift | 653 | 语义检索（查询扩展+重排+端侧向量混合） |

### Services（19，11,548 行）
| 文件 | 行数 | 职责 |
|---|---|---|
| AIService.swift | 1399 | B.AI 唯一请求层：路由/缓存/去重/限并发/重试降级/熔断/预算/用量（见调用链文档） |
| AgentService.swift | 1338 | AgentCenter：资料整理、错题分析、任务队列续跑、AgentJSON 健壮解析 |
| AgentBankService.swift | 1097 | AgentBankCenter：题库+知识库提取（文本块/逐页视觉）、详解生成 |
| AgentActionService.swift | 697 | Agent 动作规划/执行/撤销、提醒 |
| KnowledgeTreeService.swift | 991 | 五级知识点树种子、候选召回、纠偏记录、四阶段提示词 |
| BackupService.swift | 770 | 备份导出/导入/完整性校验（BackupV2） |
| PDFExportService.swift | 643 | 错题本/知识卡/清单 PDF 导出渲染 |
| KokoroVoicePack.swift | 808 | Kokoro 50 音色下载/解压/离线合成 |
| OnDeviceEmbedding.swift | 490 | 端侧向量引擎与增量索引 |
| StabilityServices.swift | 334 | DiagnosticLog 诊断日志、TaskQueueStore、内容指纹去重、备份提醒、打开补算 |
| FSRSScheduler.swift | 272 | FSRS-6 调度封装与老数据估算 |
| OptionalThirdPartyService.swift | 156 | 可选第三方 TTS/向量预留（默认关，未实际调用） |
| VLMTranscribeService.swift | 150 | 云端视觉转写（公式/手写），走 AIService |
| ImageStore.swift | 141 | 图片落盘/读取/删除 |
| OCRService.swift | 133 | Apple Vision 本地 OCR + VisionKit 文档扫描器 |
| SileroVAD.swift | 294 | 语音活动检测（打断） |
| SileroVADModelData.swift | 1248 | VAD 模型数据（base64 内嵌） |
| KeychainHelper.swift | 92 | 密钥存取 |
| ReminderService.swift | 68 | 本地复习提醒通知 |

### Views（30，24,032 行）
| 文件 | 行数 | 职责 |
|---|---|---|
| Views.swift | 1498 | 四入口框架（今天/问AI/资料/错题）+ 今天页/资料库/错题列表 |
| MaterialViews.swift | 1039 | 资料导入（扫描/相册/文件/链接）、详情、逐页校对、DocumentPickerView |
| MistakeViews.swift | 1705 | 错题录入/编辑/裁剪/详情/重做 |
| AskAIViews.swift | 1460 | 问 AI 对话、资料问答引用校验 |
| AskAIComponents.swift | 331 | 相机拍照、资料选择、存为错题 |
| AITranscribeSection.swift | 240 | AI 转写入口区（错题/资料校对内） |
| ExamSplitView.swift | 1742 | 试卷导入+AI 切题+校正合并拆分+批量保存 |
| AgentBankViews.swift | 1615 | 题库/知识库浏览与复习 |
| AgentViews.swift | 467 | Agent 简报/任务卡片 |
| AgentChatViews.swift | 531 | Agent 对话 |
| GoalViews.swift | 1504 | 学习目标会话 |
| ExamViews.swift | 1081 | 考前计划/清单 |
| CourseViews.swift | 1097 | 网课链接/推荐 |
| KnowledgeCardViews.swift | 967 | 知识卡 |
| KnowledgePointsView.swift | 871 | 知识点/薄弱点 |
| SimilarQuestionsView.swift | 867 | 举一反三变式题 |
| ReviewViews.swift | 702 | 每日复习队列 |
| ExportViews.swift | 703 | 导出中心+ShareSheet |
| SettingsView.swift | 671 | 设置总页（备份/诊断/语音/可选增强入口） |
| AISettingsView.swift | 558 | AI 接口子页（线路/模型/密钥/预算） |
| Theme.swift | 556 | 主题/玻璃拟态组件 |
| BlindTestViews.swift | 504 | 盲测工具 |
| SemanticSearchView.swift | 468 | 语义搜索页 |
| MathView.swift | 463 | LaTeX 渲染+降级 |
| VoiceTutorView.swift | 1406 | 语音讲题通话（打断/音色） |
| VoiceTestView.swift | 391 | 语音量化测试 |
| KokoroVoiceViews.swift | 250 | 音色试听/下载管理 |
| ContentTrustViews.swift | 254 | 待核验/纠偏相关界面 |
| Stage4GuideViews.swift | 295 | 通知验证/后台说明/第三方设置 |
| StabilityViews.swift | 223 | 诊断日志页/重签指引/公式测试页 |

## 4. 依赖关系（真实调用方向）

- Views → Services + Database 查询；Views 之间不直接互调业务（经 AppDatabase 环境对象与两个单例中心）。
- 两个单例中心：`AgentCenter.shared`（整理/分析）、`AgentBankCenter.shared`（建库），各自持有 `[AgentJob]` 与 `[String: Task]`，状态落 `agent_tasks` 表。
- 全部 AI 网络请求收敛到 `AIService.streamChat`（唯一出口，含 VLM 转写、切题、变式、语义扩展、语音讲题）；例外：`AIService.testConnection/fetchModels/prewarm` 与 `OptionalThirdParty` 的 GET 探测（默认关）。
- 结构化解析收敛到 `AgentJSON`（extractObject/Array、尾逗号修复、decode/dictionary）；例外见调用链文档「重复/废弃实现」。
- 本地 OCR 唯一实现 `OCRService.recognize`（Vision）；PDF 内嵌文本走 PDFKit `page.string`（3 处各自调用）。
- 诊断日志唯一实现 `DiagnosticLog`（StabilityServices），51 处调用、11 个文件引用；S00 前约 15 处无 taskId（见故障清单）。

## 5. 后台任务与页面生命周期

- **无 BGTaskScheduler、无 beginBackgroundTask**：App 进后台后 Swift Task 靠系统宽限，锁屏/杀进程即中断；靠 `agent_tasks` 状态机（pending/running）在下次启动 `resumePendingTasks` 续跑（幂等：整理不覆盖用户修改、题库 contentHash 去重、AI 缓存键防重复扣费）。
- 启动 `.task`：补算 → 续跑 → 语义索引延迟 3s 调度；scenePhase=.active 只补算不续跑（续跑只在冷启动一次，`didResumeOnce`）。
- 页面级 Task：问 AI/切题/变式/语音等随页面存活，离开页面或点停止即取消（`continuation.onTermination` 取消底层请求）；切题用 generation UUID 防旧任务回写。
- 通知：本地通知（ReminderService），无远程推送；打开 App 补算为兜底。
- 语音通话：AVAudioSession + Speech 识别 + Silero VAD 打断，页面退出即停。

## 6. S00 结论

资产完整、单出口收敛较好；主要缺口在**失败可见性**：AI 请求层失败不进诊断日志、不可读文件只弹框不落记录、结构化首次解析失败被重试覆盖、无 taskId 的记录无法串联。S00 代码增量只补这四点，不动提取/复习/Agent/UI 结构。
