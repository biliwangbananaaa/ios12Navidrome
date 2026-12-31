import UIKit
import MediaPlayer
import AVKit
import AVFoundation

// MARK: - 统一风格的 AirPlay 音频输出按钮（图标与左右按钮等大对齐 + 原生 AVRoutePickerView 路由面板 + 外部设备自动高亮）

final class AirPlayRouteButton: UIView, AVRoutePickerViewDelegate {
    private let iconView = UIImageView()
    private let picker = AVRoutePickerView()
    private let iconSize: CGFloat

    init(iconSize: CGFloat) {
        self.iconSize = iconSize
        super.init(frame: .zero)
        backgroundColor = .clear

        iconView.image = IconFactory.image(.airplay, size: iconSize)
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Theme.iconSecondary
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)

        // 透明叠加原生 AVRoutePickerView：100% 兼容 iOS 12+ 且无私有 API 依赖，点击直接唤起系统路由面板
        picker.delegate = self
        picker.alpha = 0.02
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.accessibilityLabel = "隔空播放与蓝牙设备"
        addSubview(picker)

        NotificationCenter.default.addObserver(self, selector: #selector(routeChanged),
                                               name: AVAudioSession.routeChangeNotification, object: nil)
        updateRouteAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        iconView.frame = CGRect(x: (w - iconSize) / 2, y: (h - iconSize) / 2, width: iconSize, height: iconSize)
        picker.frame = bounds
    }

    @objc private func routeChanged() {
        if Thread.isMainThread {
            updateRouteAppearance()
        } else {
            DispatchQueue.main.async { [weak self] in self?.updateRouteAppearance() }
        }
    }

    func updateRouteAppearance() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let external = outputs.first {
            $0.portType != .builtInSpeaker && $0.portType != .builtInReceiver
        }
        let active = (external != nil)
        iconView.tintColor = active ? Theme.accent : Theme.iconSecondary
        picker.accessibilityValue = external?.portName
    }

    func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        Haptic.light()
        UIView.animate(withDuration: 0.12) { self.iconView.alpha = 0.45 }
    }

    func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) {
        UIView.animate(withDuration: 0.18) { self.iconView.alpha = 1.0 }
        updateRouteAppearance()
    }
}

// MARK: - 顶部居中变形拖动条（下拉 0~75pt 时宽 ∨ 箭头平滑拉直为一根水平直线，单个 CAShapeLayer <0.1ms/帧）

private final class MorphGrabberView: UIControl {
    private let shapeLayer = CAShapeLayer()
    private var currentProgress: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        shapeLayer.strokeColor = Theme.chevronGray.cgColor
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.lineWidth = 4.0
        shapeLayer.lineCap = .round
        shapeLayer.lineJoin = .round
        layer.addSublayer(shapeLayer)
        setMorphProgress(0)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "收起播放页"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        updatePath()
    }

    /// progress: 0 = 宽 ∨ 箭头，1 = 水平直线
    func setMorphProgress(_ progress: CGFloat) {
        let clamped = max(0, min(1, progress))
        if abs(clamped - currentProgress) < 0.005, shapeLayer.path != nil { return }
        currentProgress = clamped
        updatePath()
    }

    private func updatePath() {
        let cx = bounds.midX
        let cy = bounds.midY
        let halfW: CGFloat = 15
        let baseY = cy - 2
        let midY = baseY + 5.5 * (1.0 - currentProgress)
        let p = UIBezierPath()
        p.move(to: CGPoint(x: cx - halfW, y: baseY))
        p.addLine(to: CGPoint(x: cx, y: midY))
        p.addLine(to: CGPoint(x: cx + halfW, y: baseY))
        shapeLayer.path = p.cgPath
    }
}

// MARK: - Apple Music 风格 Q 弹动态歌词视图（纯文本色切换 + transform 缩放，零高斯模糊低开销）

final class DynamicLyricsView: UIView, UIScrollViewDelegate {
    var lineSize: CGFloat = 20
    var activeSize: CGFloat = 20
    var centered = false
    var lineGap: CGFloat = 18
    var onSeek: ((TimeInterval) -> Void)?

    private let scrollView = UIScrollView()
    private let statusLabel = UILabel()
    private var lineLabels: [UILabel] = []
    private var lines: [LyricLine] = []
    private var isSynced = false
    private var activeIndex: Int = -1
    private var userDraggingUntil: TimeInterval = 0
    private var loadedSongID: String?
    private var requestTask: URLSessionDataTask?

    private let inactiveColor = Theme.tertiaryText
    private let activeColor = UIColor.black

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        scrollView.backgroundColor = .white
        scrollView.showsVerticalScrollIndicator = false
        scrollView.alwaysBounceVertical = true
        scrollView.delegate = self
        addSubview(scrollView)

        statusLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        statusLabel.textColor = Theme.secondaryText
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.text = "正在加载歌词..."
        addSubview(statusLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        requestTask?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        statusLabel.frame = CGRect(x: 20, y: (bounds.height - 60) / 2, width: max(0, bounds.width - 40), height: 60)
        layoutLyricLabels()
    }

    func loadIfNeeded(for song: Song?) {
        guard let song = song else {
            reset(message: "未在播放")
            return
        }
        guard loadedSongID != song.id else { return }
        loadedSongID = song.id
        requestTask?.cancel()
        reset(message: "正在加载歌词...", keepSongID: true)

        requestTask = SubsonicAPI.shared.getLyrics(song: song) { [weak self] result in
            guard let self = self, self.loadedSongID == song.id else { return }
            switch result {
            case .success(let data) where !data.lines.isEmpty:
                self.apply(data: data)
            default:
                self.reset(message: "暂无歌词", keepSongID: true)
            }
        }
    }

    func cancelLoading() {
        requestTask?.cancel()
        requestTask = nil
    }

    private func reset(message: String, keepSongID: Bool = false) {
        if !keepSongID { loadedSongID = nil }
        lines = []
        isSynced = false
        activeIndex = -1
        for lbl in lineLabels { lbl.removeFromSuperview() }
        lineLabels.removeAll()
        scrollView.contentSize = .zero
        statusLabel.text = message
        statusLabel.isHidden = false
    }

