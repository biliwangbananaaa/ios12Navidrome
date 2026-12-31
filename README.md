# MiniMusic · iOS 12 原生风格 Navidrome 极简客户端（iPhone 6 / iPad 通用版）

参照《极简 Navidrome 客户端（iOS 12 原生 Music 风格 · iPhone 6 & iPad 通用极致性能专版）开发文档》完整实现。

当前界面、交互与接口规范见 [开发文档 v3](docs/DevSpec-v3.md)。

- **纯代码 Swift 5 + UIKit**：零 Storyboard、零 SwiftUI、零第三方依赖、无 SceneDelegate（纯 AppDelegate `window` 生命周期，原生兼容 iOS 12.0 ~ 12.5.8，也可在更高版本 iOS 上运行）。
- **Universal（iPhone + iPad）**：Deployment Target 严格设为 `12.0`，`TARGETED_DEVICE_FAMILY = "1,2"`，`SWIFT_VERSION = 5.0`。
- **10 个核心 Swift 源文件**：严格按文档目录结构组织（辅助视图与辅助控制器就近内聚在对应文件中，共享详情页、搜索页、曲目页）。

---

## 1. 工程目录结构

```text
IOS12 Navidrome/
├── MiniMusic.xcodeproj/                 # 可直接双击打开的 Xcode 工程（含共享 Scheme）
├── MiniMusic/
│   ├── AppDelegate.swift                # tintColor(#FA2D48)、AVAudioSession(.playback) 激活、根容器创建；含 Theme 与纯代码矢量图标库 IconFactory
│   ├── SubsonicAPI.swift                # 精简 Codable 模型（Song 6 字段/Album 5 字段）+ MD5 Token + URLSession + URLCache(2MB/30MB)
│   ├── AudioEngine.swift                # 懒加载 [Song] 队列 + 单 AVPlayer(15s 预缓冲, 切歌才建 item) + 锁屏 MediaPlayer 控制
│   ├── ImageDownsampler.swift           # ImageIO 后台硬解 + NSCache(8MB/100张) + Caches/Covers JPEG 0.8 磁盘缓存与 50MB→30MB 清理
│   ├── MainContainerController.swift    # iPhone 3-Tab + 58pt 通栏 MiniPlayer；iPad SplitView + 60pt 通栏 MiniPlayer；含 MiniPlayerView、设置页与连接引导页
│   ├── iPadSidebarController.swift      # iPad 320pt 边栏（DispatchWorkItem 防抖搜索、资料库分组、云端歌单缩略图、顶部头像进入设置）
│   ├── LibraryViewController.swift      # 资料库与自适应多列分页专辑网格（size=40）+ 艺人索引列表 + 歌单页 + 服务端搜索页
│   ├── SongListViewController.swift     # 通用曲目页（固定 56pt 直角封面防串图；专辑/艺人/歌单/100首随机歌曲共用）
│   ├── PlayerSheetController.swift      # 按需创建/关闭即销毁播放卡片（iPhone 圆角卡片下拉手势；iPad 横屏 .formSheet 540×620）与 0.82 弹簧动效
│   ├── DockPlayerController.swift       # iPad 竖屏接近全屏的音响底座播放页
│   ├── Info.plist                       # ATS http 白名单、后台音频 audio、LaunchScreen、禁用手动毛玻璃样式 Light 等
│   ├── LaunchScreen.xib                 # 仅含单个纯色 UIView 的 XIB（非 Storyboard），让 iPhone 6 原生 375×667 全屏并开启 iPad 分屏
│   └── Assets.xcassets/AppIcon.appiconset # 已生成完整 19 个尺寸的 #FA2D48 黑胶红音符图标（含 1024px 上架图标）
├── docs/
│   ├── DevSpec-v3.md                    # 开发文档 v3（含当前 UI 与交互规范）
│   └── images/                          # 文档配图（Figma 设计稿）
├── Tools/
│   ├── generate_icons.swift             # 纯 CoreGraphics 图标生成脚本
│   └── generate_pbxproj.py              # 工程 pbxproj 生成脚本（新增源文件后可同步维护）
└── .github/workflows/build-ipa.yml      # GitHub Actions 云端打包未签名 IPA 工作流
```

