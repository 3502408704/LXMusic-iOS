# 歌词恒定偏移全链路排查记录

2026-11-30 集成更新：下文保留排查时点的证据。当前歌词入口已迁移到
`MusicLyricsSheet.swift`；校准菜单显示「校准 +1.5s / 校准 0.0s」并已增加「归零」。
下文关于没有归零入口、需要反复步进的描述只适用于排查时的旧界面。
当前走查直接使用「歌词选项 → 归零」，再验证重启后仍为 0。
真机实际校准读数与听感尚未取得；本轮按用户要求先交付构建，真机验收稍后进行。

用户报告「全部歌曲恒定偏移」（方向/幅度未知）。本记录按固定顺序对四类候选根因逐项核查：
**校准残留 → LRC 解析 → 字级时间换算 → 0.3s 提前量**。每候选给出方法、证据（file:line）与结论；
末节为真机走查步骤（读取实际校准持久值与归零后听感判定）。

- 排查基线：工作树当前代码（含 T1 已落地的多标签展开/同刻合并/基线守卫夹具）。
- 范围约束：只读 MusicAppView.swift、MusicLyricsOverlay.swift（并行任务正将其改造为
  MusicLyricsSheet.swift，本任务检查时点已见迁移发生，两版校准语义逐字一致，见下文）、
  LyricPlaybackTimeline.swift、LyricSource.swift；允许改动 KaraokeLyricsTests.swift 与本文档。
- 测试验证：WSL2 `swift test --filter 'BuiltinLyricsTests|BuiltinLyricsTimedLinesTests|KaraokeLyricsParsingTests|KaraokeTimelineTests|KaraokeSourceTests|KaraokeLyricsCacheTests|LyricSourceTests|LyricPlaybackTimelineTests'`（结果见各节「验证」）。

---

## 候选 1：校准残留（`music.lyricOffsetSeconds`）

**方法**：全库检索校准键与 `lyricOffsetSeconds` 的全部读写点；逐一核对默认值、写入路径、
clamp、行级/字级两个应用点的方向一致性。

**证据**：

| 环节 | 位置 | 行为 |
|---|---|---|
| 读取/持久化 | MusicAppView.swift:792-793 | `@Published var lyricOffsetSeconds = UserDefaults.standard.double(forKey: "music.lyricOffsetSeconds")`，`didSet` 写回同键。Foundation 语义：键未设时 `double` 返回 0.0，故**默认 0**；`didSet` 不在属性初始化时触发，首启不会写键 |
| 用户写入 | MusicLyricsOverlay.swift:75-78（检查时点）；并行迁移后 MusicLyricsSheet.swift:124/:127 | 仅歌词面板「延后/提前 0.5 秒」两个按钮，每次 ±0.5s，写入前经 `LyricSource.clampedLyricOffset` |
| clamp | LyricSource.swift:54-60 | ±10s 封顶（`lyricOffsetLimits`）；非有限值（NaN/∞）归 0 |
| 行级应用 | MusicAppView.swift:810（检查时点 :809）→ LyricSource.swift:65-71 | `applying(offset:to:)`：**有效行时间 = 原时间 − offset，正 = 提前**；offset 为 0 原样返回 |
| 字级应用 | MusicLyricsOverlay.swift:126-132（检查时点）；迁移后 MusicLyricsSheet.swift:161-165 | 行与每字 start/end 同减 offset，与行级同向 |

- `grep -rn "lyricOffsetSeconds|music.lyricOffset"` 全 Sources/Tests：**读写点各唯一**，
  无其他隐藏键、无旧版本残留键、无代码内预置非零值。
- 校准为**全局记忆、不分歌**（MusicAppView.swift:788-790 注释明示）——一次校准后对所有歌生效。

**结论**：无代码缺陷。四项链路（读/写/夹取/应用）方向一致（正 = 提前，减法应用）、
持久化闭环完整。「全部歌曲恒定偏移」最直接的现实候选正是这把**全局持久化校准的残留值**
（设计如此：不分歌记忆；用户可能在校准过一首歌后遗忘）。真机读值步骤见末节。

**验证**：LyricSourceTests.swift:119-164（T22 夹具）覆盖 applying 正/负/零偏移与 ±10s 封顶、
非有限值归 0——过滤集内全绿（数量见「验证汇总」）。

---

## 候选 2：LRC 解析（逐行链）

**方法**：通读 `BuiltinLyrics.timedLines(from:)` 全路径，逐项核对 T1 落地的展开/合并/换算/
offset 语义，并以仓库守卫夹具复核（本地复跑过滤集）。

**证据**（BuiltinLyrics.swift）：