    private func apply(data: LyricsData) {
        for lbl in lineLabels { lbl.removeFromSuperview() }
        lineLabels.removeAll()

        lines = data.lines
        isSynced = data.isSynced
        activeIndex = -1
        statusLabel.isHidden = true

        for (i, line) in lines.enumerated() {
            let lbl = UILabel()
            lbl.text = line.text
            lbl.font = UIFont.boldSystemFont(ofSize: lineSize)
            lbl.textAlignment = centered ? .center : .left
            lbl.textColor = isSynced ? inactiveColor : activeColor
            lbl.numberOfLines = 0
            lbl.tag = i
            lbl.isUserInteractionEnabled = (line.time != nil)
            if line.time != nil {
                lbl.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lineTapped(_:))))
                lbl.transform = centered ? .identity : CGAffineTransform(scaleX: 0.92, y: 0.92)
            }
            scrollView.addSubview(lbl)
            lineLabels.append(lbl)
        }
        layoutLyricLabels()
        sync(to: AudioEngine.shared.currentTime, animated: false)
    }

    var canScrollUp: Bool {
        return scrollView.contentOffset.y > 1.0
    }

    private func layoutLyricLabels() {
        let w = bounds.width
        guard w > 0, !lineLabels.isEmpty else { return }
        let padX: CGFloat = 12
        let textW = max(80, w - padX * 2)
        let topPad = max(24, bounds.height * 0.34)
        var y = topPad
        for (i, lbl) in lineLabels.enumerated() {
            let savedTransform = lbl.transform
            lbl.transform = .identity
            if centered { lbl.font = UIFont.boldSystemFont(ofSize: activeSize) }
            let sz = lbl.sizeThatFits(CGSize(width: textW, height: .greatestFiniteMagnitude))
            if centered { lbl.font = UIFont.boldSystemFont(ofSize: (i == activeIndex) ? activeSize : lineSize) }
            let h = max(28, ceil(sz.height))
            lbl.frame = CGRect(x: padX, y: y, width: textW, height: h)
            lbl.transform = savedTransform
            y += h + lineGap
        }
        scrollView.contentSize = CGSize(width: w, height: y + bounds.height * 0.45)
    }

    /// 200ms 低频回调，O(log N) 二分查找 + 120ms 视觉提前量；仅切句时才触发 Q 弹弹簧动画
    func sync(to currentTime: TimeInterval, animated: Bool) {
        guard isSynced, !lines.isEmpty else { return }
        let targetTime = currentTime + 0.12
        var lo = 0, hi = lines.count - 1, found = 0
        while lo <= hi {
            let mid = (lo + hi) >> 1
            if (lines[mid].time ?? 0) <= targetTime {
                found = mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard found != activeIndex else { return }
        let prev = activeIndex
        activeIndex = found

        let updateVisuals = {
            if prev >= 0 && prev < self.lineLabels.count {
                let oldLbl = self.lineLabels[prev]
                oldLbl.textColor = self.inactiveColor
                let idle = self.lineSize > 0 ? min(1, (self.lineSize / max(self.activeSize, 1))) : 0.92
                oldLbl.transform = self.centered ? .identity : CGAffineTransform(scaleX: idle, y: idle)
                if self.centered { oldLbl.font = UIFont.boldSystemFont(ofSize: self.lineSize) }
            }
            if found >= 0 && found < self.lineLabels.count {
                let newLbl = self.lineLabels[found]
                newLbl.textColor = self.activeColor
                if self.centered {
                    newLbl.font = UIFont.boldSystemFont(ofSize: self.activeSize)
                    newLbl.transform = .identity
                } else {
                    newLbl.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
                }
            }
        }

        let now = Date().timeIntervalSince1970
        let shouldScroll = (now >= userDraggingUntil) && found < lineLabels.count
        let targetOffsetY: CGFloat = {
            guard shouldScroll else { return scrollView.contentOffset.y }
            let lbl = lineLabels[found]
            let centerY = lbl.center.y - bounds.height * 0.42
            let maxY = max(0, scrollView.contentSize.height - bounds.height)
            return max(0, min(centerY, maxY))
        }()

        if animated {
            // Q 弹弹簧切句（damping 0.70 轻微过冲）
            UIView.animate(withDuration: 0.52, delay: 0, usingSpringWithDamping: 0.70,
                           initialSpringVelocity: 0.45,
                           options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: {
                updateVisuals()
                if shouldScroll {
                    self.scrollView.contentOffset = CGPoint(x: 0, y: targetOffsetY)
                }
            }, completion: nil)
        } else {
            updateVisuals()
            if shouldScroll {
                scrollView.contentOffset = CGPoint(x: 0, y: targetOffsetY)
            }
        }
    }

    @objc private func lineTapped(_ tap: UITapGestureRecognizer) {
        guard let idx = tap.view?.tag, lines.indices.contains(idx), let t = lines[idx].time else { return }
        userDraggingUntil = 0
        onSeek?(t)
        sync(to: t, animated: true)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        userDraggingUntil = Date().timeIntervalSince1970 + 3.0
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        userDraggingUntil = Date().timeIntervalSince1970 + 3.0
    }
}

// MARK: - 阅后即焚式播放卡片（单 UITableView 架构：首屏主控 + 左滑动态歌词 + 上滑待播清单）

final class PlayerSheetController: UIViewController, UIGestureRecognizerDelegate, UIScrollViewDelegate,
                                   UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    private let grabberView = MorphGrabberView()
    private let tableView = UITableView(frame: .zero, style: .plain)

    // 首屏主控容器（作为 tableView.tableHeaderView，零嵌套纵向 ScrollView 冲突）
    private let nowPlayingContainer = UIView()
    private let pagerScrollView = UIScrollView()
    private let coverView = CoverImageView()
    private let lyricsView = DynamicLyricsView()

    private let slider = ScrubSlider()
    private let currentTimeLabel = UILabel()
    private let remainingTimeLabel = UILabel()
    private let bufferingSpinner = UIActivityIndicatorView(style: .gray)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    private let prevButton = UIButton(type: .custom)
    private let playPauseButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)

    // 歌名旁：收藏 · 更多；底部一排：歌词 · AirPlay · 清单；随机与循环在清单顶部
    private let favoriteButton = UIButton(type: .custom)
    private let lyricsButton = UIButton(type: .custom)
    private let queueButton = UIButton(type: .custom)
    private let shuffleButton = UIButton(type: .custom)
    private let repeatButton = UIButton(type: .custom)
    private let routePickerView = AirPlayRouteButton(iconSize: 24)
    private let moreButton = UIButton(type: .custom)

    // 音量条（原生灰色低音/高音喇叭图标 + MPVolumeView）
    private let volLowIcon = UIImageView()
    private let volumeView = MPVolumeView()
    private let volHighIcon = UIImageView()

    // 待播清单「+」顶部搜索框（选中后默认加到待播清单最上面）
    private var isAddingToQueue = false
    private let queueSearchBar = UISearchBar()
    private var queueSearchResults: [Song] = []
    private var queueSearchWorkItem: DispatchWorkItem?
    private var queueSearchTask: URLSessionDataTask?

    private var addedInSession: [String] = []

    // 拖拽调序状态（松手时一次性提交）
    private var draggingIndexPath: IndexPath?
    private var dragSourceIndexPath: IndexPath?
    private var dragSnapshot: UIView?
    private var dragTouchY: CGFloat = 0 // 相对 tableView 可视区域
    private var autoScrollLink: CADisplayLink?
    private lazy var longPressDrag = UILongPressGestureRecognizer(target: self, action: #selector(handleQueueLongPress(_:)))
    private lazy var handleDrag = UILongPressGestureRecognizer(target: self, action: #selector(handleQueueLongPress(_:)))

    private var isScrubbing = false
    private var isShowingLyrics = false
    private var lastSongID: String?
    private var lastRenderedPlaying: Bool?
    private var lastShuffleState: Bool?
    private var lastRepeatMode: AudioEngine.RepeatMode?
    private var lastHeaderSize: CGSize = .zero

    private lazy var panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    // 复用待播清单 Section Header，避免每次 reloadQueue 重建容器与重挂控件
    private let queueHeaderView = UIView()
    private let queueHeaderLine = Theme.makeHairlineView()
    private let queueTitleLabel = UILabel()
    private let queueCountLabel = UILabel()
    private let queueClearButton = UIButton(type: .system)
    private let queuePlusButton = UIButton(type: .custom)
    private var queueHeaderInitialized = false
    private let currentQueueSubheaderView = UIView()
    private let currentQueueSubheaderLabel = UILabel()

    private var isPadFormSheet: Bool {
        return modalPresentationStyle == .formSheet || UIDevice.current.userInterfaceIdiom == .pad
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .default }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        if modalPresentationStyle == .custom {
            view.layer.cornerRadius = 12
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            view.layer.masksToBounds = true
        }

        // 顶部单一居中变形拖动条
        grabberView.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(grabberView)

        // 主纵向 UITableView（首屏主控 + 上滑待播清单）
        tableView.backgroundColor = Theme.background
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.rowHeight = Theme.rowDouble
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.showsVerticalScrollIndicator = false
        tableView.keyboardDismissMode = .onDrag
        tableView.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 24))
        tableView.register(UpNextSongCell.self, forCellReuseIdentifier: "upnext")
        tableView.register(QueueSearchResultCell.self, forCellReuseIdentifier: "qsearch")
        view.addSubview(tableView)

        longPressDrag.minimumPressDuration = 0.35
        longPressDrag.delegate = self
        tableView.addGestureRecognizer(longPressDrag)
        handleDrag.minimumPressDuration = 0.08
        handleDrag.delegate = self
        tableView.addGestureRecognizer(handleDrag)
        tableView.panGestureRecognizer.require(toFail: handleDrag)

        setupNowPlayingHeader()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(playbackChanged), name: .mmPlaybackChanged, object: nil)
        nc.addObserver(self, selector: #selector(progressTick), name: .mmProgressTick, object: nil)
        nc.addObserver(self, selector: #selector(updateFavoriteButton), name: .mmFavoritesChanged, object: nil)
        if !FavoritesStore.shared.isLoaded { FavoritesStore.shared.refresh() }

        refreshAll(animateScale: false)
    }

    deinit {
        queueSearchWorkItem?.cancel()
        queueSearchTask?.cancel()
        lyricsView.cancelLoading()
        NotificationCenter.default.removeObserver(self)
    }

    private func setupNowPlayingHeader() {
        nowPlayingContainer.backgroundColor = Theme.background

        pagerScrollView.isPagingEnabled = true
        pagerScrollView.isScrollEnabled = false
        pagerScrollView.showsHorizontalScrollIndicator = false
        pagerScrollView.bounces = false
        pagerScrollView.delegate = self

        // 零离屏渲染：圆角与 0.5pt 极细描边已在后台位图预绘，A7/A8 弹簧缩放 60 FPS 无掉帧
        coverView.contentMode = .scaleAspectFill
        coverView.layer.shadowOpacity = 0

        lyricsView.onSeek = { seconds in
            AudioEngine.shared.seek(to: seconds)
        }

        pagerScrollView.addSubview(coverView)
        pagerScrollView.addSubview(lyricsView)
        nowPlayingContainer.addSubview(pagerScrollView)

        // 进度条（小圆灰点 + 灰轨）
        slider.minimumTrackTintColor = Theme.secondaryText
        slider.maximumTrackTintColor = Theme.track
        slider.setThumbImage(makeSmallDotThumb(), for: .normal)
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.addTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderCommit), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(self, action: #selector(sliderCancel), for: .touchCancel)
        slider.accessibilityLabel = "播放进度"

        currentTimeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        currentTimeLabel.textColor = Theme.secondaryText
        currentTimeLabel.text = "0:00"

        remainingTimeLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        remainingTimeLabel.textColor = Theme.secondaryText
        remainingTimeLabel.textAlignment = .right
        remainingTimeLabel.text = "-0:00"

        bufferingSpinner.hidesWhenStopped = true
        bufferingSpinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)

        // 标题黑粗 + 歌手与专辑粉红（参考截图 1）
        titleLabel.font = UIFont.boldSystemFont(ofSize: 22)
        titleLabel.textColor = Theme.primaryText
        titleLabel.textAlignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = UIFont.systemFont(ofSize: 17)
        subtitleLabel.textColor = Theme.secondaryText
        subtitleLabel.textAlignment = .left
        subtitleLabel.lineBreakMode = .byTruncatingTail

        // 主控三键（纯黑双三角 + 播放/暂停）
        for btn in [prevButton, playPauseButton, nextButton] {
            btn.tintColor = Theme.primaryText
            btn.addTarget(self, action: #selector(transportTapped(_:)), for: .touchUpInside)
        }
        prevButton.tag = 1
        playPauseButton.tag = 2
        nextButton.tag = 3
        prevButton.setImage(IconFactory.image(.prevDouble, size: 38), for: .normal)
        nextButton.setImage(IconFactory.image(.nextDouble, size: 38), for: .normal)

        prevButton.accessibilityLabel = "上一首"
        nextButton.accessibilityLabel = "下一首"

        shuffleButton.tintColor = Theme.iconSecondary
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)
        shuffleButton.accessibilityLabel = "随机播放"
        repeatButton.accessibilityLabel = "循环播放"
        shuffleButton.layer.cornerRadius = Theme.cardRadius
        repeatButton.layer.cornerRadius = Theme.cardRadius

        favoriteButton.addTarget(self, action: #selector(favoriteTapped), for: .touchUpInside)
        lyricsButton.setImage(IconFactory.image(.lyrics, size: 24), for: .normal)
        lyricsButton.tintColor = Theme.iconSecondary
        lyricsButton.accessibilityLabel = "歌词"
        lyricsButton.addTarget(self, action: #selector(lyricsTapped), for: .touchUpInside)
        queueButton.setImage(IconFactory.image(.queue, size: 24), for: .normal)
        queueButton.tintColor = Theme.iconSecondary
        queueButton.accessibilityLabel = "待播清单"
        queueButton.addTarget(self, action: #selector(queueTapped), for: .touchUpInside)

        repeatButton.tintColor = Theme.iconSecondary
        repeatButton.addTarget(self, action: #selector(repeatTapped), for: .touchUpInside)

        // 统一视觉尺寸与线宽的 AirPlay 按钮（内部由原生 AVRoutePickerView 触发路由面板）
        routePickerView.updateRouteAppearance()

        moreButton.setImage(IconFactory.image(.moreDots, size: 22), for: .normal)
        moreButton.tintColor = Theme.accent
        moreButton.backgroundColor = .clear
        moreButton.layer.cornerRadius = 0
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.accessibilityLabel = "更多操作"

        // 音量条（原生灰色低音/高音矢量图标 + MPVolumeView）
        volLowIcon.image = IconFactory.image(.volLow, size: 16)
        volLowIcon.tintColor = Theme.secondaryText
        volLowIcon.contentMode = .scaleAspectFit

        volHighIcon.image = IconFactory.image(.volHigh, size: 18)
        volHighIcon.tintColor = Theme.secondaryText
        volHighIcon.contentMode = .scaleAspectFit

        volumeView.showsVolumeSlider = true
        volumeView.showsRouteButton = false
        volumeView.tintColor = Theme.secondaryText

        for v in [slider, currentTimeLabel, remainingTimeLabel, bufferingSpinner, titleLabel, subtitleLabel,
                  prevButton, playPauseButton, nextButton,
                  favoriteButton, lyricsButton, routePickerView, queueButton, moreButton,
                  volLowIcon, volumeView, volHighIcon] {
            nowPlayingContainer.addSubview(v)
        }

        // 待播清单「+」搜索框
        queueSearchBar.delegate = self
        queueSearchBar.placeholder = "搜索歌曲，可连续添加多首"
        queueSearchBar.searchBarStyle = .minimal
        queueSearchBar.setBackgroundImage(UIImage(), for: .any, barMetrics: .default)
        queueSearchBar.tintColor = Theme.accent
        queueSearchBar.returnKeyType = .search
    }

    private func makeSmallDotThumb() -> UIImage {
        let s: CGFloat = 10
        UIGraphicsBeginImageContextWithOptions(CGSize(width: s, height: s), false, 0)
        Theme.secondaryText.setFill()
        UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: 8, height: 8)).fill()
        let img = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        UIGraphicsEndImageContext()
        return img
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        AudioEngine.shared.setProgressFrequency(isShowingLyrics ? .lyrics : .sheet)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isPadFormSheet, panGesture.view == nil {
            panGesture.delegate = self
            panGesture.maximumNumberOfTouches = 1
            view.addGestureRecognizer(panGesture)
        }
        let target: CGFloat = AudioEngine.shared.isPlaying ? 1.0 : 0.82
        coverView.transform = CGAffineTransform(scaleX: target, y: target)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        AudioEngine.shared.setProgressFrequency(.normal)
        if draggingIndexPath != nil { finishDrag(commit: false) }
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            coverView.cancelLoad()
            coverView.image = nil
            lyricsView.cancelLoading()
        }
    }

    // MARK: 布局

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        let bottomSafe = view.safeAreaInsets.bottom

        // 卡片本身已由 SheetPresentationController 放置在状态栏下方，grabber 直接从卡片顶部 6pt 开始
        let grabberH: CGFloat = 32
        grabberView.frame = CGRect(x: 0, y: 4, width: w, height: grabberH)

        let tableY = grabberView.frame.maxY
        let tableH = max(0, h - tableY)
        tableView.frame = CGRect(x: 0, y: tableY, width: w, height: tableH)

        let headerSize = CGSize(width: w, height: max(480, tableH))
        if headerSize != lastHeaderSize {
            lastHeaderSize = headerSize
            nowPlayingContainer.frame = CGRect(origin: .zero, size: headerSize)
            layoutNowPlayingHeader(width: headerSize.width, height: headerSize.height, bottomSafe: bottomSafe)
            tableView.tableHeaderView = nowPlayingContainer
        }
    }

    private func layoutNowPlayingHeader(width w: CGFloat, height h: CGFloat, bottomSafe: CGFloat) {
        let utilH: CGFloat = 44
        let utilY = h - bottomSafe - 6 - utilH
        let volH: CGFloat = 28
        let volY = utilY - 8 - volH
        let transH: CGFloat = 64
        let transY = volY - 12 - transH
        let timeY = transY - 10 - 16
        let sliderH: CGFloat = 24
        let sliderY = timeY - sliderH
        let subY = sliderY - 12 - 22
        let titleY = subY - 4 - 28

        let pagerTop: CGFloat = 12
        let pagerBottom = titleY - 18
        let pagerH = max(170, pagerBottom - pagerTop)
        let coverSide = min(w - 48, min(296, pagerH))

        pagerScrollView.frame = CGRect(x: 0, y: pagerTop, width: w, height: pagerH)
        pagerScrollView.contentSize = CGSize(width: w * 2, height: pagerH)

        // 保留当前缩放在赋值 frame 时不失真；去掉分页圆点后封面居中略下沉，上下留白均衡
        let savedTransform = coverView.transform
        coverView.transform = .identity
        let coverY = round((pagerH - coverSide) * 0.58)
        coverView.frame = CGRect(x: (w - coverSide) / 2, y: coverY, width: coverSide, height: coverSide)
        coverView.transform = savedTransform

        lyricsView.frame = CGRect(x: w + 16, y: 0, width: max(0, w - 32), height: pagerH)

        slider.frame = CGRect(x: 24, y: sliderY, width: max(0, w - 48), height: sliderH)
        currentTimeLabel.frame = CGRect(x: 24, y: timeY, width: 80, height: 16)
        remainingTimeLabel.frame = CGRect(x: w - 104, y: timeY, width: 80, height: 16)
        bufferingSpinner.center = CGPoint(x: w / 2, y: timeY + 8)

        let sideY = titleY + 4
        moreButton.frame = CGRect(x: w - 14 - 44, y: sideY, width: 44, height: 44)
        favoriteButton.frame = CGRect(x: moreButton.frame.minX - 44, y: sideY, width: 44, height: 44)
        let textW = max(0, favoriteButton.frame.minX - 8 - 24)
        titleLabel.frame = CGRect(x: 24, y: titleY, width: textW, height: 28)
        subtitleLabel.frame = CGRect(x: 24, y: subY, width: textW, height: 22)

        let midY = transY + transH / 2
        playPauseButton.frame = CGRect(x: w / 2 - 32, y: midY - 32, width: 64, height: 64)
        prevButton.frame = CGRect(x: w / 2 - 96 - 28, y: midY - 28, width: 56, height: 56)
        nextButton.frame = CGRect(x: w / 2 + 96 - 28, y: midY - 28, width: 56, height: 56)

        // 底部一排：歌词 · AirPlay · 清单（严格三等分全槽位可点）
        let slotW = (w - 48) / 3
        let baseX: CGFloat = 24
        lyricsButton.frame = CGRect(x: baseX, y: utilY, width: slotW, height: utilH)
        routePickerView.frame = CGRect(x: baseX + slotW, y: utilY, width: slotW, height: utilH)
        queueButton.frame = CGRect(x: baseX + slotW * 2, y: utilY, width: slotW, height: utilH)

        // 音量条 + 两端灰色喇叭矢量图标
        volLowIcon.frame = CGRect(x: 24, y: volY + (volH - 16) / 2, width: 16, height: 16)
        volHighIcon.frame = CGRect(x: w - 24 - 18, y: volY + (volH - 18) / 2, width: 18, height: 18)
        volumeView.frame = CGRect(x: 48, y: volY, width: max(0, w - 96), height: volH)
    }

    // MARK: 横向封面 <-> 动态歌词翻页

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        let atQueue = scrollView.contentOffset.y >= nowPlayingContainer.bounds.height * 0.5
        queueButton.tintColor = atQueue ? Theme.accent : Theme.iconSecondary
        queueButton.accessibilityTraits = atQueue ? [.button, .selected] : .button
        if scrollView.contentOffset.y <= 1.0 && tableView.contentInset.bottom > 0 {
            tableView.contentInset.bottom = 0
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === pagerScrollView { updatePagerPage() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === pagerScrollView, !decelerate { updatePagerPage() }
    }

    private func updatePagerPage() {
        let w = max(1, pagerScrollView.bounds.width)
        let page = Int(round(pagerScrollView.contentOffset.x / w))
        let showing = (page == 1)
        guard showing != isShowingLyrics else { return }
        applyLyricsState(showing)
    }

    private func applyLyricsState(_ showing: Bool) {
        isShowingLyrics = showing
        lyricsButton.tintColor = showing ? Theme.accent : Theme.iconSecondary
        lyricsButton.accessibilityTraits = showing ? [.button, .selected] : .button
        AudioEngine.shared.setProgressFrequency(showing ? .lyrics : .sheet)
        if showing {
            lyricsView.loadIfNeeded(for: AudioEngine.shared.currentSong)
            lyricsView.sync(to: AudioEngine.shared.currentTime, animated: false)
        }
    }

    // MARK: 状态与进度刷新

    @objc private func playbackChanged() {
        refreshAll(animateScale: true)
        if draggingIndexPath != nil {
            // 拖动中自动切歌等外部变化：放弃本次拖动
            finishDrag(commit: false)
        }
        reloadQueue()
    }

    /// 重建分组头会把搜索框移出层级，刷新后恢复键盘焦点
    private func reloadQueue() {
        let editing = queueSearchBar.isFirstResponder
        tableView.reloadData()
        if editing && isAddingToQueue {
            tableView.layoutIfNeeded()
            queueSearchBar.becomeFirstResponder()
        }
    }

    @objc private func updateFavoriteButton() {
        let on = AudioEngine.shared.currentSong.map { FavoritesStore.shared.contains($0.id) } ?? false
        favoriteButton.setImage(IconFactory.image(on ? .heart : .heartOutline, size: 24), for: .normal)
        favoriteButton.tintColor = on ? Theme.accent : Theme.iconSecondary
        favoriteButton.accessibilityLabel = on ? "取消喜欢" : "喜欢"
    }

    @objc private func progressTick() {
        updateProgressUI()
        if isShowingLyrics {
            lyricsView.sync(to: AudioEngine.shared.currentTime, animated: true)
        }
    }

    private func refreshAll(animateScale: Bool) {
        let engine = AudioEngine.shared
        let song = engine.currentSong
        titleLabel.text = song?.title ?? "未在播放"
        let subParts = [song?.artist, song?.album].compactMap { $0 }.filter { !$0.isEmpty }
        subtitleLabel.text = subParts.joined(separator: " — ")
        updateFavoriteButton()

        if song?.id != lastSongID {
            lastSongID = song?.id
            addedInSession = []
            if let s = song {
                coverView.setCover(coverArtID: s.coverArt, pixelSize: 520, radius: Theme.cardRadius, serverSize: 520)
                if isShowingLyrics {
                    lyricsView.loadIfNeeded(for: s)
                }
            } else {
                coverView.cancelLoad()
            }
        }

        if engine.isBuffering {
            if !bufferingSpinner.isAnimating { bufferingSpinner.startAnimating() }
        } else {
            bufferingSpinner.stopAnimating()
        }

        let playing = engine.isPlaying
        if playing != lastRenderedPlaying {
            lastRenderedPlaying = playing
            playPauseButton.setImage(IconFactory.image(playing ? .pause : .play, size: 46), for: .normal)
            playPauseButton.accessibilityLabel = playing ? "暂停" : "播放"
            applyCoverScale(animated: animateScale)
        }

        if engine.isShuffle != lastShuffleState {
            lastShuffleState = engine.isShuffle
            shuffleButton.tintColor = engine.isShuffle ? Theme.accent : Theme.iconSecondary
            shuffleButton.setImage(IconFactory.image(.shuffle, size: 20), for: .normal)
            shuffleButton.backgroundColor = engine.isShuffle ? Theme.accentSoft : Theme.buttonBackground
            shuffleButton.accessibilityValue = engine.isShuffle ? "已开启" : "已关闭"
        }

        if engine.repeatMode != lastRepeatMode {
            lastRepeatMode = engine.repeatMode
            repeatButton.tintColor = engine.repeatMode == .off ? Theme.iconSecondary : Theme.accent
            repeatButton.setImage(IconFactory.image(engine.repeatMode == .one ? .repeatOne : .repeatAll, size: 20), for: .normal)
            repeatButton.backgroundColor = engine.repeatMode == .off ? Theme.buttonBackground : Theme.accentSoft
            switch engine.repeatMode {
            case .off: repeatButton.accessibilityValue = "已关闭"
            case .all: repeatButton.accessibilityValue = "列表循环"
            case .one: repeatButton.accessibilityValue = "单曲循环"
            }
        }

        updateProgressUI()
    }

    private func applyCoverScale(animated: Bool) {
        let scale: CGFloat = AudioEngine.shared.isPlaying ? 1.0 : 0.82
        let changes = { self.coverView.transform = CGAffineTransform(scaleX: scale, y: scale) }
        if animated {
            UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.78,
                           initialSpringVelocity: 0.4,
                           options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: changes, completion: nil)
        } else {
            changes()
        }
    }

    private func updateProgressUI() {
        guard !isScrubbing else { return }
        let engine = AudioEngine.shared
        let dur = engine.duration
        let cur = engine.currentTime
        slider.maximumValue = Float(max(dur, 1.0))
        slider.value = Float(min(cur, max(dur, 1.0)))
        currentTimeLabel.text = mmFormatTime(cur)
        remainingTimeLabel.text = "-" + mmFormatTime(max(0, dur - cur))
    }

    // MARK: 按钮交互

    @objc private func closeTapped() { dismiss(animated: true, completion: nil) }

    @objc private func transportTapped(_ sender: UIButton) {
        Haptic.light()
        UIView.animate(withDuration: 0.10, animations: {
            sender.transform = CGAffineTransform(scaleX: 0.90, y: 0.90)
        }) { _ in
            UIView.animate(withDuration: 0.22, delay: 0, usingSpringWithDamping: 0.65,
                           initialSpringVelocity: 0.5, options: [.allowUserInteraction],
                           animations: { sender.transform = .identity }, completion: nil)
        }
        switch sender.tag {
        case 1: AudioEngine.shared.previous()
        case 3: AudioEngine.shared.next(userInitiated: true)
        default: AudioEngine.shared.togglePlayPause()
        }
    }

    @objc private func shuffleTapped() { Haptic.light(); AudioEngine.shared.toggleShuffle() }
    @objc private func repeatTapped() { Haptic.light(); AudioEngine.shared.cycleRepeatMode() }

    @objc private func moreTapped() {
        guard let song = AudioEngine.shared.currentSong else { return }
        SongActions.presentMenu(for: song, fromPlayer: true, showAlbumLink: true)
    }

    @objc private func favoriteTapped() {
        guard let song = AudioEngine.shared.currentSong else { return }
        Haptic.light()
        SongActions.toggleFavorite(song)
    }

    @objc private func lyricsTapped() {
        let show = !isShowingLyrics
        pagerScrollView.setContentOffset(CGPoint(x: show ? pagerScrollView.bounds.width : 0, y: 0), animated: true)
        applyLyricsState(show)
    }

    @objc private func queueTapped() {
        if tableView.contentOffset.y >= nowPlayingContainer.bounds.height * 0.5 {
            tableView.setContentOffset(.zero, animated: true)
        } else {
            scrollToQueue()
        }
    }

    /// 清单较短时补足底部留白，保证清单标题能滚到顶部
    private func scrollToQueue() {
        tableView.layoutIfNeeded()
        let target = nowPlayingContainer.bounds.height
        let needed = target + tableView.bounds.height - tableView.contentSize.height
        tableView.contentInset.bottom = max(0, needed)
        tableView.setContentOffset(CGPoint(x: 0, y: target), animated: true)
    }

    @objc private func sliderTouchDown() { isScrubbing = true }

    @objc private func sliderChanged(_ sender: UISlider) {
        let val = TimeInterval(sender.value)
        let dur = AudioEngine.shared.duration
        currentTimeLabel.text = mmFormatTime(val)
        remainingTimeLabel.text = "-" + mmFormatTime(max(0, dur - val))
        // VoiceOver 调节不会产生触摸事件，直接生效
        if !isScrubbing && UIAccessibility.isVoiceOverRunning { AudioEngine.shared.seek(to: val) }
    }

    @objc private func sliderCommit() {
        guard isScrubbing else { return }
        isScrubbing = false
        let val = TimeInterval(slider.value)
        AudioEngine.shared.seek(to: val)
        if isShowingLyrics { lyricsView.sync(to: val, animated: true) }
        updateProgressUI()
    }

    @objc private func sliderCancel() {
        isScrubbing = false
        updateProgressUI()
    }

    // MARK: 上滑「待播清单」UITableView（支持点击即播、左滑删除、长按调序、+ 搜索置顶）

    @objc private func clearQueueTapped() {
        Haptic.light()
        AudioEngine.shared.clearUpNext()
        Toast.show("已清空待播清单")
    }

    @objc private func toggleQueueSearch() {
        isAddingToQueue.toggle()
        addedInSession = []
        if !isAddingToQueue {
            queueSearchWorkItem?.cancel()
            queueSearchTask?.cancel()
            queueSearchBar.text = ""
            queueSearchBar.resignFirstResponder()
            queueSearchResults = []
        }
        tableView.reloadData()
        if isAddingToQueue {
            scrollToQueue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.queueSearchBar.becomeFirstResponder()
            }
        }
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        return isAddingToQueue ? 2 : 1
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if isAddingToQueue && section == 0 {
            return queueSearchResults.count
        }
        return AudioEngine.shared.upNextSongs.count
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        if isAddingToQueue && section == 0 { return 96 }
        return 46
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let w = max(320, tableView.bounds.width)
        if section == 0 {
            if !queueHeaderInitialized {
                queueHeaderInitialized = true
                queueHeaderView.autoresizingMask = [.flexibleWidth]
                queueHeaderView.backgroundColor = Theme.background

                queueTitleLabel.text = "待播清单"
                queueTitleLabel.font = UIFont.boldSystemFont(ofSize: 20)
                queueTitleLabel.textColor = Theme.primaryText

                queueCountLabel.font = UIFont.systemFont(ofSize: 13)
                queueCountLabel.textColor = Theme.secondaryText

                queueClearButton.setTitle("清空", for: .normal)
                queueClearButton.setTitleColor(Theme.accent, for: .normal)
                queueClearButton.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .medium)
                queueClearButton.addTarget(self, action: #selector(clearQueueTapped), for: .touchUpInside)

                queuePlusButton.backgroundColor = Theme.buttonBackground
                queuePlusButton.layer.cornerRadius = 15
                queuePlusButton.tintColor = Theme.accent
                queuePlusButton.addTarget(self, action: #selector(toggleQueueSearch), for: .touchUpInside)

                queueHeaderView.addSubview(queueHeaderLine)
                queueHeaderView.addSubview(queueTitleLabel)
                queueHeaderView.addSubview(queueCountLabel)
                queueHeaderView.addSubview(queueClearButton)
                queueHeaderView.addSubview(shuffleButton)
                queueHeaderView.addSubview(repeatButton)
                queueHeaderView.addSubview(queuePlusButton)
                queueHeaderView.addSubview(queueSearchBar)
            }

            let h: CGFloat = isAddingToQueue ? 96 : 46
            queueHeaderView.frame = CGRect(x: 0, y: 0, width: w, height: h)
            queueHeaderLine.frame = CGRect(x: 16, y: 0, width: w - 32, height: Theme.hairline)
            queueTitleLabel.frame = CGRect(x: 16, y: 10, width: 92, height: 26)

            let upNextCount = AudioEngine.shared.upNextSongs.count
            queueCountLabel.text = "\(upNextCount) 首"
            queueCountLabel.frame = CGRect(x: 112, y: 14, width: max(0, w - 112 - 196), height: 20)

            queueClearButton.isHidden = upNextCount == 0
            queueClearButton.frame = CGRect(x: w - 190, y: 7, width: 42, height: 32)

            shuffleButton.frame = CGRect(x: w - 142, y: 7, width: 40, height: 32)
            repeatButton.frame = CGRect(x: w - 98, y: 7, width: 40, height: 32)

            queuePlusButton.accessibilityLabel = isAddingToQueue ? "关闭添加" : "添加歌曲到待播清单"
            queuePlusButton.frame = CGRect(x: w - 16 - 30, y: 8, width: 30, height: 30)
            if isAddingToQueue {
                queuePlusButton.setImage(nil, for: .normal)
                queuePlusButton.setTitle("×", for: .normal)
                queuePlusButton.setTitleColor(Theme.accent, for: .normal)
                queuePlusButton.titleLabel?.font = UIFont.systemFont(ofSize: 20, weight: .medium)
            } else {
                queuePlusButton.setTitle(nil, for: .normal)
                queuePlusButton.setImage(IconFactory.image(.plus, size: 16), for: .normal)
            }

            queueSearchBar.isHidden = !isAddingToQueue
            if isAddingToQueue {
                queueSearchBar.frame = CGRect(x: 12, y: 44, width: w - 24, height: 44)
            }
            return queueHeaderView
        } else {
            if currentQueueSubheaderLabel.superview == nil {
                currentQueueSubheaderView.autoresizingMask = [.flexibleWidth]
                currentQueueSubheaderView.backgroundColor = Theme.background
                currentQueueSubheaderLabel.text = "当前待播队列"
                currentQueueSubheaderLabel.font = UIFont.boldSystemFont(ofSize: 13)
                currentQueueSubheaderLabel.textColor = Theme.secondaryText
                currentQueueSubheaderView.addSubview(currentQueueSubheaderLabel)
            }
            currentQueueSubheaderView.frame = CGRect(x: 0, y: 0, width: w, height: 46)
            currentQueueSubheaderLabel.frame = CGRect(x: 20, y: 12, width: w - 40, height: 22)
            return currentQueueSubheaderView
        }
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isAddingToQueue && indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "qsearch", for: indexPath) as! QueueSearchResultCell
            let song = queueSearchResults[indexPath.row]
            cell.configure(song: song, showSeparator: indexPath.row < queueSearchResults.count - 1,
                           added: addedInSession.contains(song.id))
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "upnext", for: indexPath) as! UpNextSongCell
        let list = AudioEngine.shared.upNextSongs
        let song = list[indexPath.row]
        cell.configure(song: song, showSeparator: indexPath.row < list.count - 1)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if isAddingToQueue && indexPath.section == 0 {
            guard queueSearchResults.indices.contains(indexPath.row) else { return }
            let song = queueSearchResults[indexPath.row]
            // 加到当前曲目之后，并按本次点选顺序排列；搜索保持打开以便连续添加
            guard !addedInSession.contains(song.id) else {
                Toast.show("这首歌刚刚已添加")
                return
            }
            let offset = addedInSession.count
            addedInSession.append(song.id)
            Haptic.light()
            AudioEngine.shared.insertUpNext(song, at: offset)
            Toast.show("已加入待播清单")
            return
        }
        // 点击待播清单歌曲：立刻转为当前播放歌曲并开始播放，平滑滚回顶部
        AudioEngine.shared.playUpNextItem(at: indexPath.row)
        tableView.setContentOffset(.zero, animated: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        if isAddingToQueue && indexPath.section == 0 { return nil }
        let del = UIContextualAction(style: .destructive, title: "删除") { _, _, done in
            AudioEngine.shared.removeUpNextItem(at: indexPath.row)
            done(true)
        }
        del.backgroundColor = Theme.accent
        return UISwipeActionsConfiguration(actions: [del])
    }

    // MARK: 待播清单拖拽调序（按住手柄直接拖，或长按整行）

    private func isOnHandle(_ point: CGPoint) -> Bool {
        return point.x >= tableView.bounds.width - 64
    }

    @objc private func handleQueueLongPress(_ gr: UILongPressGestureRecognizer) {
        let upNextSection = isAddingToQueue ? 1 : 0
        let loc = gr.location(in: tableView)
        dragTouchY = loc.y - tableView.contentOffset.y

        switch gr.state {
        case .began:
            guard draggingIndexPath == nil,
                  let ip = tableView.indexPathForRow(at: loc), ip.section == upNextSection,
                  let cell = tableView.cellForRow(at: ip),
                  let snap = cell.snapshotView(afterScreenUpdates: false) else { return }
            Haptic.light()
            draggingIndexPath = ip
            dragSourceIndexPath = ip
            snap.frame = cell.frame
            snap.alpha = 0.94
            snap.layer.shadowColor = UIColor.black.cgColor
            snap.layer.shadowOpacity = 0.14
            snap.layer.shadowRadius = 6
            snap.layer.shadowOffset = CGSize(width: 0, height: 3)
            tableView.addSubview(snap)
            dragSnapshot = snap
            UIView.animate(withDuration: 0.18) {
                snap.transform = CGAffineTransform(scaleX: 1.02, y: 1.02)
                cell.alpha = 0.0
            }
            let link = CADisplayLink(target: self, selector: #selector(autoScrollStep))
            link.add(to: .main, forMode: .common)
            autoScrollLink = link
        case .changed:
            updateDrag()
        case .ended:
            finishDrag(commit: true)
        default:
            finishDrag(commit: false)
        }
    }

    private func updateDrag() {
        guard let snap = dragSnapshot, let srcIP = draggingIndexPath else { return }
        let y = tableView.contentOffset.y + dragTouchY
        snap.center = CGPoint(x: snap.center.x, y: y)
        let count = AudioEngine.shared.upNextSongs.count
        guard count > 0 else { return }
        let firstY = tableView.rectForRow(at: IndexPath(row: 0, section: srcIP.section)).minY
        let rowH = tableView.rowHeight > 0 ? tableView.rowHeight : Theme.rowDouble
        let row = max(0, min(count - 1, Int(floor((y - firstY) / rowH))))
        if row != srcIP.row {
            let dst = IndexPath(row: row, section: srcIP.section)
            draggingIndexPath = dst
            tableView.moveRow(at: srcIP, to: dst)
            if let snapView = dragSnapshot { tableView.bringSubviewToFront(snapView) }
        }
    }

    @objc private func autoScrollStep() {
        let edge: CGFloat = 90
        let h = tableView.bounds.height
        var speed: CGFloat = 0
        if dragTouchY < edge {
            speed = -10 * min(1, (edge - dragTouchY) / edge)
        } else if dragTouchY > h - edge {
            speed = 10 * min(1, (dragTouchY - (h - edge)) / edge)
        }
        guard speed != 0 else { return }
        let maxY = max(0, tableView.contentSize.height + tableView.contentInset.bottom - h)
        let minY = min(tableView.contentOffset.y, nowPlayingContainer.bounds.height)
        let y = max(minY, min(maxY, tableView.contentOffset.y + speed))
        guard y != tableView.contentOffset.y else { return }
        tableView.contentOffset.y = y
        updateDrag()
    }

    private func finishDrag(commit: Bool) {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
        guard let dst = draggingIndexPath, let src = dragSourceIndexPath else { return }
        draggingIndexPath = nil
        dragSourceIndexPath = nil
        dragSnapshot?.removeFromSuperview()
        dragSnapshot = nil
        for cell in tableView.visibleCells {
            cell.layer.removeAllAnimations()
            cell.alpha = 1
        }
        if commit && src != dst {
            AudioEngine.shared.moveUpNextItem(from: src.row, to: dst.row)
        } else {
            reloadQueue()
        }
    }

    // MARK: 待播清单「+」搜索框（300ms 防抖检索服务端）

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        queueSearchWorkItem?.cancel()
        queueSearchTask?.cancel()
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            queueSearchResults = []
            reloadQueue()
            return
        }
        scheduleQueueSearch()
    }

    private func scheduleQueueSearch() {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isAddingToQueue else { return }
            if self.queueSearchBar.mmIsComposing { self.scheduleQueueSearch(); return }
            let q = (self.queueSearchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return }
            self.queueSearchTask = SubsonicAPI.shared.search(query: q, artistCount: 0, albumCount: 0, songCount: 20) { [weak self] result in
                guard let self = self, self.isAddingToQueue else { return }
                switch result {
                case .success(let r):
                    self.queueSearchResults = r.songs
                    self.reloadQueue()
                    if r.songs.isEmpty { Toast.show("没有找到相关歌曲") }
                case .failure:
                    Toast.show("搜索失败") { [weak self] in self?.scheduleQueueSearch() }
                }
            }
        }
        queueSearchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    // MARK: 下拉关闭手势（仅顶部或表在最顶部时生效，过程中顶部 ∨ 箭头平滑变直线）

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === handleDrag || gestureRecognizer === longPressDrag {
            let p = touch.location(in: tableView)
            guard let ip = tableView.indexPathForRow(at: p), ip.section == (isAddingToQueue ? 1 : 0) else { return false }
            return isOnHandle(p) == (gestureRecognizer === handleDrag)
        }
        if touch.view is UISlider { return false }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if draggingIndexPath != nil { return false }
        let v = pan.velocity(in: view)
        // 只响应向下拉，且当表在顶部（或直接按住顶部 grabber）时才触发下拉关闭
        guard v.y > 0, abs(v.y) > abs(v.x) else { return false }
        let loc = pan.location(in: view)
        if loc.y <= grabberView.frame.maxY + 12 { return true }
        if isShowingLyrics && lyricsView.canScrollUp {
            let lyricLoc = pan.location(in: lyricsView)
            if lyricsView.bounds.contains(lyricLoc) { return false }
        }
        return tableView.contentOffset.y <= 1.0
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            let ty = max(0, pan.translation(in: view).y)
            view.transform = CGAffineTransform(translationX: 0, y: ty)
            // 下拉 0~75pt 过程中，顶部 ∨ 箭头平滑拉直为一根水平直线
            grabberView.setMorphProgress(ty / 75.0)
        case .ended, .cancelled:
            let ty = max(0, pan.translation(in: view).y)
            let vy = pan.velocity(in: view).y
            if pan.state == .ended, ty > 120 || vy > 850 {
                let targetY = max(view.bounds.height, ty + 80)
                UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
                    self.view.transform = CGAffineTransform(translationX: 0, y: targetY)
                }) { _ in
                    self.dismiss(animated: false, completion: nil)
                }
            } else {
                UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.84,
                               initialSpringVelocity: 0.4, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                    self.view.transform = .identity
                }, completion: nil)
                grabberView.setMorphProgress(0)
            }
        default:
            break
        }
    }
}

