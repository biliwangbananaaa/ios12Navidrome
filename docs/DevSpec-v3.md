# 极简 Navidrome 客户端（iOS 12 原生 Music 风格 · iPhone 6 & iPad 通用极致性能专版）开发文档（v3）

> v3（2026-12-31）：重写第 4 章，记录当前界面与交互，包括视觉对齐和 iPad 音响底座播放界面；同步更新第 5、6 章。第 1 ~ 3 章保留原有编号，行高与封面圆角按落地后的取值更新。

---

## 1. 项目概览与双端硬件规格基准

### 1.1 目标设备特性与性能红线
* **设备兼容性**：Xcode 配置为 **Universal（通用应用）**，Deployment Target 设为 **`iOS 12.0`**（兼容至 iOS 12.5.8），纯代码 **Swift 5 + UIKit**（零 Storyboard、零 SwiftUI、零第三方依赖库）。
* **iPhone 6 基准（1GB RAM / A8 芯片）**：
  * **物理像素分辨率**：`750 × 1334 px`（`@2x` 视网膜屏）。
  * **UIKit 逻辑点**：`375 × 667 pt`。
* **iPad 基准（兼容 iPad Air 1 / mini 2 等 1GB RAM 老款 iPad 及全系 iPad）**：
  * **逻辑分辨率**：`768 × 1024 pt`（9.7 英寸竖屏） / `1024 × 768 pt`（横屏，支持 Slide Over 与 Split View 分屏多任务）。
  * **UI 架构切换**：运行时通过 `UIDevice.current.userInterfaceIdiom == .pad` 自动切换为 **iOS 12 iPad 原生《音乐》App 分栏模式**。
* **1 像素极细线规范**：所有分割线高度严格使用 `1.0 / UIScreen.main.scale`（即 **`0.5pt`**），精确对应 `1px` 物理像素。
* **极致性能指标（真机基准）**：
  * **冷启动耗时**：`< 0.3 秒`
  * **前台滑动内存**：iPhone 6 `28 MB ~ 42 MB`；iPad `35 MB ~ 52 MB`
  * **后台熄屏播放内存**：`< 25 MB`（彻底规避 1GB 内存设备的 `Jetsam` 杀后台）
  * **列表/网格滚动帧率**：稳定 `60 FPS`（支持 10,000+ 首曲库规模）

---

## 2. 极致性能开销控制准则（A7 / A8 芯片 1GB 内存专项优化）

1. **彻底禁用 `UIVisualEffectView`（实时高斯模糊）**
   * **原因**：在 A7/A8 芯片上执行实时毛玻璃离屏渲染采样开销极高，滚动大面积列表或 iPad 多列网格时极易掉帧。
   * **替代方案**：底部播放条与标签栏改用 **完全不透明的纯色背景**（`UIColor(white: 0.98, alpha: 1.0)`）配合顶部 `0.5pt` 细分割线，GPU 离屏渲染开销降为 **0**。
2. **ImageIO 底层按需像素下采样（禁用 `UIImage(data:)`）**
   * **原因**：`UIImage(data:)` 会先在内存中解压整张原始位图，导致瞬时内存峰值暴增。
   * **替代方案**：使用底层 **ImageIO (`CGImageSourceCreateThumbnailAtIndex`)** 直接按物理像素尺寸（列表 `88×88 px`、网格 `320×320 px`、播放卡片 `520×520 px`）硬解码生成缩略图，内存占用直降 **80%**。
3. **单元格（Cell）零离屏渲染与手算布局**
   * 固定列表行高（双行 `60`，单行 `48`），关闭动态高度计算（`estimatedRowHeight = 0`）。
   * 缩略图**禁用 `cornerRadius` + `masksToBounds` 实时裁剪**，杜绝离屏渲染。
   * 简单 Cell 直接在 `layoutSubviews()` 中手算 `frame`，减少 Auto Layout 约束求解耗时。
4. **全屏播放页“按需创建，关闭即销毁”**
   * 日常听歌仅常驻轻量的 `MiniPlayerView`；点击展开时才实例化播放页。普通播放卡片加载 `520×520 px` 封面；iPad 竖屏底座页按封面边长解码，上限 `1024 px`。关闭（`dismiss`）后立即释放所有大尺寸视图与高清封面。
5. **音频流缓冲（Buffer）精细限流**
   * 设置 `playerItem.preferredForwardBufferDuration = 15`（仅提前缓冲 15 秒音频），防止 `AVPlayer` 在 Wi-Fi 下激进预加载整首无损音乐撑爆内存。