| 语义 | 实现 | 守卫夹具（BuiltinLyricsTests.swift） |
|---|---|---|
| 多时间标签展开为多行同文本 | :285-291 逐标签生效 | :186-192、:195-199 |
| 同刻合并只保留首个文本 | :276、:297-300 | :202-206 |
| 小数位权（2 位=厘秒 ×10、3 位=毫秒） | `tagSeconds` :322-327（`Double("0.\(fraction)")`） | :224-227（两种文件同刻值相等） |
| 冒号毫秒 `[mm:ss:cc|ccc]` 修复 | `repairedLegacyTimestamps` :208-225；网络侧 netease 出口 :163 | :215-221；上游对齐 :91-99 |
| `[offset:±ms]` 首个生效、正=提前 | :252（大小写不敏感）、:272-274、:286 `seconds - offset` | :241-246（正）、:248-252（负/无符号/大小写）、:254-257（首个生效）、:259-266（非法值忽略） |
| 行序稳定排序、静态行附尾、间奏行丢弃 | :293-305 | :208-213、:229-238 |

- 方向核对：LRC offset 标签（:286）与手动校准（LyricSource.applying）同为**减法**，
  两层偏移叠加方向一致，无符号冲突导致的系统性偏移。
- 偏移语义对齐上游：与 lrc-file-parser 2.5.0 同向同位权（:199-207 注释引用上游提交 103e29a7）。

**结论**：解析侧排除。T1 守卫夹具覆盖上述全部语义且全绿（数量见「验证汇总」）；
LRC 解析不产生恒定偏移。唯一与恒定偏移相关的解析行为是**源文件自带的 `[offset:]` 标签**
——若某歌的 LRC 数据带错误 offset 标签会恒定偏移该一首（数据侧问题，可经手动校准抵消），
但不构成「全部歌曲」恒定偏移。

---

## 候选 3：字级时间换算（五格式）

**方法**：通读 KaraokeLyrics.swift 五格式解析的毫秒→秒换算路径，核对夹具覆盖缺口，
补缺失的守卫夹具并复跑。

**证据**（KaraokeLyrics.swift，均为毫秒 → 秒 `/1_000`）：

| 格式 | 行时刻 | 字时刻 | offset 标签 | 现有夹具（KaraokeLyricsTests.swift） |
|---|---|---|---|---|
| lxlyric（脚本 JSON） | :52-53（time→startTime 别名→首字兜底；endTime 与字尾取大） | :49 | 不适用（JSON 无该标签） | :39-56（字/行 ms→s、字符串数字）、:58-65（排序+宽容） |
| krc（酷狗明文） | :86 | :94-95（相对行首 → 绝对） | :79/:86 减法同向 | :75-101（含 offset 与字相对换算联合断言） |
| yrc（网易明文） | :117 | :289（绝对毫秒） | 行头为 `[ms,ms]`，不承载 offset 标签（:111-113 守卫跳过）→ 无偏移 | :109-125（绝对字时刻） |
| kwlrc（酷狗已解密） | :198-199 | :291-292（相对行首 → 绝对） | :203/:198 减法同向 | :176-198（相对字）、:200-204（offset） |
| qrc（QQ 已解密 XML） | :198-199 | :224（绝对毫秒 − offset） | :203/:224 减法同向 | :133-155（offset+绝对字+伪标记）、:163-172（端到端合成夹具） |

- 补充守卫夹具（本任务新增，KaraokeLyricsTests.swift
  `testParseLxlyricLineLevelStartEndTimeFieldsConvertMilliseconds`）：lxlyric 行级
  `startTime`/`endTime` 别名字段的毫秒→秒换算、`time` 优先于 `startTime`、行尾取
  `endTime` 与字尾较大者（KaraokeLyrics.swift:52-53 路径此前无夹具）。
  **TDD 记录**：夹具直接通过 = 守卫性夹具（实现已在，无需改代码），如实记录。
- 对齐容差：KaraokeTimeline 文本一致优先 + 0.75s 时刻兜底（:312、:329-339），
  超容差回退逐行不硬凑——不会引入秒级恒定偏移。
- 字级点亮不含 0.3s 提前量：`litFlags(at: playbackPosition)` 用原始播放位置
  （MusicLyricsSheet.swift:276，检查时点 MusicLyricsOverlay 同构），而行选中含 +0.3s
  （见候选 4）。设计取向为「行提前、字准点」，非偏移缺陷；若真机听感字级准而行级偏，
  应对照此差异定位。

**结论**：字级换算排除。五格式全部毫秒→秒且方向一致，offset 标签与逐行链同向；
夹具覆盖完整（含本任务补充的行级别名字段守卫）。无代码缺陷，无改动源码必要。

**验证**：KaraokeLyricsParsingTests（含新增夹具）全绿；数量见「验证汇总」。

---

## 候选 4：0.3s 提前量

**方法**：核对两处行选中实现的提前量常量与夹具；git 历史确认引入时点；判定是否有意设计。

**证据**：

- 行高亮实现一：LyricPlaybackTimeline.swift:14-26，:17 `let lead = position + 0.3`（二分）。
- 行高亮实现二：BuiltinLyrics.currentLineIndex :308-319，:312 `position + 0.3`（线性）。
- 两实现一致性夹具：LyricPlaybackTimelineTests.swift:5-12（长歌词/回退 seek 全程相等）；
  提前量边界夹具：LyricPlaybackTimelineTests.swift:14-28（9.8+0.3 → 下一行）、
  BuiltinLyricsTests.swift:268-280。