// MARK: - 待播清单单元格（56pt 固定行高 + 右侧 ≡ 排序手柄）

private final class UpNextSongCell: UITableViewCell {
    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let handleIcon = UIImageView()
    private let bottomLine = Theme.makeHairlineView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .white
        contentView.backgroundColor = .white
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = UIColor(white: 0.96, alpha: 1.0)

        titleLabel.font = UIFont.systemFont(ofSize: 16)
        titleLabel.textColor = Theme.primaryText
        titleLabel.backgroundColor = .white
        titleLabel.isOpaque = true
        titleLabel.lineBreakMode = .byTruncatingTail

        artistLabel.font = UIFont.systemFont(ofSize: 13)
        artistLabel.textColor = Theme.secondaryText
        artistLabel.backgroundColor = .white
        artistLabel.isOpaque = true
        artistLabel.lineBreakMode = .byTruncatingTail

        handleIcon.image = IconFactory.image(.dragHandle, size: 18)
        handleIcon.tintColor = Theme.chevronGray
        handleIcon.contentMode = .scaleAspectFit

        contentView.addSubview(coverView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)
        contentView.addSubview(handleIcon)
        contentView.addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(song: Song, showSeparator: Bool) {
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 88, radius: Theme.thumbRadius, serverSize: 150)
        titleLabel.text = song.title
        artistLabel.text = [song.artist, song.album].compactMap { $0 }.joined(separator: " · ")
        bottomLine.isHidden = !showSeparator
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = bounds.height
        coverView.frame = CGRect(x: 20, y: (h - 44) / 2, width: 44, height: 44)
        handleIcon.frame = CGRect(x: w - 20 - 22, y: (h - 22) / 2, width: 22, height: 22)
        let textX: CGFloat = 76
        let textW = max(0, handleIcon.frame.minX - 10 - textX)
        titleLabel.frame = CGRect(x: textX, y: (h - 40) / 2, width: textW, height: 21)
        artistLabel.frame = CGRect(x: textX, y: (h - 40) / 2 + 21, width: textW, height: 18)
        bottomLine.frame = CGRect(x: textX, y: h - Theme.hairline, width: max(0, w - textX - 20), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
        alpha = 1
    }
}

