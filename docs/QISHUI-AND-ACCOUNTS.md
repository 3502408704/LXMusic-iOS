# 汽水目录与账号歌单同步

## 范围

汽水使用 `qs` 标识，在首页「排行／歌单」和搜索页的站点菜单中可选。支持四个榜单、推荐歌单、场景分类、单站搜索、艺人与专辑曲目，以及原有的播放、下载、歌单克隆和分享流程。播放地址仍由用户导入并启用的音源脚本提供。

在搜索页选择「汽水音乐」，提交关键词后可切换歌曲、专辑、艺人和歌单。歌单、专辑、艺人使用网页端正式搜索并沿用服务端游标。歌曲搜索仍来自联想接口并通过媒体接口补齐资料，汽水暂不参与聚合歌曲搜索和自动跨站匹配。

用户提供的聆澜 LX 脚本 v9.1.2 声明 `qs`，音质为 `128k/320k/flac`，仅注册 `musicUrl`。静态检查未发现搜索动作或搜索接口，不能把“支持汽水取链”解释为“提供汽水搜索”。本项目只接纳脚本主动声明的 `qs` 能力，不为未声明脚本注入 `qs`。密钥和原始脚本均不随源码、测试或文档分发。

## 目录契约

- 榜单 ID 来自参考实现的四个具体 ID；曲目读 `/luna/pc/charts/{id}`，核对 `count_tracks` 后切页。
- 推荐歌单读 `POST /luna/discover/mix`。目前展示一次响应的推荐集合，没有将其 `has_more` 误作存在可用的分页游标。
- 分类按 `POST /luna/feed/mode` 返回的场景名称排列。直接传场景 ID 未取到对应歌单，点选后按场景主题调用网页端完整歌单搜索，不追加「歌单」。「快乐时光」「躺平」「Chill 放松」分别使用「快乐」「慵懒」「放松」匹配。这是主题检索，不是平台原生歌单分类；结果相关性由上游搜索决定。
- 歌单／专辑／艺人搜索读 `GET /luna/pc/search/{playlist|album|artist}`，必须携带 `aid=386088&device_platform=web&channel=pc_web`，并传入搜索词、`cursor`、`count` 和同次查询的 `search_id`。从对应 `result_groups` 读取 `data[].entity`，严格区分实体 ID 与联想 `group_id`、场景 ID。使用实体名称、封面和创建者；保留歌单 `type` 供详情请求使用。
- 搜索翻页只用对应分组的 `next_cursor` 和 `has_more`。实测请求 `count=1/10/30` 都可能返回 20 条，不按本地页大小截断或计算下一页，避免漏掉第 21～30 条。查询、类型、页大小和分类隔离游标；不复用会脱离游标会话的通用页面缓存。空响应、`empty_search=1`、缺少结果分组、无效 ID 和循环游标视为错误，不降级成只有几条联想的成功结果。
- 歌曲搜索仍读 `GET /luna/pc/sug`，只接受曲目实体 ID，按顺序去重，再通过 `POST /luna/media` 批量补齐资料。艺人结果通过 `/luna/pc/artists/{id}/tracks` 读取曲目并跟随服务端游标。
- 歌单曲目读 `POST /luna/playlist/detail`，传入字符串 `playlist_id` 和目录返回的 `playlist_type`，校验回包歌单 ID；曲目资源的 `id/resource_id` 若存在，必须与嵌套 `entity.track_wrapper.track.id` 一致。跳过视频条目，沿用 `next_cursor`。`playlist.count_tracks` 会包含视频；累计去重的歌曲与视频资源总数用于完整性校验，只将歌曲交给目录与克隆流程。视频 ID 读取 `entity.video.video_id`，不能使用媒体存储 `vid`。整页视频会沿游标继续读取到歌曲或末页；空末页也必须通过累计总数核对。末页可能省略 `has_more` 并保留非空游标；总数变化、资源缺失、资源错配、循环游标和重复的视频续页仍中止克隆。目录显示的总数扣除已确认的视频。
- 原生歌词通过 `/luna/h5/seo_track` 核对歌曲 ID，读取 `lyric.content`。按行首相对时间解析逐字标记，生成毫秒精度的 LRC。播放页沿用本地和脚本优先级，原生逐行歌词不可用时保留跨站匹配。
- 专辑读 `/luna/pc/albums/{id}`，核对 `album_info.count_tracks` 与实际曲目数。
- ID 全程使用字符串；只存储元数据白名单，不把响应中的播放、认证或授权字段传入歌曲资料。