6. **原生 `URLCache` 替代本地数据库**
   * 配置全局 `URLCache(memoryCapacity: 2 * 1024 * 1024, diskCapacity: 30 * 1024 * 1024, diskPath: "subsonic_cache")`（2MB 内存 + 30MB 磁盘），由系统内核自动管理接口响应缓存。

---

## 3. 万级曲库（10,000+ 首歌曲）大规模数据专项优化规范（Agent 执行规范）

### 3.1 极致精简的 `Codable` 数据模型（内存压缩 85%）
* **强制要求**：禁止使用包含全量字段的 Subsonic 模型。JSON 解析时丢弃 `path`、`bitRate`、`suffix`、`created`、`genre` 等所有非必要字段，仅保留渲染与播放必需的 6 个字段。收藏状态由 `FavoritesStore` 单独保存 ID；专辑和艺人 ID 在跳转时按需请求。
* **内存测算**：单个精简 `Song` 结构体在 64 位系统下仅占约 `120 ~ 150 Bytes`，即使内存中同时持有 10,000 条记录，总内存占用也严格控制在 **1.5 MB 以内**。

```swift
struct Song: Codable {
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let coverArt: String?
    let duration: Int?
}

struct Album: Codable {
    let id: String
    let name: String
    let artist: String?
    let coverArt: String?
    let songCount: Int?
}
```

### 3.2 禁止全量拉取：分页加载（Pagination）与曲目截断策略
* **专辑列表（`/rest/getAlbumList2`）必须分页**：
  * 分页参数固定：`size = 40`，初始 `offset = 0`。
  * 触发时机：在 `UITableView` / `UICollectionView` 的 `willDisplay` 代理中，当渲染到 `indexPath.row >= items.count - 8` 且当前未处于加载中（`!isLoading && hasMore`）时，自动请求下一页（`offset += 40`）。
  * 终止条件：当接口返回的专辑数组 `count < 40` 时，置 `hasMore = false`，停止后续请求。
* **资料库“随机歌曲”入口策略（禁止拉取全库 10,000 首）**：
  * 严禁调用 `search3?query=""&songCount=10000`。
  * 点击“随机歌曲”入口时，默认请求 `/rest/getRandomSongs?size=100`（仅获取 100 首随机曲目），并在导航栏右侧提供“换一批”刷新按钮或下拉刷新（`UIRefreshControl`），并在列表底部提供“去搜索”按钮。
* **搜索完全下沉至服务端（Server-Side Search）**：
  * 严禁在客户端对本地数组执行 `.filter` 搜索。艺人热门歌曲回退时，允许对服务端返回的至多 100 条结果按艺人名过滤。
  * 搜索框输入采用 **`300ms` 防抖（`DispatchWorkItem` 取消前序任务）**，仅当关键词非空时请求 `/rest/search3?query=<encoded>&artistCount=5&albumCount=10&songCount=30`，把万级曲库的匹配压力完全交给 Navidrome 服务端。输入法组字期间不发请求。

### 3.3 懒加载播放队列（Lazy Audio Queue）
* **禁止预创建 `AVPlayerItem`**：即使用户在包含 `3,000` 首歌的巨型歌单中点击“随机播放”，`AudioEngine` 内存中也**只保存轻量的 `[Song]` 数组和当前播放索引 `currentIndex: Int`**。
* **单实例按需构造流**：
  * 全生命周期仅维护 **1 个 `AVPlayer` 实例**。
  * 仅在切歌瞬间（用户点击下一首或收到 `.AVPlayerItemDidPlayToEndTime` 通知），才根据 `queue[currentIndex].id` 动态拼接 `/rest/stream` URL 创建单个 `AVPlayerItem`，并设置 `item.preferredForwardBufferDuration = 15`，随后调用 `player.replaceCurrentItem(with: item)`。
* **洗牌算法（Fisher-Yates）**：开启随机播放时，直接对轻量的 `[Song]` 数组执行原地 `shuffled()` 拷贝，耗时 `< 1ms`，内存零波动。