private final class QueueSearchResultCell: UITableViewCell {
    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let badgeLabel = UILabel()
    private let bottomLine = Theme.makeHairlineView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Theme.sidebarBackground
        contentView.backgroundColor = Theme.sidebarBackground

        titleLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = Theme.primaryText
        artistLabel.font = UIFont.systemFont(ofSize: 12)
        artistLabel.textColor = Theme.secondaryText

        badgeLabel.text = "+ 添加"
        badgeLabel.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = Theme.accent
        badgeLabel.textAlignment = .center
        badgeLabel.backgroundColor = Theme.accentSoft
        badgeLabel.layer.cornerRadius = 11
        badgeLabel.layer.masksToBounds = true

        contentView.addSubview(coverView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)
        contentView.addSubview(badgeLabel)
        contentView.addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(song: Song, showSeparator: Bool, added: Bool) {
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 88, radius: Theme.thumbRadius, serverSize: 150)
        titleLabel.text = song.title
        artistLabel.text = [song.artist, song.album].compactMap { $0 }.joined(separator: " · ")
        bottomLine.isHidden = !showSeparator
        badgeLabel.text = added ? "已添加" : "+ 添加"
        badgeLabel.textColor = added ? Theme.secondaryText : Theme.accent
        badgeLabel.backgroundColor = added ? Theme.separator : Theme.accentSoft
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = bounds.height
        coverView.frame = CGRect(x: 20, y: (h - 38) / 2, width: 38, height: 38)
        badgeLabel.frame = CGRect(x: w - 20 - 54, y: (h - 22) / 2, width: 54, height: 22)
        let textX: CGFloat = 68
        let textW = max(0, badgeLabel.frame.minX - 10 - textX)
        titleLabel.frame = CGRect(x: textX, y: (h - 36) / 2, width: textW, height: 19)
        artistLabel.frame = CGRect(x: textX, y: (h - 36) / 2 + 19, width: textW, height: 16)
        bottomLine.frame = CGRect(x: textX, y: h - Theme.hairline, width: max(0, w - textX - 20), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
    }
}