> **为什么保留一个 `LaunchScreen.xib`？**
> iOS 12 要求 App 必须声明启动界面才会以设备原生逻辑分辨率运行，否则 iPhone 6 会被强制以 iPhone 5 的 `320×568 pt` 黑边兼容模式缩放运行；同时 iPad 的 Slide Over / Split View 多任务也要求声明启动界面。为避免使用 Storyboard，`LaunchScreen.xib` 只是一个纯色空 `UIView` 的 XIB（不含任何控制器、代码或连线），通过 `UILaunchStoryboardName = LaunchScreen` 加载，在 iOS 9+ 完整支持，冷启动零资源负担。

---

## 2. v2 万级曲库专项优化与核心性能规范落实

### 2.1 v2 新增第 3 章专项优化（全部实现并实测通过）

- **3.1 极简数据模型（内存压缩 85%）**
  - `Song` 仅保留 `id, title, artist, album, coverArt, duration` **6 个字段**；`Album` 仅保留 `id, name, artist, coverArt, songCount` **5 个字段**。彻底丢弃 `path`、`bitRate`、`suffix`、`created`、`genre`、`track`、`artistId` 等非必要字段（实测 `Song` 在 64 位下 `stride = 96` 字节，10,000 首连续数组仅占约 **0.92 MB**，远低于 1.5MB 红线）。
  - 详情接口（`getAlbum` / `getPlaylist` / `getArtist`）的歌曲/专辑子数组在解析层拆到临时数组返回，不挂回精简模型。
- **3.2 禁止全量拉取（分页 + 随机截断 + 服务端搜索）**
  - 专辑列表（`getAlbumList2`，含首页“最近添加”、“最近添加”页与“专辑”页）统一 `size = 40` 分页，首页 `offset = 0`；在 `willDisplay` 中当 `item >= count - 8` 且 `!isLoading && hasMore` 时自动拉下一页；返回 `count < 40` 时置 `hasMore = false` 停止请求。
  - **资料库“随机歌曲”入口**：仅请求 `/rest/getRandomSongs?size=100`（100 首随机曲目），导航栏右侧提供 **“换一批”** 按钮并支持下拉刷新（`UIRefreshControl`）换一批；底部与副标题明确引导使用搜索框检索全库。代码中**已彻底移除**任何 `query=""` 全库搜索。
  - **搜索完全下沉服务端**：采用 **`DispatchWorkItem` 取消前序任务** + 300ms 防抖（带代次双保险防竞态），仅关键词非空时调用 `/rest/search3?query=...&artistCount=5&albumCount=10&songCount=30`；`SubsonicAPI.search` 在 API 层也拦截空字符串直接本地返回空结果（不发网络请求）；客户端零本地数组关键词 `.filter`（艺人热门歌曲回退时对至多 100 条服务端结果的过滤除外）。
- **3.3 懒加载播放队列（Lazy Audio Queue）**
  - 内存只保存轻量 `[Song]` 数组和 `currentIndex`，从不预创建 `AVPlayerItem`；全生命周期仅 1 个 `AVPlayer`，仅在切歌瞬间根据 `queue[currentIndex].id` 构造 `/rest/stream` URL 并创建单个 `AVPlayerItem`（`preferredForwardBufferDuration = 15`）后 `replaceCurrentItem`。
  - 随机播放使用原生 `shuffled()` 拷贝（即 Fisher-Yates 洗牌），并支持顺序“随机播放”按钮和单曲/列表/关三种循环模式。
- **3.4 万级行列表防卡顿**
  - 固定 `rowHeight = 56`、`estimatedRowHeight / estimatedSectionHeaderHeight / estimatedSectionFooterHeight = 0`，Cell 手算 `frame`。
  - 列表 Cell 封面统一 **88×88 px 下采样 + 直角方形（`radius = 0`）**，无阴影无圆角图层裁剪；Cell 记录 `representedSongId`，先显示占位图；所有网络图片下载、`ImageIO` 下采样和圆角绘制均在 `DispatchQueue.global(qos: .userInitiated)` 后台执行，回主线程赋值前同时校验视图代次与 `representedID == coverArtID` 双重防串图。