### 3.4 万级行列表 UI 渲染防卡顿规范（60 FPS 保证）
* **关闭一切动态高度计算**：
```swift
tableView.rowHeight = 60 // 双行；最近搜索等单行用 48
tableView.estimatedRowHeight = 0
tableView.estimatedSectionHeaderHeight = 0
tableView.estimatedSectionFooterHeight = 0
```
* **异步下采样与 Cell 复用防串图校验**：
  * 单元格复用（`dequeueReusableCell`）时，先设置 `coverImageView.image = placeholderImage`，并记录当前 `cell.representedSongId = song.id`。
  * 图片下载与 `ImageIO` 下采样（`88×88 px`）必须在后台队列（`DispatchQueue.global(qos: .userInitiated)`）执行；回调回到主线程赋值前，**必须校验 `cell.representedSongId == song.id`** 后再赋值图片，防止快速滑动时封面错乱闪烁。
  * 列表 Cell 内的封面图禁用图层 `cornerRadius` 与 `shadows`。`4pt` 圆角在后台预绘制进位图，保持渲染零开销。

### 3.5 双级缓存硬上限与自动驱逐（防存储与内存爆满）
* **内存图片缓存（`NSCache`）**：
  * 设置 `imageCache.countLimit = 100`、`imageCache.totalCostLimit = 8 * 1024 * 1024`（最大占用 **8MB** 内存，cost 按解码后位图字节数 `width * height * 4` 计算）。
  * 监听 `UIApplication.didReceiveMemoryWarningNotification`，收到系统内存警告时立即调用 `imageCache.removeAllObjects()`。
* **磁盘缩略图缓存（`Caches/Covers`）**：
  * 下采样后的小图以 JPEG（压缩质量 `0.8`）写入 `Library/Caches/Covers/<coverArtId>_<size>.jpg`（单张仅 `3KB ~ 15KB`）。
  * App 启动后延迟 5 秒在后台低优先级队列（`.background`）扫描 `Covers` 目录总大小；若超过 **`50 MB`**，按文件修改时间（`contentModificationDateKey`）从旧到新清理至 `30 MB` 以下。

---

## 4. iOS 12 原生 Apple Music 视觉与双端交互规范

本章记录 MiniMusic 当前的界面与交互。