// MARK: - 扩大触摸区域的进度条（按在轨道任意位置都能开始拖动）

final class ScrubSlider: UISlider {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        return bounds.insetBy(dx: -16, dy: -12).contains(point)
    }

    private var manualStart: (x: CGFloat, value: Float)?

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        manualStart = nil
        if !super.beginTracking(touch, with: event) {
            manualStart = (touch.location(in: self).x, value)
        }
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard let start = manualStart else { return super.continueTracking(touch, with: event) }
        let span = maximumValue - minimumValue
        let delta = Float((touch.location(in: self).x - start.x) / max(1, bounds.width)) * span
        setValue(start.value + delta, animated: false)
        sendActions(for: .valueChanged)
        return true
    }
}

// MARK: - 歌曲通用操作（播放页、曲目列表、搜索结果共用）

enum SongActions {
    private static var presenter: UIViewController? {
        var top = Toast.mainWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    static func presentMenu(for song: Song, fromPlayer: Bool, showAlbumLink: Bool) {
        guard let host = presenter, !(host is MoreActionSheetController) else { return }
        host.view.window?.endEditing(true)
        let sheet = MoreActionSheetController(song: song, fromPlayer: fromPlayer, showAlbumLink: showAlbumLink)
        sheet.modalPresentationStyle = .overFullScreen
        sheet.modalTransitionStyle = .crossDissolve
        host.present(sheet, animated: true, completion: nil)
    }

    static func playNext(_ song: Song) {
        let hadQueue = AudioEngine.shared.currentSong != nil
        AudioEngine.shared.playNextInQueue(song)
        if hadQueue { Toast.show("已加入下一首") }
    }

    static func addToEnd(_ song: Song) {
        let hadQueue = AudioEngine.shared.currentSong != nil
        AudioEngine.shared.addToQueueEnd(song)
        if hadQueue { Toast.show("已添加到队尾") }
    }

    static func toggleFavorite(_ song: Song) {
        let store = FavoritesStore.shared
        guard store.isLoaded else {
            // 状态未知时先同步，避免把已收藏的歌误判
            store.refresh { error in
                if error != nil {
                    Toast.show("收藏状态获取失败") { toggleFavorite(song) }
                } else {
                    setFavorite(song, !store.contains(song.id))
                }
            }
            return
        }
        setFavorite(song, !store.contains(song.id))
    }

    private static func setFavorite(_ song: Song, _ on: Bool) {
        FavoritesStore.shared.set(song.id, starred: on) { error in
            if error != nil {
                Toast.show(on ? "收藏失败" : "取消收藏失败") { setFavorite(song, on) }
            } else {
                Toast.show(on ? "已添加到“我喜欢”" : "已取消喜欢")
            }
        }
    }

    static func openAlbum(_ song: Song) {
        SubsonicAPI.shared.getSongLinks(id: song.id) { result in
            switch result {
            case .failure:
                Toast.show("专辑信息获取失败") { openAlbum(song) }
            case .success(let links):
                guard let id = links.albumID, !id.isEmpty else { Toast.show("没有找到对应的专辑"); return }
                let album = Album(id: id, name: song.album ?? "专辑", artist: song.artist, coverArt: song.coverArt, songCount: nil, year: nil)
                MainContainerController.current?.openDetail(SongListViewController(album: album))
            }
        }
    }

    static func openArtist(_ song: Song) {
        SubsonicAPI.shared.getSongLinks(id: song.id) { result in
            switch result {
            case .failure:
                Toast.show("艺人信息获取失败") { openArtist(song) }
            case .success(let links):
                guard let id = links.artistID, !id.isEmpty else { Toast.show("没有找到对应的艺人"); return }
                SubsonicAPI.shared.getArtist(id: id) { res in
                    let artist = (try? res.get()) ?? Artist(id: id, name: song.artist ?? "", albumCount: nil, coverArt: nil)
                    let vc = LibraryViewController(mode: .artistAlbums(artist))
                    vc.navigationItem.largeTitleDisplayMode = .never
                    MainContainerController.current?.openDetail(vc)
                }
            }
        }
    }

    static func share(_ song: Song) {
        guard let host = presenter else { return }
        let text = [song.title, song.artist, song.album].compactMap { $0 }.joined(separator: " - ")
        let av = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        anchor(av, in: host)
        host.present(av, animated: true, completion: nil)
    }

    static func choosePlaylist(for song: Song) {
        _ = SubsonicAPI.shared.getPlaylists { result in
            switch result {
            case .failure:
                Toast.show("歌单加载失败") { choosePlaylist(for: song) }
            case .success(let lists):
                guard let host = presenter else { return }
                let alert = UIAlertController(title: "添加到歌单", message: nil, preferredStyle: .actionSheet)
                alert.addAction(UIAlertAction(title: "＋ 新建歌单并添加…", style: .default) { _ in
                    promptCreatePlaylist(initialSong: song)
                })
                for pl in lists {
                    alert.addAction(UIAlertAction(title: pl.name, style: .default) { _ in add(song, to: pl) })
                }
                alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
                anchor(alert, in: host)
                host.present(alert, animated: true, completion: nil)
            }
        }
    }

    private static func promptCreatePlaylist(initialSong: Song) {
        guard let host = presenter else { return }
        let alert = UIAlertController(title: "新建歌单", message: "创建后将自动加入“\(initialSong.title)”", preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "输入歌单名称"
            f.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "创建并添加", style: .default) { _ in
            let name = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            SubsonicAPI.shared.createPlaylist(name: name, songID: initialSong.id) { res in
                switch res {
                case .success: Toast.show("已创建并添加到“\(name)”")
                case .failure: Toast.show("创建歌单失败")
                }
            }
        })
        host.present(alert, animated: true, completion: nil)
    }

