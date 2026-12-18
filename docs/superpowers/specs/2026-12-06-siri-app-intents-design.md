# 落雪 iOS · Siri 与快捷指令（App Intents）设计

- 日期：2026-12-06
- 状态：待用户批准（批准前不实施）
- 范围：第一步全部内容；第二步仅预告不展开

## 1. 意图与动机

落雪 iOS 已具备完整锁屏控制（MPNowPlayingInfoCenter/MPRemoteCommandCenter）、AirPlay、后台音频、
MusicKit 官方播放与多音源脚本解析，但没有任何 App Intents。用户目标：

- Siri 语音：播放指定歌曲 / 某歌手的歌曲 / 某歌手的专辑 / 场景歌单（"帮我播放睡前放松的歌单"），
  含本地歌单与在线歌单；媒体控制在冷启动下也可用。
- 快捷指令可组合以上能力（含返回值类动作，衔接下游步骤）。

一次投入同时解锁：Siri 基础短语、快捷指令动作、Spotlight 中的 App Shortcuts 入口（iOS 17 自动）。
用户句式自带 app 名（"在落雪音乐播放…"），与普通 App Intents 路线天然匹配，无需受限 entitlement
的官方媒体 schema。

## 2. 目标 / 非目标 / 反目标

**目标（第一步）**

- G1 细分 intents 覆盖全部已确认场景（清单见 §5）。
- G2 统一内容解析链：本地（下载/导入/本地歌单）→ 官方 Apple Music（启用且可播时）→ 聚合各站 → Siri 消歧列表。
- G3 App Shortcuts 中文短语注册（系统限制 ≤10 槽位，见 §5.5 优先级）。
- G4 冷启动语音播放：AudioPlaybackIntent 后台拉起 app 直接出声，不弹 UI。
- G5 回退原则（用户明确要求）：不把体验硬绑在系统版本上——部署目标 iOS 17；
  更高系统独占能力一律 @available 门控 + 静默缺席或降级，不得在低版本上造成破坏性失败。

**非目标（第一步不做）**

- N1 五站歌单关键词搜索（第二步，需曲库层扩展与各站 API 评估）。
- N2 播放历史存储（第二步）。
- N3 小组件 / Live Activity / 控制中心控件（后续迭代，需 extension target + xtool 打包 spike）。
- N4 CarPlay / Universal Links / 官方音频 schema（均涉 entitlement 决策，另行立项）。

**反目标**

- A1 不做每日推荐/个性化（无推荐源）。
- A2 不为迁就 intents 改动 NativePlaybackEngine 既有行为（中断/路由/过渡逻辑保持不变）。
- A3 不新增第三方依赖。

## 3. 约束

- C1 部署目标 iOS 17（Package.swift `.iOS(.v15)` → `.iOS(.v17)`）。AppIntents、AppShortcuts、
  AudioPlaybackIntent（17.0+）全部就位，无需门控；iOS 18+ API（Controls、assistant schemas）
  一律 `@available` 门控。
- C2 无 extension target：第一步所有 intents 放主 app target（AudioPlaybackIntent 本身要求
  intent 定义在主 target，天然契合）；构建链保持 xtool + SwiftPM 不变（C7）。
- C3 零新增 entitlement，与 docs/APPLE-MUSIC.md:12 "不投机添加 entitlements" 立场一致。
- C4 Swift 6 严格并发：intent `perform()` 入口跳 `@MainActor MusicSession`，解析链 async/await。
- C5 界面文案纪律（AGENTS.md）：不新增说明性界面文字；App Shortcuts 短语是系统注册串，
  不属于界面文案。
- C6 系统限制：每 app ≤10 条 AppShortcut、短语模板展开 ≤1000 条；槽位按 §5.5 优先级分配。
- C7 构建链：xtool + SwiftPM，无 Xcode 工程集成（docs/BUILDING.md:68）。

## 4. 方案与取舍（用户已选定）

- **节奏 A2 分两步**（替代一步到位）：第一步用现成能力交付全部用户句式（场景歌单走兜底链）；
  第二步补曲库层歌单关键词搜索与播放历史。理由：把各站 API 不确定性隔离在主干之外。
- **架构 B1 细分 intents**（替代灵活单 intent）：按内容类型分 intent，短语模板与用户句式一一
  对应，Siri 参数解析与消歧更准；底层共享一条解析链组件。
- **Siri 路线：普通 App Intents + AppShortcuts**（替代官方音频 schema）：无 entitlement、无审批；
  官方 schema（iOS 18 assistant schemas）留作后续 entitlement 决策后的增强。