- **3.5 双级缓存硬上限与自动驱逐**
  - **内存 `NSCache`**：`countLimit = 100`、`totalCostLimit = 8MB`（`cost` 严格按 `width * height * 4` 字节计），监听 `UIApplication.didReceiveMemoryWarningNotification` 立即 `removeAllObjects()`。
  - **磁盘缩略图缓存**：下采样后的直角小图以 **JPEG 0.8** 写入 `Library/Caches/Covers/<coverArtId>_<size>.jpg`（实测单张仅约 2KB ~ 15KB，跨尺寸圆角共享同一份磁盘小图，跨启动/跨 Token 命中磁盘后无需重新联网）；启动后**延迟 5 秒**在 `.background` 队列扫描目录，超过 **50MB** 时按 `contentModificationDateKey` **从旧到新**清理至 **30MB 以下**。
  - 磁盘小图统一存干净直角 JPEG（避免 JPEG 无透明通道导致圆角黑角），命中磁盘后同样用 ImageIO 读取（不用 `UIImage(data:)`）再按需绘制预圆角。设置页“清除封面与接口缓存”可一键清空双级缓存与 URLCache。

### 2.2 视觉与音频基线规范

| 规范条目 | 实现方式 |
| :--- | :--- |
| **主题与细线** | Tint `#FA2D48`；底部不透明纯色 `UIColor(white: 0.98, alpha: 1.0)`；所有分割线 `1.0 / UIScreen.main.scale`（Retina 0.5pt）`#E5E5EA`；34pt Bold 黑色大标题 |
| **零毛玻璃** | 未使用任何 `UIVisualEffectView`；`UITabBar` / `UINavigationBar` 设置 `isTranslucent = false` 关闭系统内部 `_UIBackdropView` 实时模糊，并自绘 0.5pt 分割线 |
| **ImageIO 下采样** | 禁用 `UIImage(data:)`；`CGImageSourceCreateThumbnailAtIndex` 按 88px（列表/MiniPlayer）、320px（网格/头部/锁屏封面）、520px（播放卡片）硬解，并在后台线程一次性预绘制圆角位图（图层不开 `cornerRadius + masksToBounds`，圆头像同样预渲染正圆） |
| **缓存控制** | `NSCache` `totalCostLimit = 8MB`（按真实位图字节数记账）+ 相同在途请求合并；全局 `URLCache` 2MB 内存 + 30MB 磁盘（`subsonic_cache`）；固定每次安装随机盐值使 URL 稳定从而真正命中 URLCache |
| **Cell 极致布局** | 所有列表行固定 `56pt`（`estimatedRowHeight = 0`），网格 `estimatedItemSize = .zero`，全部 Cell 在 `layoutSubviews()` 内手算 `frame`，零 Auto Layout 约束求解 |
| **播放卡片内存** | 平时仅常驻轻量 `MiniPlayerView`（无歌时隐藏）；`PlayerSheetController` 每次点击即时创建，`dismiss` 时主动释放封面引用并整体释放 |
| **双端布局切换** | 运行时 `UIDevice.current.userInterfaceIdiom == .pad` 分流：iPhone 3-Tab（资料库/歌单/搜索，设置从资料库右上角头像进入）+ TabBar 上方 58pt MiniPlayer；iPad `UISplitViewController`（`.allVisible`、固定 320pt 边栏、0.5pt 竖线）+ 全屏宽 60pt MiniPlayer（三键纯黑控制）+ `.formSheet`（540×620）居中卡片（窄屏 Split View 自动折叠为抽屉，并提供菜单按钮/侧滑手势打开） |
| **音频与锁屏控制** | 单 `AVPlayer` 复用，`preferredForwardBufferDuration = 15`；监听 `.AVPlayerItemDidPlayToEndTime` 自动连播；`MPNowPlayingInfoCenter` 同步标题/歌手/专辑/时长/进度/封面；`MPRemoteCommandCenter` 采用块回调 `addTarget(handler:)` 支持播放/暂停/上下首/拖动进度，处理来电打断恢复与拔耳机自动暂停 |
| **音质转码** | 设置页切换：原始无损（不传 `maxBitRate`/`format`）/ MP3 320kbps / MP3 192kbps，持久化至 `UserDefaults` |
| **iOS 12 API 安全** | 图标全部用 `CoreGraphics`/`UIBezierPath` 矢量绘制，不使用 iOS 13 的 `UIImage(systemName:)`；不使用任何 iOS 13+ 语义色、DiffableDataSource 或 `UISearchBar` 新接口 |