    static func presentSleepTimer() {
        guard let host = presenter else { return }
        let summary = AudioEngine.shared.sleepTimerSummary
        let sheet = UIAlertController(title: "睡眠定时", message: summary, preferredStyle: .actionSheet)
        for mins in [15, 30, 45, 60] {
            sheet.addAction(UIAlertAction(title: "\(mins) 分钟后暂停", style: .default) { _ in
                AudioEngine.shared.setSleepTimer(minutes: mins)
                Toast.show("\(mins) 分钟后暂停播放")
            })
        }
        sheet.addAction(UIAlertAction(title: "播完当前歌曲后暂停", style: .default) { _ in
            AudioEngine.shared.setSleepAfterCurrentTrack()
            Toast.show("播完当前歌曲后暂停")
        })
        if summary != nil {
            sheet.addAction(UIAlertAction(title: "关闭睡眠定时", style: .destructive) { _ in
                AudioEngine.shared.setSleepTimer(minutes: nil)
                Toast.show("已关闭睡眠定时")
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        anchor(sheet, in: host)
        host.present(sheet, animated: true, completion: nil)
    }

    private static func add(_ song: Song, to pl: Playlist) {
        SubsonicAPI.shared.addSongToPlaylist(playlistID: pl.id, songID: song.id) { result in
            if case .failure = result {
                Toast.show("添加到歌单失败") { add(song, to: pl) }
            } else {
                Toast.show("已添加到“\(pl.name)”")
            }
        }
    }

    private static func anchor(_ vc: UIViewController, in host: UIViewController) {
        guard let pop = vc.popoverPresentationController else { return }
        pop.sourceView = host.view
        pop.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
        pop.permittedArrowDirections = []
    }
}

// MARK: - 歌曲操作菜单（顶部信息可前往专辑）

private final class MenuRow: UIControl {
    var handler: (() -> Void)?
    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? UIColor(white: 0, alpha: 0.06) : .clear }
    }
}

private final class MoreActionSheetController: UIViewController {
    private let song: Song
    private let fromPlayer: Bool
    private let showAlbumLink: Bool
    private let dimView = UIView()
    private let cardView = UIView()
    private let cancelButton = UIButton(type: .custom)
    private let headerControl = MenuRow()