## 账号歌单

入口：「歌单 → 在线」或「设置 → 音源 → 账号歌单」。在线页顶部保留 QQ／网易云公开歌单链接和口令导入，下方直接显示 QQ、网易云、酷狗、酷我四个平台入口。本地与在线通过顶部选择器切换。

打开平台官方网页完成登录后，点击「完成登录」。会话保存在新 Keychain namespace `LXMusic.playlist-account.v2`，采用 `WhenUnlockedThisDeviceOnly`，不与旧账号清理逻辑共用 service。登录浏览器使用临时 WebKit 数据存储，离开后清理；账号请求使用独立的临时 URLSession，不共享 Cookie、缓存和系统凭据，不跟随重定向。凭据仅附加到平台的明确 HTTPS 主机名单，不传给音源脚本或其他平台。

登录完成或重新进入已登录的平台时自动读取歌单列表，也可手动「刷新歌单」。点击歌单直接浏览和播放在线曲目，浏览不会创建本地副本。条目的 VoiceOver 自定操作和长按菜单提供「克隆到本地」；已有副本时提供「更新本地歌单」和「删除本地歌单」。重复同步按「平台＋账号 ID＋远端歌单 ID」更新原本地副本，与同名手工歌单相互独立；更新前确认替换。每张歌单完整读取、校验并通过取消检查后，才经现有资料库原子提交。业务错误、重复页、缺少曲目、取消和磁盘写入错误均不提交半张歌单。同步期间若本地副本被修改或删除，也拒绝覆盖。确认为空的远端歌单可在确认后同步为空。

本地副本更新是单向、显式操作，没有向平台写回、后台定时同步或删除远端歌单。退出登录删除凭据，保留已经同步的本地副本。旧资料库没有 `remote` 字段仍可正常读取。

整张本地歌单可通过条目的 VoiceOver 自定操作或长按菜单添加到资料库，曲目进入现有下载队列，资料库显示该歌单。`inLibrary` 可选字段保存歌单的入库状态，旧清单缺省为未入库；更新在线副本保留该状态。未完成的下载可从歌单继续添加，也可在下载管理中暂停、取消和重试。Apple Music 官方播放曲目仍需前往官方应用下载，批量添加不会逐曲打开外部应用。

「从资料库移除」保留歌单并移除其中歌曲的本机媒体，沿用单曲／专辑的共用文件规则：其他歌单或专辑引用的同一音频也会被移除；本地导入歌曲没有在线回退，因此同时清理其失效引用。操作前确认，正在下载的曲目阻止移除，索引提交失败不会删除文件。「删除歌单」仅删除歌单记录并保留音频，入口统一在歌单条目的自定操作和长按菜单中。

| 平台 | 账号歌单与曲目接口 |
| --- | --- |
| QQ | `PlaylistBaseRead.GetPlaylistByUin`、`PlaylistFavRead.CgiGetPlaylistFavInfo`、`DissInfo.CgiGetDiss`；收藏歌单还需要 `euin` |
| 网易云 | 官方 `/api/nuser/account/get`、`/api/user/playlist`、`/api/v6/playlist/detail`、`/api/v3/song/detail`；按完整 trackIds 恢复顺序 |
| 酷狗 | `gateway.kugou.com` 的 `/v7/get_all_list` 和 `/v4/get_list_all_file`；对实际发送的 JSON 计算协议签名 |
| 酷我 | HTTPS `nplserver.kuwo.cn/pl.svc` 的 `getuserlist/getlistinfo`；过滤系统占位列表 |