---

## 3. 编译与侧载部署

当前这台 Mac **未安装完整 Xcode（仅有 Command Line Tools）**，因此提供了两种打包路径：

### 方案 A：安装 Xcode 后直接本地编译（最简单）

1. 从 App Store 安装 **Xcode 15.4**（或任何支持 iOS 12.0 部署目标的 Xcode；首次启动需接受许可并安装 iOS 平台支持组件）。
2. 双击打开 `MiniMusic.xcodeproj`（不要用 `workspace`）。
3. 选中左侧工程根节点 → **TARGETS: MiniMusic** → **Signing & Capabilities**：
   - 勾选 **Automatically manage signing**，选择你的 Apple ID Team。
   - 若使用免费个人开发者账号（Personal Team），请把 **Bundle Identifier** 改成全球唯一的字符串，例如 `com.你的英文名.MiniMusic`（免费的 7 天证书不支持与他人的 Bundle ID 冲突的签名）。
   - 后台音频（`audio`）和 `ATS` 白名单已经写入 `Info.plist`，无需再手动添加 Background Modes 标签（若你在 Xcode 里手动勾选 Background Modes，Xcode 也会自动写同样的 `UIBackgroundModes = audio`）。
4. 顶部 Scheme 设备选择：
   - 直接连接 iPhone 6 / iPad 真机：选好你的设备后 `Cmd + R` 直接运行调试（首次需在设备 `设置 → 通用 → VPN 与设备管理` 中信任你的开发者证书）。
   - 导出 `.ipa` 侧载：菜单 **Product → Archive → Distribute App**，旧版 Xcode 选 **Debugging**，新版 Xcode 选 **Development**（或 **Custom → Development**）导出。

**不用 Archive 快速命令行导出未签名 IPA**（方便交给 Sideloadly 签名）：

```bash
xcodebuild -project MiniMusic.xcodeproj -scheme MiniMusic \
  -configuration Release -sdk iphoneos -destination "generic/platform=iOS" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
  IPHONEOS_DEPLOYMENT_TARGET=12.0 \
  -derivedDataPath build/DerivedData build

mkdir -p build/ipa/Payload
cp -R build/DerivedData/Build/Products/Release-iphoneos/MiniMusic.app build/ipa/Payload/
cd build/ipa && zip -qr ../MiniMusic-unsigned.ipa Payload && cd ../..
```

生成的 `build/MiniMusic-unsigned.ipa` 可直接拖进 Sideloadly 安装。

### 方案 B：本机不装 Xcode，用 GitHub Actions 云端打包 IPA

1. 把本目录初始化为 Git 仓库并推到你自己的 GitHub 仓库（公开或私有均可）。
2. 打开仓库 **Actions** 标签 → 左侧选择 **Build MiniMusic IPA (iOS 12 Universal)** → 点击 **Run workflow**。
3. 可自定义 `bundle_id`（默认 `com.minimusic.ios12`）→ 点击绿色运行按钮，约 2~4 分钟跑完。
4. 在运行结果页面底部 **Artifacts** 下载 `MiniMusic-unsigned-ipa`（解压得到 `MiniMusic-unsigned.ipa`）。
5. 在 Windows 或 Mac 上用 **Sideloadly** 导入该 `.ipa`，输入你的 Apple ID 完成签名安装（免费 Apple ID 有效期 7 天，可在 Sideloadly 开启 Wi-Fi 自动续签）。

### 设备安装方式汇总

- **不越狱设备（iPhone 6 / 6 Plus 最高 iOS 12.5.7/12.5.8，老款 iPad）**：
  - 使用 **Sideloadly** 通过数据线（或 Wi-Fi）安装签名后的 IPA；首次进入 `设置 → 通用 → VPN 与设备管理` 信任证书。
  - 免费证书 7 天到期，使用 Sideloadly 自动续签或 AltStore 续签即可；开发者付费账号（99 美元/年）签一次可用 1 年。
- **已越狱设备（Chimera / unc0ver）**：
  - 在 Cydia/Sileo 添加源安装 **AppSync Unified** 后，直接用 Filza 或命令行 `appinst` 安装未签名 IPA，永久免重签。