    private let coverView = CoverImageView()
    private let songTitleLabel = UILabel()
    private let songArtistLabel = UILabel()
    private let songAlbumLabel = UILabel()
    private let chevronView = UIImageView()

    private var actionRows: [MenuRow] = []

    init(song: Song, fromPlayer: Bool, showAlbumLink: Bool) {
        self.song = song
        self.fromPlayer = fromPlayer
        self.showAlbumLink = showAlbumLink && !(song.album ?? "").isEmpty
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true

        dimView.backgroundColor = UIColor(white: 0, alpha: 0.36)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = UIColor(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0, alpha: 0.98)
        cardView.layer.cornerRadius = 12
        cardView.layer.masksToBounds = true
        view.addSubview(cardView)

        let s = song
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 120, radius: 6, serverSize: 150)
        coverView.isUserInteractionEnabled = false
        songTitleLabel.text = song.title
        songTitleLabel.font = UIFont.boldSystemFont(ofSize: 16)
        songTitleLabel.textColor = Theme.primaryText
        songArtistLabel.text = song.artist ?? ""
        songArtistLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        songArtistLabel.textColor = Theme.primaryText
        songAlbumLabel.text = song.album ?? ""
        songAlbumLabel.font = UIFont.systemFont(ofSize: 14)
        songAlbumLabel.textColor = Theme.secondaryText
        chevronView.image = IconFactory.image(.chevron, size: 14)
        chevronView.tintColor = Theme.chevronGray
        chevronView.isHidden = !showAlbumLink