* 数值和行为以 `MiniMusic/` 下的 Swift 源码为准。本轮改动已通过类型检查，界面布局和手势尚待真机验证。
* 设计稿：[MiniMusic Figma 文件](https://www.figma.com/design/hjzkU4qwrFsmfVwTxXXKR8)。

### 4.1 全局视觉基础

颜色集中定义在 `AppDelegate.swift` 的 `Theme` 中，全部为静态颜色，固定使用浅色外观。

| 用途 | `Theme` 常量 | 色值 |
| :--- | :--- | :--- |
| 强调色（全局 tint、返回键、选中、正在播放） | `accent` | `#FA2D48` |
| 主背景 | `background` | `#FFFFFF` |
| 强调浅底 | `accentSoft` | `#FEEAEC` |
| iPad 侧栏、底栏、设置页背景 | `sidebarBackground` / `barBackground` | `#F7F7F9` |
| 1px 分割线 | `separator` | `#E5E5EA` |
| 滑轨 | `track` | `#D8D8DE` |
| 主要文字 | `primaryText` | `#000000` |
| 次要文字 | `secondaryText` | `#6E6E73` |
| 箭头、非当前歌词 | `tertiaryText` / `chevronGray` | `#AEAEB2` |
| 未激活图标 | `iconSecondary` | `#8E8E93` |
| 连接成功 | `success` | `#1E8E3E` |
| 按钮、输入框填充 | `buttonBackground` | `#F2F2F7` |

* **字体**：系统字体。大标题 `34pt` Bold，详情标题 `22pt` Bold，导航标题 `17pt` Bold，分区标题 `20pt` Bold；列表主文字 `16pt`、副文字 `13pt`；网格主文字 `14pt` Medium、副文字 `12pt`。时间使用等宽数字。
* **图标**：全部由 `IconFactory` 用矢量路径绘制，不使用 `UIImage(systemName:)`。AirPlay 直接使用系统 `AVRoutePickerView`。
* **导航**：`UINavigationBar` 与 `UITabBar` 关闭半透明，用自绘细线代替系统阴影。iPhone 三个标签的根页隐藏系统导航栏，改用 `64pt` 标题栏；推入的二级页面使用标准标题。
* **封面尺寸**（解码像素 / 向服务端请求的 `size`）：列表 `88 / 150`，艺人头像 `240 / 240`，网格与详情头 `320 / 320`，播放卡片 `520 / 520`，底座页大封面最高 `1024`。列表缩略图 `4pt` 圆角在后台预绘制。
* **行高**：双行 `60pt`，最近搜索等单行 `48pt`。
* **触感与动效**：播放控制、长按等操作触发轻触感反馈。当前播放的歌曲标题变红，并显示三柱音律条（`SoundWaveIndicatorView`）。

### 4.2 信息架构与导航

```text
iPhone（3 个标签，各自独立的导航栈）
├── 资料库 ── 我喜欢 / 艺人 → 艺人详情 → 热门歌曲 / 专辑 / 随机歌曲 / 最近添加网格
│   └── 右上角头像 → 账号与设置（模态）
├── 歌单 ── 歌单详情
└── 搜索

iPad（UISplitViewController）
├── 侧栏顶部：头像 → 账号与设置（模态）；搜索框
├── 资料库：最近添加（默认）/ 我喜欢 / 艺人 / 专辑 / 随机歌曲
└── 歌单：云端歌单直达
```

* 首次启动且未配置服务器时，弹出连接引导页。未配置时点头像也会打开引导页。
* `MainContainerController.openDetail(_:)`：先收起已弹出的界面，再把详情页推入当前导航栈（iPad 为右侧详情栈）。
* `MainContainerController.openSearch()`：iPhone 切到搜索标签并聚焦输入框；iPad 展开侧栏并聚焦侧栏搜索框。

### 4.3 iPhone 与 iPad 主框架

**iPhone（仅竖屏）**

* 底部为贴边 `UITabBar`，三个标签：**资料库、歌单、搜索**，图标 `24pt`，选中时切换为实心态并着强调色。
* 迷你播放条高 `60pt`，紧贴标签栏上方：左侧 `44×44` 封面、歌名与艺人，右侧黑色播放/暂停与下一首按钮。
* 播放条显示时，各页面通过 `additionalSafeAreaInsets.bottom` 让出 `60pt`。

**iPad（横竖屏）**

* `UISplitViewController`，`preferredDisplayMode = .allVisible`，侧栏固定 `320pt`，右缘有竖向细线。窄屏分屏时折叠为抽屉，可通过导航栏菜单按钮或侧滑打开。
* 侧栏自上而下：`48pt` 标题行（“资料库”、用户名、`32pt` 头像）、`48pt` 搜索区、“资料库”与“歌单”两组。行高 `44pt`，选中行为 10% 强调色底加红字。下拉刷新歌单。
* 侧栏输入后，右侧原地显示搜索结果；清空后恢复原栏目。
* 迷你播放条高 `60pt`，贯穿全宽：`46×46` 封面、歌名与艺人，右侧上一首、播放/暂停、下一首。

**迷你播放条共同行为**：没有当前歌曲时隐藏；底边有 `2pt` 红色进度线；点按钮以外的区域打开播放页。

### 4.4 浏览页面

![浏览与搜索](images/02-browse.png)

* **资料库首页**：隐藏系统导航栏，改用 `64pt` 固定标题栏，左侧“资料库”，右侧 `34pt` 头像。歌单和搜索根页同样使用 `64pt` 标题栏。下方是四个 `52pt` 入口（我喜欢、艺人、专辑、随机歌曲），按下时底色变灰；再往下是“最近添加”专辑网格。
* **专辑网格**：左右边距与列间距 `16pt`，行间距 `20pt`。iPhone 2 列；iPad 详情区宽度 ≥ `620pt` 为 4 列，≥ `400pt` 为 3 列，更窄为 2 列。
* **专辑排序**：专辑页右上角“排序”，可选按名称（默认）、按艺人、最近添加、最近播放、最常播放、随机。选择保存在 `mm_album_sort`，切换后回到顶部重新分页加载。
* **艺人列表**：按首字母分组的圆形头像网格，右侧带字母索引。通常 3 列，iPad 宽度 ≥ `620pt` 时 4 列。
* **艺人详情**：`286pt` 头部，含 `116pt` 圆形头像、艺人名、专辑数和“播放 / 随机播放”，下方为专辑网格。“播放 / 随机播放”最多取 60 首；右上角“热门歌曲”进入最多 50 首的列表。
* **歌单列表**（iPhone）：`60pt` 行，显示封面、名称和歌曲数。
* 以上浏览页均支持下拉刷新。

### 4.5 曲目页

`SongListViewController` 供专辑、歌单、艺人热门歌曲、随机歌曲和“我喜欢”共用。

* **头部**（`218pt`）：左侧 `132pt` 封面（无封面时显示音符占位），右侧标题、副标题和数量；下方并排“播放”“随机播放”。“播放”为红底白字，“随机播放”为灰底红字，列表为空时禁用。
* **行**（`60pt`）：专辑内显示序号，其他来源显示 `44pt`、`4pt` 圆角封面；随后是歌名与艺人、时长和“…”按钮。
* **点按**：用当前列表替换队列并从该曲开始，沿用当前的随机开关。
* **左滑**：“下一首播放”。**点“…”或长按**：打开歌曲操作菜单（4.7）。
* **随机歌曲**：右上角“换一批”或下拉刷新；列表底部提供“去搜索”按钮。
* **我喜欢**：取消收藏后立即移除该行；在别处新增的收藏于下次进入时刷新。

### 4.6 搜索

![搜索与连接](images/03-search-connect.png)

* 结果按艺人、专辑、歌曲分组，加载时导航栏右侧显示指示器。
* `300ms` 防抖。拼音等输入法组字期间不发请求，确认候选词后再搜。iPhone 搜索、iPad 侧栏搜索和清单内搜索都遵循此规则。
* **最近搜索**：本地最多保存 8 条，忽略大小写去重。只在按下搜索键、点开结果或打开结果菜单时记录。可单条删除或全部清空。该列表只在 iPhone 搜索页展示。
* **点歌曲**：插入到当前歌曲之后立即播放，保留原队列；若点的就是当前歌曲，暂停时恢复播放。
* 搜索结果中的歌曲同样支持“…”和长按菜单。

### 4.7 歌曲操作菜单

`SongActions` 与 `MoreActionSheetController` 为播放页、曲目列表和搜索结果提供同一套菜单。菜单贴底居中，最大宽度 `420pt`，下方是独立的“取消”按钮。

| 操作 | 列表 / 搜索 | 播放页 | 说明 |
| :--- | :---: | :---: | :--- |
| 顶部歌曲信息 → 前往专辑 | 有 | 有 | 在专辑页内或歌曲没有专辑名时不可点 |
| 喜欢 / 取消喜欢 | 有 | 无 | 播放页用心形按钮 |
| 下一首播放 | 有 | 无 | 插到当前歌曲之后 |
| 添加到队尾 | 有 | 无 | 追加到队列末尾 |
| 添加到歌单… | 有 | 有 | 从已有云端歌单中选择 |
| 前往艺人 | 有 | 有 | 歌曲有艺人名时显示 |
| 分享歌曲… | 有 | 有 | 分享“歌名 - 艺人 - 专辑”文本 |

* 队列为空时，“下一首播放”和“添加到队尾”会直接开始播放。
* 前往专辑或艺人时，按需请求 `/rest/getSong` 取得 ID。
* **收藏**由 `FavoritesStore` 单独缓存歌曲 ID，启动 1 秒后及切换服务器后同步。切换时立即更新界面，失败则回滚。本次启动尚未同步成功时，先同步再执行收藏。

### 4.8 播放页

![播放](images/01-player.png)

**呈现与关闭**

* iPhone：自定义底部卡片，顶部位于状态栏下 `6pt`，上圆角 `14pt`，背景压暗 28%。点击顶部拖动条或下拉关闭；下拉超过 `120pt` 或速度超过 `850pt/s` 时关闭，否则回弹。下拉 `0 ~ 75pt` 期间，拖动条由 ∨ 形拉直。
* iPad 横屏或宽度不足 `700pt` 的分屏：`.formSheet` 居中卡片 `540×620`，布局与 iPhone 相同，点顶部拖动条关闭。
* iPad 竖屏且宽度 ≥ `700pt`：打开 4.12 的底座播放页。旋转到横屏或进入窄分屏时，收起底座页并改用居中卡片。

![iPad 播放](images/04-ipad-player.png)

**首屏自上而下**（左右边距 `24pt`）

1. 封面 / 歌词横向分页区，下方两个分页点。封面最大 `286pt`，暂停时以弹簧动画缩至 `0.82` 倍。
2. 歌名（`22pt` Bold）与“艺人 — 专辑”（次要文字色）；右侧为心形收藏和“更多”。
3. 进度条、已播时间、剩余时间，缓冲指示居中。
4. 上一首、播放/暂停、下一首。播放超过 3 秒时点上一首会回到开头。
5. 音量条（`MPVolumeView`）。
6. 三个纯图标：歌词、AirPlay、待播清单，激活时为强调色。

**进度条**：触摸区左右外扩 `16pt`、上下外扩 `12pt`。按在轨道任意位置可相对拖动；拖动时只更新时间，松手（含在范围外松手）才跳转，被系统打断则恢复原进度。

**歌词**：左滑或点歌词图标进入，首次进入才加载。`20pt` Bold，当前句为黑色并放大，其余为浅灰。点某句跳转；手动滚动后暂停自动跟随 3 秒。无时间轴的歌词按纯文本显示。

**待播清单**：与首屏同在一个 `UITableView` 中，上滑或点清单图标进入。

* 顶部显示数量、随机开关、循环（关 → 列表循环 → 单曲循环）和“+”。
* 点按某首立即播放并回到首屏；左滑删除。
* 按住右侧手柄或长按整行 `0.35s` 拖动排序，靠近上下边缘自动滚动，松手时提交。拖动中播放状态变化则放弃本次拖动。
* 点“+”展开搜索（最多 20 首）。可连续添加，按点选顺序排在当前歌曲之后，已添加项显示“已添加”。

**播放状态**：进度刷新间隔为迷你播放条 1 秒、播放页 0.5 秒、歌词 0.2 秒。切歌和进入后台时保存最多 100 首队列及进度、随机、循环状态，冷启动后恢复但不自动播放。播放失败时记住进度，点“重试”或播放键重新加载。

### 4.9 连接引导与设置

* **连接引导**（`OnboardingViewController`）：标题“连接你的音乐库”，含服务器地址、用户名、密码三个输入框，红色“连接”按钮和“稍后再说”。错误显示在按钮上方；成功后关闭并提示“已连接到音乐库”。iPad 上为 `480×600` 表单。
* **账号与设置**：分组列表，依次为个人资料（名字、5 种头像底色或相册照片）、Navidrome 服务器、测试并保存连接与连接状态、流媒体音质、清除缓存。iPad 上为 `540×640` 表单。
* 个人资料和音质即时保存，音质在下一次播放时生效。
* 修改过连接信息后点“完成”，先测试并保存。失败时弹窗提供“继续编辑”和“放弃修改”，原配置保持不变。

### 4.10 反馈、状态与无障碍

* **轻提示**（`Toast`）：显示在窗口顶部，覆盖弹窗且避开键盘，同一时间只保留一条。普通提示停留 `1.8s`；带“重试”的停留 `5s`，点提示其他位置可关闭。VoiceOver 开启时延长 4 秒。
* **页面状态**：无内容时在页面内显示加载、空或错误文字，错误可点击重试。首页和艺人详情把状态放在专辑区域，避免遮挡上方内容。
* **已有内容时刷新失败**：保留内容，用带“重试”的轻提示告知。翻页失败后暂停自动翻页，直到用户重试或再次拖动。
* **无障碍**：纯图标按钮提供 `accessibilityLabel`，开关类按钮提供状态值；歌曲行提供“更多操作”自定义动作；菜单支持 VoiceOver 退出手势；轻提示同步播报。

### 4.11 视觉对齐

以下取值已写入 `Theme` 和各页面。行高保持固定，缩略图圆角在后台预绘制。

| 颜色 | 设计值 | 用途 |
| :--- | :--- | :--- |
| `accent/default` | `#FA2D48` | 主操作、选中、正在播放 |
| `accent/soft` | `#FEEAEC` | 选中背景 |
| `accent/on` | `#FFFFFF` | 强调色上的文字 |
| `surface/base` | `#FFFFFF` | 主背景 |
| `surface/bar` | `#F7F7F9` | 底栏、侧栏 |
| `surface/fill` | `#F2F2F7` | 次按钮、输入框 |
| `line/separator` | `#E5E5EA` | 分割线 |
| `line/track` | `#D8D8DE` | 滑轨 |
| `text/primary` | `#000000` | 标题与正文 |
| `text/secondary` | `#6E6E73` | 次要文字，对比度约 5:1 |
| `text/tertiary` | `#AEAEB2` | 箭头、非当前歌词 |
| `icon/secondary` | `#8E8E93` | 次要图标 |
| `status/success` | `#1E8E3E` | 连接成功 |

| 层级 | 字号 / 行高 | 字重 |
| :--- | :--- | :--- |
| L1 页面大标题 | 34 / 42 | Bold |
| L2 详情标题 | 22 / 28 | Bold |
| L3 分区标题 | 20 / 26 | Bold |
| L3 导航标题 | 17 / 22 | Semibold |
| L4 正文 / 正文强调 | 16 / 22 | Regular / Semibold |
| L5 辅助信息 / 分组标签 | 13 / 18 | Regular / Semibold |
| L6 说明 | 12 / 16 | Regular |
| L6 标签栏 | 10 / 12 | Medium |

* 间距 `4 / 8 / 12 / 16 / 24`；页边距 `16`，播放页 `24`。
* 圆角：缩略图 `4`，卡片与按钮 `8`，弹层 `12`。

### 4.12 iPad 竖屏音响底座播放界面

面向 iPad 竖放在音响底座上的场景，放大封面、文字和控件，便于隔一段距离观看和操作。[查看 Figma 设计稿](https://www.figma.com/design/hjzkU4qwrFsmfVwTxXXKR8?node-id=7-2876)。

![iPad 竖屏音响底座播放界面](images/05-ipad-dock-player.png)

以下尺寸基于 `768×1024`。

* **容器**：接近全屏的白色卡片，左右和底部留 `12pt`，顶部距状态栏 `4pt`，圆角 `20pt`，外围为 `#1C1C1E`。内边距左右 `36pt`、上 `8pt`、下 `20pt`。
* **顶栏**（`56pt`）：左为收起，中间“正在播放”，右为更多。
* **封面模式**：封面随可用高度自适应，约 `517pt`，圆角 `16pt`。下方歌名 `34pt` Bold，“艺人 — 专辑” `22pt`，右侧心形按钮 `56pt`。
* **控制区**：三种模式下都固定在底部。进度与音量轨道高 `6pt`，时间 `16pt`。主控依次为随机（`56pt`）、上一首（`80pt`）、播放/暂停（`96pt` 黑色实心圆）、下一首、循环。
* **底部图标行**：只放歌词、AirPlay、清单三个 `28pt` 图标，三等分，行高 `48pt`，**不加文字和底色**。未激活为灰色，激活为强调色；再次点已激活的歌词或清单图标回到封面。
* **歌词模式**：顶部收为 `72pt` 小封面加歌名（`24 / 17pt`）。歌词居中，当前句 `44pt`，其余 `30pt`，行间距 `28pt`。
* **清单模式**：同样使用紧凑头部，标题“接下来播放”旁显示数量和“+”。行高 `80pt`，封面 `60pt`，文字 `20 / 16pt`，右侧保留拖动手柄。

实现位于 `DockPlayerController`。iPad 竖屏且宽度 ≥ `700pt` 时，点迷你播放条打开此页；横屏和窄分屏仍用居中卡片。大封面按显示边长解码，上限 `1024px`。此页显示期间关闭自动锁屏，离开后恢复原设置。清单在非添加状态下进入编辑模式，以便拖动排序；左滑删除在编辑模式下不可用，添加歌曲时退出编辑。

---

## 5. Subsonic / OpenSubsonic API 对接规范

* **协议版本**：`v=1.16.1`，返回格式 `f=json`，请求超时 25 秒。
* **Token 鉴权参数**（所有请求必带）：
  * `u`: 用户名
  * `s`: 随机 6 位盐值（Salt），每次安装生成后固定，使 URL 稳定以命中 `URLCache`
  * `t`: `MD5(密码 + Salt)` 小写 32 位十六进制字符串（使用系统原生 `CommonCrypto` 计算）
  * `v=1.16.1&c=MiniMusic&f=json`（封面与音频流不带 `f`）
* **凭据存储**：服务器地址和用户名存 `UserDefaults`。密码存钥匙串（`AfterFirstUnlockThisDeviceOnly`），旧的明文密码在启动时迁移；仅当钥匙串不可用时回退到 `UserDefaults`。

| 功能 | API 路径 | 关键参数 | 说明 |
| :--- | :--- | :--- | :--- |
| **连通测试** | `/rest/ping` | 无 | 检查 `subsonic-response.status == "ok"` |
| **分页获取专辑** | `/rest/getAlbumList2` | `type`, `size=40`, `offset` | `type` 取 `newest` / `alphabeticalByName` / `alphabeticalByArtist` / `recent` / `frequent` / `random` |
| **随机推荐歌曲** | `/rest/getRandomSongs` | `size=100` | 用于“随机歌曲”入口 |
| **专辑详情** | `/rest/getAlbum` | `id` | 返回专辑元数据与 `song` 数组 |
| **艺人列表** | `/rest/getArtists` | 无 | 按首字母索引返回所有艺人 |
| **艺人详情** | `/rest/getArtist` | `id` | 返回艺人信息与专辑 |
| **艺人热门歌曲** | `/rest/getTopSongs` | `artist`, `count` | 无结果或服务端报错时，用 `search3`（`songCount=100`）并按艺人名过滤；仍为空则依次取前 5 张专辑的曲目 |
| **歌曲关联信息** | `/rest/getSong` | `id` | 仅取 `albumId`、`artistId`，用于跳转 |
| **歌单列表** | `/rest/getPlaylists` | 无 | 不走缓存 |
| **歌单详情** | `/rest/getPlaylist` | `id` | 返回歌单内曲目列表 |
| **添加到歌单** | `/rest/updatePlaylist` | `playlistId`, `songIdToAdd` | |
| **收藏列表** | `/rest/getStarred2` | 无 | 不走缓存，同时刷新 `FavoritesStore` |
| **收藏 / 取消** | `/rest/star`、`/rest/unstar` | `id` | |
| **服务端搜索** | `/rest/search3` | `query`, `artistCount=5`, `albumCount=10`, `songCount=30` | 严禁传空字符串；清单内搜索只取 20 首歌曲 |
| **歌词** | `/rest/getLyricsBySongId` | `id` | OpenSubsonic，优先带时间轴的歌词 |
| **歌词回退** | `/rest/getLyrics` | `title`, `artist` | 客户端解析 LRC 或纯文本 |
| **获取封面** | `/rest/getCoverArt` | `id`, `size=150` / `240` / `320` / `520`，底座页最高 `1024` | 按视图尺寸传参 |
| **音频流直链** | `/rest/stream` | `id`, `maxBitRate=320` / `192`, `format=mp3` | 原始音质不传 `maxBitRate` 与 `format` |

**本地存储键**（`UserDefaults`）：`mm_serverURL`、`mm_username`、`mm_salt`、`mm_quality`、`mm_password`（仅回退时）、`mm_favorite_ids`、`mm_last_session`、`mm_album_sort`、`mm_recent_searches`、`mm_profile_name`、`mm_profile_color_index`。头像照片存为 `Documents/profile_avatar.jpg`。

---

## 6. 极简通用工程目录结构（10 个核心文件）

辅助视图与辅助控制器就近放在所属文件中。

```text
MiniMusic/
├── AppDelegate.swift               // 启动、Theme、IconFactory、Haptic、音律条、个人资料与头像、Toast、输入法组字检测
├── SubsonicAPI.swift               // 精简模型、鉴权与钥匙串、各接口、歌词解析、FavoritesStore
├── AudioEngine.swift               // 懒加载队列、队列编辑、失败重试、断点续播、锁屏控制
├── ImageDownsampler.swift          // ImageIO 下采样、8MB 内存缓存、磁盘缓存清理、CoverImageView
├── MainContainerController.swift   // iPhone 3 标签 / iPad 分栏、跨页跳转、迷你播放条、设置页、连接引导页
├── iPadSidebarController.swift     // iPad 320pt 侧栏
├── LibraryViewController.swift     // 资料库、专辑与艺人网格、艺人详情、歌单列表、搜索页与搜索历史
├── SongListViewController.swift    // 通用曲目页
├── PlayerSheetController.swift     // 播放页、歌词、待播清单、进度条、歌曲操作菜单、卡片转场
└── DockPlayerController.swift      // iPad 竖屏音响底座播放页
```

---

## 7. Xcode 工程配置与侧载部署清单

1. **通用设备与最低版本**：
   * `General -> Deployment Info -> Devices` 勾选 **Universal**。
   * `Build Settings -> IPHONEOS_DEPLOYMENT_TARGET` 设为 **`12.0`**，确保 `ARCHS` 包含 `arm64`。
2. **后台音频权限**：`Signing & Capabilities` -> `+ Capability` -> `Background Modes` -> 勾选 **`Audio, AirPlay, and Picture in Picture`**。
3. **局域网 HTTP 白名单**：`Info.plist` 添加 `NSAppTransportSecurity` -> `NSAllowsArbitraryLoads = YES`（允许内网 `http://192.168.x.x:4533` 访问）。
4. **相册权限与外观**：`Info.plist` 声明 `NSPhotoLibraryUsageDescription`（选择头像）和 `UIUserInterfaceStyle = Light`。
5. **打包与安装**：
   * 通过 Xcode `Product -> Archive -> Distribute App -> Debugging` 导出 `.ipa`。
   * **不越狱设备**：使用 **Sideloadly** 配合 Wi-Fi 自动续签安装（首次需在设备 `设置 -> 通用 -> 设备管理` 信任开发者证书）。
   * **越狱设备**（Chimera / unc0ver）：安装 **AppSync Unified** 后直接导入 `.ipa` 永久使用。