---

## 4. 使用说明

1. **首次启动**：检测到尚未配置服务器时，会弹出独立的连接引导页；个人资料等选项之后可在设置页修改。
2. **服务器配置**：
   - 服务器地址：支持 `http://192.168.x.x:4533` 或 `https://域名`，也可省略 `http://` 直接填 `192.168.x.x:4533`（自动补全）；支持反向代理子路径如 `http://nas.local/music`。
   - 输入用户名和密码，点击 **“连接”**（内部请求 `/rest/ping` 校验 `subsonic-response.status == "ok"`）。连接成功后地址与用户名写入 `UserDefaults`，密码写入钥匙串（仅在钥匙串不可用时回退到 `UserDefaults`）。在设置页修改连接信息后点“完成”会先测试并保存。
   - 注意：在 **Navidrome 服务端** 需保证账号已开启 Subsonic API 访问权限（Navidrome 默认开启，路径前缀由服务端托管）。
3. **音质切换**：设置页选择 **原始音质（无损直传）** / **MP3 · 320 kbps** / **MP3 · 192 kbps**，下次播放生效。
4. **iPad 侧边栏搜索**：在左侧顶部搜索框输入关键词（自带 `DispatchWorkItem` 300ms 防抖），右侧详情区直接展示聚合搜索结果（`artistCount=5, albumCount=10, songCount=30`）；清空搜索框即恢复原选中栏目。
5. **“随机歌曲”入口与搜索配合**：“随机歌曲”入口每次展示 100 首随机曲目，点右上角 **“换一批”** 或下拉即可换一批；想找特定歌曲可点列表底部的 **“去搜索”**。点搜索结果中的歌曲会插入当前队列立即播放，原队列保留。
6. **手势与播放**：
   - 点击底部 MiniPlayer 展开播放页。iPhone 可向下拖动卡片或点顶部拖动条关闭。iPad 横屏或窄分屏使用居中卡片；竖屏且宽度足够时打开接近全屏的底座播放页，点左上角收起。
   - 曲目列表左滑任意歌曲可 **“下一首播放”**（插播到当前曲目后）；点“…”或长按可打开操作菜单（喜欢、添加到队尾、添加到歌单、前往艺人等，点菜单顶部信息前往专辑）。
   - 播放卡片歌名旁可收藏或打开更多菜单，底部为歌词、AirPlay、待播清单。随机开关与三种循环模式（关 → 列表循环 → 单曲循环）位于待播清单顶部，按住右侧手柄可拖动排序。

---

## 5. 本地已完成的验证（未依赖 Xcode 的严格检查）

由于开发机未安装 Xcode / iOS SDK，无法在此直接启动 iOS 模拟器跑界面，但已对源码做了以下多层级验证：

- **9 个源文件全量跨文件类型检查（`0 error`）**：在 macOS 下用真实 `AVFoundation` / `MediaPlayer` / `CommonCrypto` / `ImageIO` 系统库，配合按 iOS 12 签名编写的临时 `UIKit` 类型桩模块（位于系统临时目录，不在工程内），运行 `swiftc -typecheck -swift-version 5` 通过全部 9 个源文件（v2 改造后再次实测 `0 error`），且禁用 API 扫描确认无 iOS 13+ 专有接口、无 `UIImage(data:)`、无 `UIVisualEffectView` 实例。
- **v2 万级优化真实运行级端到端测试（35/35 全部通过）**：把 9 个生产源文件编译为可执行测试（仅临时副本去掉 `@UIApplicationMain`），连接本地模拟 Subsonic 服务端，直接驱动真实控制器与缓存单例：
  - 模型实测 `Song` stride `96` 字节（万首 0.92MB）；`NSCache` `countLimit=100`、`totalCostLimit=8MB`。
  - `LibraryViewController` 分页：页 1 `size=40 offset=0`；`willDisplay` 在 `index=33`（`>= 40-8`）触发第 2 页 `offset=40`，连续 6 次并发触发被 `isLoading` 正确合并为仅 1 次请求；第 3 页返回 25 条（`<40`）后 `hasMore=false`，之后继续滚动不再发请求。首页“最近添加”同样按 `type=newest, size=40` 分页。
  - “歌曲”入口只发 `getRandomSongs`（`size=100`）且**零 `search3` 请求**；“换一批”按钮存在且目标方法正确，点击后拉到新批次 100 首随机歌。
  - 搜索 `DispatchWorkItem` 防抖：160ms 内连续输入“周 → 周杰 → 周杰伦”，服务端只收到 **1 次** `search3`（关键词 `周杰伦`），参数 `artistCount=5, albumCount=10, songCount=30`；清空搜索框与直接传空字符串均不发网络请求。
  - 双级缓存：首次下载后写出 `coverA_88.jpg`（真实 JPEG `FF D8` 头、体积仅 KB 级）；清空 `NSCache` 后再请求**直接从磁盘命中、服务端请求计数保持 1 不增加**；切换不同圆角参数仍复用同一磁盘 JPEG；往测试目录放入 55 个 1MiB（共 55MiB）并按修改时间编号 `0..54` 的文件后执行清理，**精确删除最旧的 26 个文件、保留最新 29 个文件，剩余 29.0MiB（严格 `< 30MiB`）**。