        headerControl.isUserInteractionEnabled = showAlbumLink
        headerControl.handler = { SongActions.openAlbum(s) }
        headerControl.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
        headerControl.isAccessibilityElement = true
        headerControl.accessibilityLabel = [song.title, song.artist, song.album].compactMap { $0 }.joined(separator: "，")
        if showAlbumLink {
            headerControl.accessibilityTraits = .button
            headerControl.accessibilityHint = "前往专辑"
        }
        cardView.addSubview(headerControl)
        for v in [coverView, songTitleLabel, songArtistLabel, songAlbumLabel, chevronView] as [UIView] {
            headerControl.addSubview(v)
        }

        if !fromPlayer {
            let liked = FavoritesStore.shared.contains(song.id)
            addRow(liked ? "取消喜欢" : "喜欢", liked ? .heart : .heartOutline) { SongActions.toggleFavorite(s) }
            addRow("下一首播放", .playNext) { SongActions.playNext(s) }
            addRow("添加到队尾", .addToEnd) { SongActions.addToEnd(s) }
        }
        addRow("添加到歌单…", .addPlaylist) { SongActions.choosePlaylist(for: s) }
        if fromPlayer {
            let sleepTitle = AudioEngine.shared.sleepTimerSummary.map { "睡眠定时（\($0)）" } ?? "睡眠定时…"
            addRow(sleepTitle, .clock) { SongActions.presentSleepTimer() }
        }
        if !(song.artist ?? "").isEmpty {
            addRow("前往艺人", .person) { SongActions.openArtist(s) }
        }
        addRow("分享歌曲…", .share) { SongActions.share(s) }

        cancelButton.backgroundColor = .white
        cancelButton.layer.cornerRadius = 12
        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(Theme.accent, for: .normal)
        cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        view.addSubview(cancelButton)
    }

    private func addRow(_ title: String, _ icon: IconFactory.Kind, _ handler: @escaping () -> Void) {
        let row = MenuRow()
        row.handler = handler
        row.addTarget(self, action: #selector(rowTapped(_:)), for: .touchUpInside)
        row.isAccessibilityElement = true
        row.accessibilityLabel = title
        row.accessibilityTraits = .button

        let topLine = Theme.makeHairlineView()
        topLine.tag = 100
        let lbl = UILabel()
        lbl.text = title
        lbl.font = UIFont.systemFont(ofSize: 17)
        lbl.textColor = Theme.accent
        lbl.tag = 101

        let iv = UIImageView(image: IconFactory.image(icon, size: 22))
        iv.tintColor = Theme.accent
        iv.contentMode = .scaleAspectFit
        iv.tag = 102

        row.addSubview(topLine)
        row.addSubview(lbl)
        row.addSubview(iv)
        actionRows.append(row)
        cardView.addSubview(row)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        let bottomSafe = view.safeAreaInsets.bottom
        dimView.frame = view.bounds

        let cardW = min(w - 20, 420)
        let cardX = (w - cardW) / 2
        let cancelH: CGFloat = 54
        let headerH: CGFloat = 86
        let rowH: CGFloat = actionRows.count > 4 ? 50 : 54
        let cardH = headerH + CGFloat(actionRows.count) * rowH

        let cancelY = h - bottomSafe - 10 - cancelH
        cancelButton.frame = CGRect(x: cardX, y: cancelY, width: cardW, height: cancelH)
        cardView.frame = CGRect(x: cardX, y: cancelY - 8 - cardH, width: cardW, height: cardH)

        headerControl.frame = CGRect(x: 0, y: 0, width: cardW, height: headerH)
        coverView.frame = CGRect(x: 14, y: 14, width: 58, height: 58)
        chevronView.frame = CGRect(x: cardW - 26, y: 36, width: 12, height: 14)
        let tx: CGFloat = 84
        let tw = max(0, (chevronView.isHidden ? (cardW - 14) : (chevronView.frame.minX - 8)) - tx)
        songTitleLabel.frame = CGRect(x: tx, y: 14, width: tw, height: 20)
        songArtistLabel.frame = CGRect(x: tx, y: 35, width: tw, height: 19)
        songAlbumLabel.frame = CGRect(x: tx, y: 55, width: tw, height: 18)

        var y = headerH
        for row in actionRows {
            row.frame = CGRect(x: 0, y: y, width: cardW, height: rowH)
            row.viewWithTag(100)?.frame = CGRect(x: 0, y: 0, width: cardW, height: Theme.hairline)
            row.viewWithTag(101)?.frame = CGRect(x: 16, y: 0, width: cardW - 60, height: rowH)
            row.viewWithTag(102)?.frame = CGRect(x: cardW - 16 - 24, y: (rowH - 24) / 2, width: 24, height: 24)
            y += rowH
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        dismissSelf()
        return true
    }

    @objc private func dismissSelf() { dismiss(animated: true, completion: nil) }

    @objc private func rowTapped(_ row: MenuRow) {
        let handler = row.handler
        dismiss(animated: true) { handler?() }
    }
}

// MARK: - iPhone 底部圆角卡片自定义转场（零外部依赖，纯 iOS 8+ API）

final class SheetTransitionDelegate: NSObject, UIViewControllerTransitioningDelegate {
    func presentationController(forPresented presented: UIViewController,
                                presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        return SheetPresentationController(presentedViewController: presented, presenting: presenting)
    }

    func animationController(forPresented presented: UIViewController,
                             presenting: UIViewController,
                             source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return SheetAnimator(isPresenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return SheetAnimator(isPresenting: false)
    }
}

private final class SheetPresentationController: UIPresentationController {
    private let dimmingView = UIView()

    override init(presentedViewController: UIViewController, presenting presentingViewController: UIViewController?) {
        super.init(presentedViewController: presentedViewController, presenting: presentingViewController)
        dimmingView.backgroundColor = UIColor(white: 0, alpha: 0.28)
        dimmingView.alpha = 0
    }

    override var frameOfPresentedViewInContainerView: CGRect {
        let b = containerView?.bounds ?? UIScreen.main.bounds
        // 严格避开状态栏（iPhone 6 为 20pt，刘海屏为 44pt），顶部留 6pt 压暗缝隙不与状态栏重叠
        let statusH = max(20, containerView?.safeAreaInsets.top ?? 20)
        let topY = statusH + 6
        return CGRect(x: 0, y: topY, width: b.width, height: max(0, b.height - topY))
    }

    override func presentationTransitionWillBegin() {
        guard let container = containerView else { return }
        dimmingView.frame = container.bounds
        dimmingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.addSubview(dimmingView)

        if let presentedView = presentedView {
            if presentedView.transform == .identity {
                presentedView.frame = frameOfPresentedViewInContainerView
            }
            container.addSubview(presentedView)
        }
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in
            self.dimmingView.alpha = 1
        }, completion: nil)
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        if !completed { dimmingView.removeFromSuperview() }
    }

    override func dismissalTransitionWillBegin() {
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in
            self.dimmingView.alpha = 0
        }, completion: nil)
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        if completed { dimmingView.removeFromSuperview() }
    }

    override func containerViewWillLayoutSubviews() {
        if let pv = presentedView, pv.transform == .identity {
            pv.frame = frameOfPresentedViewInContainerView
        }
    }
}

private final class SheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool

    init(isPresenting: Bool) { self.isPresenting = isPresenting }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        return isPresenting ? 0.34 : 0.28
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let container = transitionContext.containerView
        let duration = transitionDuration(using: transitionContext)

        if isPresenting {
            guard let toVC = transitionContext.viewController(forKey: .to),
                  let toView = transitionContext.view(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            toView.frame = transitionContext.finalFrame(for: toVC)
            container.addSubview(toView)
            let targetY = toView.frame.minY
            toView.frame.origin.y = container.bounds.height
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                toView.frame.origin.y = targetY
            }, completion: { _ in
                toView.frame = transitionContext.finalFrame(for: toVC)
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
        } else {
            guard let fromView = transitionContext.view(forKey: .from) else {
                transitionContext.completeTransition(false)
                return
            }
            let targetY = container.bounds.height
            UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
                fromView.frame.origin.y = targetY
            }, completion: { _ in
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
        }
    }
}