- 源注释明示设计意图：BuiltinLyrics.swift:308「最后一个 `time ≤ position + 0.3` 的行
  （0.3 秒提前量）」。
- git 历史：`git log -S "position + 0.3"` 与 `git log --follow -- LyricPlaybackTimeline.swift`
  均仅命中 **d601fdf（初始版本即存在）**，非近期引入。

**结论**：0.3s 提前量为**自初始版本存在的有意设计**（行高亮恒比标签时刻早 0.3s），
非缺陷、非回归。按 BR-101 **保留不变，不改数值**。说明：用户若以另一无提前量的播放器
为对照，会感知为「全部歌曲恒定提前约 0.3s」——这正是四候选中唯一会在所有歌上产生
**恒定**感知偏移的既知设计项；真机走查判定时须知晓此 0.3s 再评估残余偏移。

---

## 验证汇总

- 命令：`wsl -d Ubuntu-24.04 -- bash -lc "cd /mnt/e/ios/LXMusic-iOS/ios-native && swift test --filter 'BuiltinLyricsTests|BuiltinLyricsTimedLinesTests|KaraokeLyricsParsingTests|KaraokeTimelineTests|KaraokeSourceTests|KaraokeLyricsCacheTests|LyricSourceTests|LyricPlaybackTimelineTests'"`
- 结果（2026-11-30 复跑）：**8 套件 62 用例，0 失败，1 跳过**（跳过为 BuiltinLyricsTests 的联网 live 用例，离线环境跳过）：
  BuiltinLyricsTests 10（1 跳过）、BuiltinLyricsTimedLinesTests 14、KaraokeLyricsParsingTests 14
  （含本任务新增守卫夹具，13→14）、KaraokeSourceTests 5、KaraokeTimelineTests 4、
  KaraokeLyricsCacheTests 1、LyricPlaybackTimelineTests 2、LyricSourceTests 12。
- 过程说明：并行任务改造期间（MusicScriptStoreTests.swift / AppleMusicPlaybackTests.swift
  的 `Task.isCompleted` 中间态）曾两次阻塞测试目标整体编译，与歌词链路无关；等待其推进后
  过滤集即编译执行，本表为阻塞解除后的实测结果。

## 待修项

（本任务未发现需改源码的缺陷，以下为观察项，不构成恒定偏移根因：）

1. **yrc 不处理 `[offset:]` 标签**（KaraokeLyrics.swift:111-113）：yrc 行头格式
   `[ms,ms]` 不承载该标签，现状为静默跳过（无偏移）。若未来网易 yrc 数据携带 offset
   标签，字级将不随行级语义偏移。属格式边界观察，非缺陷。
2. **校准归零已补齐**：最终歌词页菜单显示带符号秒数并提供「归零」，不再需要反复步进。

## 真机走查步骤

1. **读取实际校准持久值**（二选一）：
   - UI 读法：打开播放页歌词面板 → 右上 `…` 菜单，菜单标题即
     「校准 +X.Xs / 校准 -X.Xs」（值为 0 时显示「校准 0.0s」）。
   - 调试读法：设备连接 Xcode/lldb，在暂停态执行
     `po UserDefaults.standard.double(forKey: "music.lyricOffsetSeconds")`；
     键未设返回 `0.0`。键名：`music.lyricOffsetSeconds`（Double，秒，正 = 提前）。
2. **归零**：若读数非 0，点「归零」至菜单标题显示「校准 0.0s」。归零后校准即随
   `didSet` 持久化（MusicAppView.swift:793），重启应用后复核仍为「无偏移」。
3. **听感对齐判定**（归零后，选一首人声起点清晰的歌）：
   - 行级：行高亮按设计恒早于标签时刻 0.3s（候选 4），判定以「歌词行被高亮时人声
     是否已接近该行」为准；若整体仍偏，记录方向（歌词偏早/偏晚）与大约秒数。
   - 字级：逐字点亮应与字面演唱准点（无提前量）；若行级感知偏移与字级不同，
     提示行/字两层装配分离（对照候选 3 观察项）。
   - 交叉源对比：本地 LRC、网易（yrc）、QQ（qrc）、酷狗（kwlrc）各测一首——
     多源同方向同幅度 → 全局因素（校准残留/音频链路 latency）；仅单源偏 →
     该源数据侧（先查该歌 LRC 是否自带错误 `[offset:]` 标签）。
4. **判定后处置**：若确认为校准残留 → 归零即解；若归零后仍恒定偏移且多源一致 →
   按方向用校准菜单补偿（补偿值 = 感知偏移量），并把残余偏移量带回主会话评估是否
   需调整全局默认提前量（涉及 BR-101 数值变更，须用户明确指令）。