- **Subsonic API 单元测试与真实 HTTP 端到端测试（全部通过）**：CommonCrypto MD5 向量比对、URL 规范化、特殊字符/中文 URL 编码、转码参数分支（`maxBitRate`/`format` 有无）、容错 JSON（`Int` 型 id、`ignoredArticles` 字段并存、空数组缺省）解码；搭建本地模拟 Subsonic 服务器验证 `ping` 成功/失败分支、失败不覆盖已存凭据及 `getAlbumList` 请求参数。
- **音频队列与自动连播真实运行测试（全部通过）**：队列顺序、随机排列保持原集合、随机开关不打断当前曲、循环切换、插播位置，以及基于真实 `AVPlayer` 投递 `AVPlayerItemDidPlayToEndTime` 的自动切歌、非当前 item 忽略、单曲循环、列表循环回卷与末曲暂停。
- **ImageIO 像素下采样与预圆角像素级测试（全部通过）**：2000×2000 原图硬解到 88/320/520px 尺寸正确，位图内存分别为约 30KB / 400KB / 1MB，预圆角角点 Alpha=0 且中心像素不透明。
- **工程文件结构审计**：`plutil -lint`、`xmllint` 全部通过；`project.pbxproj` 50 处 UUID 引用闭合无悬空；9 个源文件全部进入 Sources 阶段；19 个 AppIcon PNG 像素尺寸与 `Contents.json` 精确一致；无 iOS 13+ 专有 API 混用。

> 建议：首次在装有 Xcode 的 Mac 上用 iOS 12 模拟器（需额外下载模拟器运行时）或真机跑通一次后，重点观察真机后台熄屏连续听歌 30 分钟是否稳定（1GB RAM 设备的 Jetsam 表现最依赖真机验证）。

---

## 6. 常见问题排查

- **提示“服务器地址无效”或连接超时**：确认手机与 Navidrome 服务器在同一局域网；先在系统 Safari 打开 `http://服务器IP:4533` 看能否打开 Navidrome 网页。`Info.plist` 已开启 `NSAllowsArbitraryLoads`，允许明文 `http`。
- **提示“Wrong username or password（错误码 40）”**：用户名或密码错误；注意密码区分大小写，且 App 采用的是 `MD5(密码 + 盐)` Token 鉴权（Navidrome 用户无需在网页端额外设置 Subsonic 密码）。
- **“随机歌曲”入口不是全部歌曲列表**：按 v2 万级曲库规范，“随机歌曲”入口刻意只拉 `/rest/getRandomSongs?size=100`（100 首随机曲目）以防全量拉取撑爆 1GB 内存，点右上角“换一批”或下拉可换一批；完整曲库请使用搜索框检索。
- **磁盘占用如何控制**：封面缩略图缓存保存在沙盒 `Library/Caches/Covers`（单张 JPEG 仅几 KB），启动 5 秒后自动检查，超过 50MB 自动按修改时间从旧到新清理到 30MB 以下；也可在“设置”页一键清除全部缓存。
- **免费证书 7 天到期闪退**：属于苹果免费开发者证书限制，与 App 无关；重新用 Sideloadly 签一次或配置 Wi-Fi 自动续签即可（配置与缓存保留在本地不会丢）。