- **版本：iOS 17 底座 + G5 回退原则**。解读：部署目标提到 17；iOS 18+ 能力门控降级；
  Apple Music 订阅缺失时沿用现有脚本源回退。若用户对此解读有偏差，批准时纠正。

### 4.1 审查后定案（builder check 产出；收藏项经用户选定，其余为我方拍板，交付时请核对）

- **收藏移出第一步**（用户选定）：代码库不存在收藏存储，第一步不新建。收藏相关 intents
  （随机播收藏、收藏当前歌）全部移除；解析链本地段只用 下载/导入/本地歌单。
- **第 0 阶段闸门（K0）**：xtool + SwiftPM 构建链此前从未产出过 App Intents 元数据
  （AppShortcuts 注册依赖构建期 `appintentsmetadataprocessor` 生成包内 `Metadata.appintents`）。
  先做一个最小 spike 验证元数据能进包、短语可注册，作为 G3 可行性闸门，先行于全部实现；
  失败则停下重议路线，不自行切换 SiriKit 旧路线（需 Siri entitlement，与 C3 冲突）。
- **播放类 intent 的 perform() 契约**：等到 `player.state == .playing` 才返回成功，超时（默认
  8s）返回失败；不做"触发即报成功"。理由：出声目标已由 docs/APPLE-MUSIC-STARTUP-PLAN 定为
  ≤2s/≤4s，多数情况秒级返回；链式快捷指令拿到的"成功"是真实信号，失败时 Siri 卡片如实报错。
- **AM 歌单搜索最小放开**：场景歌单链的"Apple Music 歌单搜索"第一步只对 `.am` 站点放开
  `searchPage` 的 `.playlist` 门禁（MusicKit 侧能力已具备）；五站放行仍归第二步（K7）。
- **平台分层**：ContentResolver 做平台无关纯组件 + 薄 intent 包装层（沿用全仓
  `#if canImport(UIKit)` 惯例），Linux 主机测试承诺（§8）由此兑现；C1 的"无需门控"仅指
  iOS 部署目标维度。

## 5. 第一步 Intent 清单（全部在主 app target）

### 5.1 实体与查询

- `SongEntity` / `AlbumEntity` / `ArtistEntity` / `PlaylistEntity`（AppEntity；
  稳定 id 编码方式留给 builder，按现有 CatalogItem 键体系定，见 §9）。
- 每实体一个 `EntityStringQuery`（走解析链）+ 本地内容 `EnumerableEntityQuery`
  （快捷指令 App 内可列举收藏/歌单）。
- **ContentResolver**（新组件，解析链唯一实现）：
  本地（下载/导入/本地歌单名匹配）→ 官方 AM 目录（启用且订阅可播时）→ 聚合各站
  （复用 AggregateSearch/CatalogPager 模式）→ 排序候选。空结果/多候选交 Siri 消歧列表。
  平台无关纯组件，便于 Linux 主机测试。

### 5.2 播放内容 intents（conforming AudioPlaybackIntent）

| Intent | 参数 | 行为 |
|---|---|---|
| PlaySongIntent | song | `play(item, in: [item])` |
| PlayAlbumIntent | album | `tracks()` 拉曲目 → `playInOrder` |
| PlayArtistIntent | artist | 歌手曲目组队；本地下载含该歌手的歌时优先本地组队 |
| PlayPlaylistIntent | playlist | 本地歌单直接播；在线歌单 `tracks()`；均失败 → 场景关键词搜歌组队（兜底链） |
| ResumePlaybackIntent | — | MusicPlaybackResume 恢复队列+进度（需开放 `resumePlayback`，见 K2） |
| PlayDownloadsIntent | shuffle: Bool | 仅本地下载，离线可用 |

场景歌单解析链（PlayPlaylistIntent 及自由文本"睡前放松"）：
本地歌单名匹配 → Apple Music 歌单搜索（第一步仅对 `.am` 放开 searchPage 的 `.playlist`
门禁，MusicKit 侧已具备）→ 兜底：场景关键词聚合搜歌组队。
五站歌单关键词搜索第二步补齐后插入兜底链之前。

### 5.3 播放控制 intents（conforming AudioPlaybackIntent）

`TogglePlaybackIntent` / `PausePlaybackIntent` / `NextTrackIntent` / `PreviousTrackIntent` /
`SeekIntent(offsetSeconds)`。

注：播放中的系统语音传输指令（"嘿 Siri 暂停"）走 MPRemoteCommandCenter，已接线，属真机回归
验证项而非新功能；本节 intents 覆盖冷启动与快捷指令组合场景。

### 5.4 工具 intents