账号凭据存在不等同于平台保证长期有效。QQ／酷我部分目录接口可能公开可读，成功读取不能单独证明整个会话仍有效。网易云这里沿用本项目的原生 `/api` 路径，未复制参考实现的 weapi/linuxapi 加密层；是否接受用户会话需真机账号验收。酷我网页登录、酷狗网页 token 与客户端接口兼容性也需实际账号验证，失败会保留本地数据并显示错误。

## 参考来源

对照版本：`xiaoma0736/lx-music-accessible@1327687a2b90fa3a45237484362986f8c45f42c2`。

- [汽水服务与端点](https://github.com/xiaoma0736/lx-music-accessible/blob/1327687a2b90fa3a45237484362986f8c45f42c2/lx-music-accessible/src/LXMusicAccessible.Core/MusicApi/QishuiMusicService.cs)
- [个人歌单编排](https://github.com/xiaoma0736/lx-music-accessible/blob/1327687a2b90fa3a45237484362986f8c45f42c2/lx-music-accessible/src/LXMusicAccessible.Services/PlaylistImportService.cs)
- 同目录的 `NeteasePlaylistProvider.cs`、`QqPlaylistProvider.cs`、`KugouPlaylistProvider.cs`、`KuwoPlaylistProvider.cs` 和 `WinFormsLoginForms.cs`。
- `sodahub-org/libresoda@b60422e` 的 `src/soda/search.rs`、`artist.rs`、`feed.rs`、`playlist.rs`，用于核对联想、艺人、场景及游标。
- `guowenye/qishui-api@e409c10` 的 `src/qishuiClient.js`，用于核对曲目、歌词和歌单响应。
- 之前的 [目录调研](CATALOG-RESEARCH.md) 与 [音源兼容性调研](SOURCE-COMPATIBILITY.md)。

本次独立实现 Swift 适配，只参考接口契约和操作流程；没有引入 WinForms、Node 子进程、WebView2、Windows 签名器、官方客户端二进制或参考项目源码文件。

## 2026-12-17 搜索与 ID 修复调研

先前“完整搜索必须签名”的结论只适用于当时试验的 App 参数，不能外推到网页端。本次对比同一 `/luna/pc/search/playlist` 路径：仅 `aid/q/cursor/count` 返回 `extra.empty_search=1`；增加 `device_platform=web`、`channel=pc_web` 后匿名请求返回完整歌单实体与分组游标。没有引入签名服务、官方二进制、账号凭据或新依赖。

| 原始参考实现（固定版本） | 核对内容与取舍 |
| --- | --- |
| [music-lib search.go](https://github.com/guohuiyuan/music-lib/blob/1a25445d111f9d7605f5131a42001a9b977873d1/soda/search.go) | 网页端参数是本次可用搜索的关键；原实现只取首批，本项目独立补上游标续页 |
| [Yinxe/qishui-api 端点定义](https://github.com/Yinxe/qishui-api/blob/f57cdf67d1cd93d3a8d18518cef57ddc7cb79687/packages/qishui-api/src/endpoints.ts) | 对照歌单广场、搜索与详情请求字段 |
| [Yinxe 发现服务](https://github.com/Yinxe/qishui-api/blob/f57cdf67d1cd93d3a8d18518cef57ddc7cb79687/packages/qishui-core/src/services/discover.ts) | 听歌模式 ID、推荐电台 ID、歌单 ID 属于不同资源；不能相互代入 |
| [libresoda search.rs](https://github.com/sodahub-org/libresoda/blob/b60422e7f49b28ba9d9851e73aa92d79661d9c72/src/soda/search.rs) | 对比 App 搜索与联想分支；其签名要求不代表网页端也需要签名 |
| [guowenye/qishui-api](https://github.com/guowenye/qishui-api/blob/e409c10fe7441a10d370da7da61d62bbc1e5126c/src/qishuiClient.js) | 核对 `playlist_type`、实体与游标契约 |
| [mygo-music-qishui](https://github.com/lane128/mygo-music-qishui/blob/dfdc0083f90d668947bb9f83fb1f2f6cb356863e/helper/catalog-core.mjs) | 对照搜索游标、资源解析和受限响应处理；没有引入其签名或播放实现 |

歌单广场 `/luna/feed/playlist-square` 及 PC 变体本次返回随机推荐，`categories=null`，且没有下一页游标；不能据此声称支持原生分类。`discover/mix` 同样只有 `has_more`，推荐入口仍保留单次快照。场景页的改进来自完整主题搜索，技术限制只记在本文档，不增加产品说明文字。

资源一致性的修复包含：目录实体名称与实体 ID 一起使用、保存歌单类型、详情回包歌单 ID 校验、曲目资源与曲目 ID 校验，以及脚本 `songmid` 的字符串传递。用户进一步确认问题是“点击歌单本身就打不开或无法加载歌曲”。批量检查 79 张搜索歌单的首屏，复现 `7705385467953365028`「专注模式」：`count_tracks=21`，实际返回 18 个 track 与 3 个 video，省略 `has_more`，`next_cursor=23`。旧代码跳过视频后拿 18 首歌与 21 个资源比较，误报 `malformed`；修复后真实请求加载 18 首歌曲。该样本的 `resource_cnt.track_cnt=19`、`ugc_video_cnt=3`，包含不可见资源的统计也不能直接拿来替代实际可见资源总数。没有把这次详情加载错误归因于音源脚本。

## 验证边界

本轮修复的实时验证（2026-12-17）：

- 歌单搜索「粤语／快乐／通勤」分别连续读取三页，去重后约 58～60 张，目录随时间变动；每个主题的首张歌单均读取详情，并核对歌曲 ID 的脚本传递。
- 「专注模式」主题额外用公开接口沿真实游标读到第 11 批，得到 187 张去重歌单，末批 `has_more=false`；本地页大小不影响服务端游标推进。
- 混合歌单 `7705385467953365028` 真实加载 18 首歌曲，3 个视频参与完整性核对但不显示为歌曲。
- 覆盖跨页混合资源、整页视频、重复视频与循环游标、空末页、总数不齐和资源 ID 不一致的回归测试；资源不完整仍报错，不提交半张本地歌单。


可在 `ios-native` 下运行 `LX_QISHUI_LIVE=1 swift test --filter CatalogQishuiTests`，验证公开榜单、推荐、场景歌单、四类搜索、逐字歌词及完整歌单读取。测试使用实时目录，内容及可用性会随平台变化。

本轮启用汽水联网用例执行完整主机测试：888 项，16 项按条件跳过，0 失败。其中汽水用例 27 项均通过，包含混合歌单真实回归。随后补充全视频歌单的空尾页边界，汽水离线专项复测 27 项、4 项联网用例按条件跳过、0 失败；日志与探针响应保留在仓库外。 最终源码的 iOS Release 编译通过，生成未签名 `.app`；尚未安装真机验收。

以下为本轮搜索修复前的验证记录，不代表本轮重新执行全部步骤：

2026-12-17：汽水公开热歌榜实测 50 首；原生联网测试读取 30＋20 两页，读取推荐歌单及曲目后续页。第一次联网运行出现 `malformed`，之后同一实现复测通过，属于仍需观察的接口波动，不计作持续稳定验证。专辑公开探针核对一张 20 首专辑。用户提供音源对一首汽水 ID 的 128k 请求返回 HTTP 200、业务码 200 和 HTTPS 地址；未下载或试听该音频，未验证其他音质。

启用汽水联网用例的主机测试共 876 项，16 项按条件跳过，0 失败。覆盖四平台请求形状、签名向量、大整数 ID、游标、推荐列表快照、账号及站点隔离、旧资料库兼容、同步更新、失败／取消保留旧副本、并发修改保护、`qs` 声明和脚本取链信封。iOS Release 编译通过，可检查 WebKit、Keychain 和 SwiftUI 路径，但不替代真机运行。

尚未用用户账号完成四个平台的登录与私有歌单验收，尚未做真机 VoiceOver、大字体、后台和实际播放验收；也未签名、安装或发布本次构建。完整测试结果在交付说明中记录。