| Intent | 返回/参数 |
|---|---|
| SetSleepTimerIntent | minutes: Int?（0/清空 = 取消） |
| StopAfterCurrentSongIntent | — |
| SetAudioQualityIntent | quality: enum（现有音质档） |
| ToggleOfficialSourceIntent | enabled: Bool |
| GetCurrentSongIntent | returns SongInfo（歌名/歌手/专辑/进度） |
| ExportCurrentLyricsIntent | returns String（歌词全文，衔接下游动作） |

### 5.5 App Shortcuts 短语（zh-CN，≤10 槽位，按优先级）

1. 在落雪音乐播放${song}
2. 在落雪音乐播放${artist}的歌曲
3. 在落雪音乐播放${album}
4. 在落雪音乐播放${playlist}
5. 在落雪音乐随机播放下载的音乐
6. 继续上次播放
7. 在落雪音乐暂停
8. 在落雪音乐下一首
9. ${minutes}分钟后停止播放
10. 在落雪音乐现在放的什么歌

上一首/音质/导出歌词等 intents 不占短语槽位，仍可在快捷指令 App 中自由组合。

## 6. 关键改造点

- K0（第 0 阶段闸门）xtool 构建 App Intents 元数据 spike：最小 AppShortcutsProvider 进包，
  验证产物含 `Metadata.appintents`、快捷指令 App 与 Siri 可见短语；见 §4.1。
- K1 `MusicSession` 共享访问器：现构造于 MusicAppView.swift:925-970 局部环境；改为
  `@MainActor` 共享单例（惰性创建，App UI 与 intents 共用同一实例）。
- K2 开放 `resumePlayback`（现为 private，MusicAppView.swift:741）。
- K3 Package.swift 平台 `.iOS(.v15)` → `.iOS(.v17)`；全仓可用性清理由编译器兜底。
- K4 NativeCatalog `searchPage` 门禁放行 `.am + .playlist`（最小改动，服务场景歌单链）。
- K5 当前播放状态读取：`@Published` 属性已够用，不新增状态源。
- K6（第二步）播放历史：MusicLibraryStore 增量记录，播放在播放成功回调处落盘。
- K7（第二步）五站歌单关键词搜索：NativeCatalog `searchPage` 放行其余站点 `.playlist` +
  各站 API/脚本支持度评估（逐站可上）。

## 7. 回退与降级矩阵

| 能力 | iOS 17 | iOS 18+ |
|---|---|---|
| 语音播放/控制（冷启动） | AudioPlaybackIntent 后台拉起 | 同 |
| 控制中心控件 | 静默缺席 | ControlWidget（后续迭代，@available） |
| 官方媒体 schema 自然语言 | 不依赖（普通短语已覆盖用户句式） | entitlement 决策后增强 |
| 官方 Apple Music 播放 | 订阅可用时；否则脚本源回退（现有逻辑） | 同 |

原则：任何 intent 在任何受支持系统上不得因系统能力缺失而崩溃或无响应；高级能力缺席时
返回明确失败结果（siri 动作卡片可见），不中断 app。

## 8. 验证与已知风险

- 第 0 阶段闸门（K0）：元数据 spike 通过才进入后续实现；不通过则停下重议（§4.1）。
- 主机测试（Linux host 测试链，维持仓库惯例）：ContentResolver 解析链排序与超时、实体 id
  稳定性、工具 intents 参数归一（如睡眠定时 minutes 边界）。
- 真机（用户 TestFlight 验证，仓库惯例）：Siri 端到端逐句式验证、冷启动出声耗时
  （基准衔接 ≤2s/≤4s 出声目标与 8s intent 超时上限）、短语注册数量与识别率、
  锁屏指令回归（MPRemoteCommandCenter 行为不受影响）。
- 已知风险：
  - xtool 元数据提取成败未经验证（K0 闸门先清）；
  - AudioPlaybackIntent 冷启动响应偏慢（Apple 开发者论坛有报告），预期管理 + 实测；
  - 脚本音源冷启动需初始化 JS 引擎，后台拉起下解析耗时需实测；
  - 解析链必须有超时与取消（默认 8s，见 §9），避免 Siri 侧悬挂。

## 9. 留给 builder 的决策

- 实体稳定 id 编码（site+id 组合 vs 内容 hash）——按现有 CatalogItem 键体系选最小方案。
- 消歧候选上限（建议 ≤5）。
- 解析链超时默认值（建议 8s）与取消桥接方式。
- AM 在线歌单的播放路径：MusicKit 直接播歌单 vs `tracks()` 拉取后走统一引擎——按现有
  official 分支实现选一致路径。
- 短语模板最终措辞微调（以 Siri 中文识别实测为准，槽位顺序不变）。
