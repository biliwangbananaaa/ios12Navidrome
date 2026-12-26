import UIKit
import MediaPlayer
import AVKit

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

private final class DynamicLyricsView: UIView, UIScrollViewDelegate {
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

    private let inactiveColor = UIColor(red: 0xC2 / 255.0, green: 0xC2 / 255.0, blue: 0xC7 / 255.0, alpha: 1.0)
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
            lbl.font = UIFont.boldSystemFont(ofSize: 20)
            lbl.textColor = isSynced ? inactiveColor : activeColor
            lbl.numberOfLines = 0
            lbl.tag = i
            lbl.isUserInteractionEnabled = (line.time != nil)
            if line.time != nil {
                lbl.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(lineTapped(_:))))
                lbl.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            }
            scrollView.addSubview(lbl)
            lineLabels.append(lbl)
        }
        layoutLyricLabels()
        sync(to: AudioEngine.shared.currentTime, animated: false)
    }

    private func layoutLyricLabels() {
        let w = bounds.width
        guard w > 0, !lineLabels.isEmpty else { return }
        let padX: CGFloat = 12
        let textW = max(80, w - padX * 2)
        let topPad = max(24, bounds.height * 0.34)
        var y = topPad
        for lbl in lineLabels {
            let savedTransform = lbl.transform
            lbl.transform = .identity
            let sz = lbl.sizeThatFits(CGSize(width: textW, height: .greatestFiniteMagnitude))
            let h = max(28, ceil(sz.height))
            lbl.frame = CGRect(x: padX, y: y, width: textW, height: h)
            lbl.transform = savedTransform
            y += h + 18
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
                oldLbl.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
            }
            if found >= 0 && found < self.lineLabels.count {
                let newLbl = self.lineLabels[found]
                newLbl.textColor = self.activeColor
                newLbl.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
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
    private let dot0 = UIView()
    private let dot1 = UIView()

    private let slider = UISlider()
    private let currentTimeLabel = UILabel()
    private let remainingTimeLabel = UILabel()
    private let bufferingSpinner = UIActivityIndicatorView(style: .gray)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()

    private let prevButton = UIButton(type: .custom)
    private let playPauseButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)

    // 音量条上方 4 键（从左到右：随机 · 循环 · AirPlay · 更多）
    private let shuffleButton = UIButton(type: .custom)
    private let repeatButton = UIButton(type: .custom)
    private let routePickerView = AVRoutePickerView()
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

    // 长按拖拽调序状态
    private var draggingIndexPath: IndexPath?
    private var dragSnapshot: UIView?

    private var isScrubbing = false
    private var isShowingLyrics = false
    private var lastSongID: String?
    private var lastRenderedPlaying: Bool?
    private var lastShuffleState: Bool?
    private var lastRepeatMode: AudioEngine.RepeatMode?
    private var lastHeaderSize: CGSize = .zero

    private lazy var panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    private var isPadFormSheet: Bool {
        return modalPresentationStyle == .formSheet || UIDevice.current.userInterfaceIdiom == .pad
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .default }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        if modalPresentationStyle == .custom {
            view.layer.cornerRadius = 14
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
        tableView.rowHeight = 56
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.showsVerticalScrollIndicator = false
        tableView.keyboardDismissMode = .onDrag
        tableView.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 24))
        tableView.register(UpNextSongCell.self, forCellReuseIdentifier: "upnext")
        tableView.register(QueueSearchResultCell.self, forCellReuseIdentifier: "qsearch")
        view.addSubview(tableView)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleQueueLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        tableView.addGestureRecognizer(longPress)

        setupNowPlayingHeader()

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(playbackChanged), name: .mmPlaybackChanged, object: nil)
        nc.addObserver(self, selector: #selector(progressTick), name: .mmProgressTick, object: nil)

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
        pagerScrollView.showsHorizontalScrollIndicator = false
        pagerScrollView.bounces = true
        pagerScrollView.delegate = self

        // 播放时专辑封面无阴影（贴合截图 1，同时减少 GPU 合成开销）
        coverView.contentMode = .scaleAspectFill
        coverView.layer.shadowOpacity = 0

        lyricsView.onSeek = { seconds in
            AudioEngine.shared.seek(to: seconds)
        }

        pagerScrollView.addSubview(coverView)
        pagerScrollView.addSubview(lyricsView)
        nowPlayingContainer.addSubview(pagerScrollView)

        for (i, d) in [dot0, dot1].enumerated() {
            d.layer.cornerRadius = 3
            d.backgroundColor = i == 0 ? UIColor(white: 0, alpha: 0.42) : UIColor(white: 0, alpha: 0.14)
            nowPlayingContainer.addSubview(d)
        }

        // 进度条（小圆灰点 + 灰轨）
        slider.minimumTrackTintColor = Theme.secondaryText
        slider.maximumTrackTintColor = Theme.separator
        slider.setThumbImage(makeSmallDotThumb(), for: .normal)
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.addTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderTouchUpInside), for: .touchUpInside)
        slider.addTarget(self, action: #selector(sliderTouchUpOutside), for: .touchUpOutside)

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
        titleLabel.font = UIFont.boldSystemFont(ofSize: 21)
        titleLabel.textColor = Theme.primaryText
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = UIFont.systemFont(ofSize: 17)
        subtitleLabel.textColor = Theme.accent
        subtitleLabel.textAlignment = .center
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

        // 音量条上方 4 键：随机 · 循环 · AirPlay · 更多
        shuffleButton.tintColor = Theme.secondaryText
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)

        repeatButton.tintColor = Theme.secondaryText
        repeatButton.addTarget(self, action: #selector(repeatTapped), for: .touchUpInside)

        // 直接使用原生 AVRoutePickerView（iOS 11+ 自带清晰 AirPlay 图标），避免叠两层图标发糊
        routePickerView.tintColor = Theme.accent
        routePickerView.activeTintColor = Theme.accent

        moreButton.setImage(IconFactory.image(.moreDots, size: 22), for: .normal)
        moreButton.tintColor = Theme.accent
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)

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
                  shuffleButton, repeatButton, routePickerView, moreButton,
                  volLowIcon, volumeView, volHighIcon] {
            nowPlayingContainer.addSubview(v)
        }

        // 待播清单「+」搜索框
        queueSearchBar.delegate = self
        queueSearchBar.placeholder = "搜索曲库，点击置顶添加到待播清单"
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
        let grabberH: CGFloat = 28
        grabberView.frame = CGRect(x: 0, y: 6, width: w, height: grabberH)

        let tableY = grabberView.frame.maxY
        let tableH = max(0, h - tableY)
        tableView.frame = CGRect(x: 0, y: tableY, width: w, height: tableH)

        let headerSize = CGSize(width: w, height: max(480, tableH - bottomSafe))
        if headerSize != lastHeaderSize {
            lastHeaderSize = headerSize
            nowPlayingContainer.frame = CGRect(origin: .zero, size: headerSize)
            layoutNowPlayingHeader(width: headerSize.width, height: headerSize.height)
            tableView.tableHeaderView = nowPlayingContainer
        }
    }

    private func layoutNowPlayingHeader(width w: CGFloat, height h: CGFloat) {
        let volH: CGFloat = 28
        let volY = h - 12 - volH
        let utilH: CGFloat = 40
        let utilY = volY - 10 - utilH
        let transH: CGFloat = 64
        let transY = utilY - 10 - transH
        let subY = transY - 10 - 22
        let titleY = subY - 4 - 26
        let timeY = titleY - 12 - 16
        let sliderH: CGFloat = 24
        let sliderY = timeY - sliderH

        let pagerTop: CGFloat = 4
        let dotsY = sliderY - 12
        let pagerH = max(170, dotsY - pagerTop - 6)
        let coverSide = min(w - 56, min(286, pagerH - 4))

        pagerScrollView.frame = CGRect(x: 0, y: pagerTop, width: w, height: pagerH)
        pagerScrollView.contentSize = CGSize(width: w * 2, height: pagerH)

        // 保留当前缩放在赋值 frame 时不失真
        let savedTransform = coverView.transform
        coverView.transform = .identity
        coverView.frame = CGRect(x: (w - coverSide) / 2, y: (pagerH - coverSide) / 2, width: coverSide, height: coverSide)
        coverView.transform = savedTransform

        lyricsView.frame = CGRect(x: w + 16, y: 0, width: max(0, w - 32), height: pagerH)

        dot0.frame = CGRect(x: w / 2 - 8, y: dotsY, width: 6, height: 6)
        dot1.frame = CGRect(x: w / 2 + 2, y: dotsY, width: 6, height: 6)

        slider.frame = CGRect(x: 24, y: sliderY, width: max(0, w - 48), height: sliderH)
        currentTimeLabel.frame = CGRect(x: 24, y: timeY, width: 80, height: 16)
        remainingTimeLabel.frame = CGRect(x: w - 104, y: timeY, width: 80, height: 16)
        bufferingSpinner.center = CGPoint(x: w / 2, y: timeY + 8)

        titleLabel.frame = CGRect(x: 20, y: titleY, width: max(0, w - 40), height: 26)
        subtitleLabel.frame = CGRect(x: 20, y: subY, width: max(0, w - 40), height: 22)

        let midY = transY + transH / 2
        playPauseButton.frame = CGRect(x: w / 2 - 32, y: midY - 32, width: 64, height: 64)
        prevButton.frame = CGRect(x: w / 2 - 96 - 28, y: midY - 28, width: 56, height: 56)
        nextButton.frame = CGRect(x: w / 2 + 96 - 28, y: midY - 28, width: 56, height: 56)

        // 音量条上方 4 键均分（随机 · 循环 · AirPlay · 更多），居中 36×36 清晰图标
        let slotW = (w - 48) / 4
        let baseX: CGFloat = 24
        shuffleButton.frame = CGRect(x: baseX, y: utilY, width: slotW, height: utilH)
        repeatButton.frame = CGRect(x: baseX + slotW, y: utilY, width: slotW, height: utilH)
        let airplayCenterX = baseX + slotW * 2.5
        routePickerView.frame = CGRect(x: airplayCenterX - 18, y: utilY + (utilH - 36) / 2, width: 36, height: 36)
        moreButton.frame = CGRect(x: baseX + slotW * 3, y: utilY, width: slotW, height: utilH)

        // 音量条 + 两端灰色喇叭矢量图标
        volLowIcon.frame = CGRect(x: 24, y: volY + (volH - 16) / 2, width: 16, height: 16)
        volHighIcon.frame = CGRect(x: w - 24 - 18, y: volY + (volH - 18) / 2, width: 18, height: 18)
        volumeView.frame = CGRect(x: 48, y: volY + 2, width: max(0, w - 96), height: volH)
    }

    // MARK: 横向封面 <-> 动态歌词翻页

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
        isShowingLyrics = showing
        dot0.backgroundColor = showing ? UIColor(white: 0, alpha: 0.14) : UIColor(white: 0, alpha: 0.42)
        dot1.backgroundColor = showing ? UIColor(white: 0, alpha: 0.42) : UIColor(white: 0, alpha: 0.14)
        AudioEngine.shared.setProgressFrequency(showing ? .lyrics : .sheet)
        if showing {
            lyricsView.loadIfNeeded(for: AudioEngine.shared.currentSong)
            lyricsView.sync(to: AudioEngine.shared.currentTime, animated: false)
        }
    }

    // MARK: 状态与进度刷新

    @objc private func playbackChanged() {
        refreshAll(animateScale: true)
        tableView.reloadData()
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

        if song?.id != lastSongID {
            lastSongID = song?.id
            if let s = song {
                coverView.setCover(coverArtID: s.coverArt, pixelSize: 520, radius: 10, serverSize: 520)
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
            applyCoverScale(animated: animateScale)
        }

        if engine.isShuffle != lastShuffleState {
            lastShuffleState = engine.isShuffle
            shuffleButton.tintColor = engine.isShuffle ? Theme.accent : Theme.secondaryText
            shuffleButton.setImage(IconFactory.image(.shuffle, size: 22), for: .normal)
        }

        if engine.repeatMode != lastRepeatMode {
            lastRepeatMode = engine.repeatMode
            repeatButton.tintColor = engine.repeatMode == .off ? Theme.secondaryText : Theme.accent
            repeatButton.setImage(IconFactory.image(engine.repeatMode == .one ? .repeatOne : .repeatAll, size: 22), for: .normal)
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
        let sheet = MoreActionSheetController(song: song)
        sheet.modalPresentationStyle = .overCurrentContext
        sheet.modalTransitionStyle = .crossDissolve
        sheet.onShare = { [weak self] s in
            let text = [s.title, s.artist, s.album].compactMap { $0 }.joined(separator: " - ")
            let av = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            if let pop = av.popoverPresentationController, let self = self {
                pop.sourceView = self.moreButton
                pop.sourceRect = self.moreButton.bounds
            }
            self?.present(av, animated: true, completion: nil)
        }
        sheet.onAddToPlaylist = { [weak self] s in
            self?.presentPlaylistPicker(for: s)
        }
        present(sheet, animated: true, completion: nil)
    }

    private func presentPlaylistPicker(for song: Song) {
        _ = SubsonicAPI.shared.getPlaylists { [weak self] result in
            guard let self = self else { return }
            let alert = UIAlertController(title: "添加到歌单", message: nil, preferredStyle: .actionSheet)
            if case .success(let lists) = result, !lists.isEmpty {
                for pl in lists {
                    alert.addAction(UIAlertAction(title: pl.name, style: .default) { _ in
                        SubsonicAPI.shared.addSongToPlaylist(playlistID: pl.id, songID: song.id) { _ in }
                    })
                }
            } else {
                alert.message = "暂无可用云端歌单"
            }
            alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
            if let pop = alert.popoverPresentationController {
                pop.sourceView = self.moreButton
                pop.sourceRect = self.moreButton.bounds
            }
            self.present(alert, animated: true, completion: nil)
        }
    }

    @objc private func sliderTouchDown() { isScrubbing = true }

    @objc private func sliderChanged(_ sender: UISlider) {
        let val = TimeInterval(sender.value)
        let dur = AudioEngine.shared.duration
        currentTimeLabel.text = mmFormatTime(val)
        remainingTimeLabel.text = "-" + mmFormatTime(max(0, dur - val))
    }

    @objc private func sliderTouchUpInside() {
        isScrubbing = false
        let val = TimeInterval(slider.value)
        AudioEngine.shared.seek(to: val)
        if isShowingLyrics { lyricsView.sync(to: val, animated: true) }
        updateProgressUI()
    }

    @objc private func sliderTouchUpOutside() {
        isScrubbing = false
        updateProgressUI()
    }

    // MARK: 上滑「待播清单」UITableView（支持点击即播、左滑删除、长按调序、+ 搜索置顶）

    @objc private func toggleQueueSearch() {
        isAddingToQueue.toggle()
        if !isAddingToQueue {
            queueSearchWorkItem?.cancel()
            queueSearchTask?.cancel()
            queueSearchBar.text = ""
            queueSearchBar.resignFirstResponder()
            queueSearchResults = []
        }
        tableView.reloadData()
        if isAddingToQueue {
            let y = max(0, nowPlayingContainer.bounds.height - 20)
            tableView.setContentOffset(CGPoint(x: 0, y: y), animated: true)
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
        let container = UIView(frame: CGRect(x: 0, y: 0, width: w, height: section == 0 && isAddingToQueue ? 96 : 46))
        container.backgroundColor = Theme.background

        if section == 0 {
            let topLine = Theme.makeHairlineView()
            topLine.frame = CGRect(x: 16, y: 0, width: w - 32, height: Theme.hairline)
            container.addSubview(topLine)

            let title = UILabel(frame: CGRect(x: 20, y: 10, width: 120, height: 26))
            title.text = "待播清单"
            title.font = UIFont.boldSystemFont(ofSize: 18)
            title.textColor = Theme.primaryText
            container.addSubview(title)

            let countLbl = UILabel(frame: CGRect(x: 104, y: 14, width: 120, height: 20))
            countLbl.text = "\(AudioEngine.shared.upNextSongs.count) 首"
            countLbl.font = UIFont.systemFont(ofSize: 12)
            countLbl.textColor = Theme.secondaryText
            container.addSubview(countLbl)

            let plusBtn = UIButton(type: .custom)
            plusBtn.frame = CGRect(x: w - 20 - 30, y: 8, width: 30, height: 30)
            plusBtn.backgroundColor = Theme.buttonBackground
            plusBtn.layer.cornerRadius = 15
            plusBtn.tintColor = Theme.accent
            if isAddingToQueue {
                plusBtn.setTitle("×", for: .normal)
                plusBtn.setTitleColor(Theme.accent, for: .normal)
                plusBtn.titleLabel?.font = UIFont.systemFont(ofSize: 20, weight: .medium)
            } else {
                plusBtn.setImage(IconFactory.image(.plus, size: 16), for: .normal)
            }
            plusBtn.addTarget(self, action: #selector(toggleQueueSearch), for: .touchUpInside)
            container.addSubview(plusBtn)

            if isAddingToQueue {
                queueSearchBar.frame = CGRect(x: 12, y: 44, width: w - 24, height: 44)
                container.addSubview(queueSearchBar)
            }
        } else {
            let lbl = UILabel(frame: CGRect(x: 20, y: 12, width: w - 40, height: 22))
            lbl.text = "当前待播队列"
            lbl.font = UIFont.boldSystemFont(ofSize: 13)
            lbl.textColor = Theme.secondaryText
            container.addSubview(lbl)
        }
        return container
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isAddingToQueue && indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "qsearch", for: indexPath) as! QueueSearchResultCell
            let song = queueSearchResults[indexPath.row]
            cell.configure(song: song, showSeparator: indexPath.row < queueSearchResults.count - 1)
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
            // 默认添加到待播清单最上面（当前播放曲目之后）
            AudioEngine.shared.playNextInQueue(song)
            isAddingToQueue = false
            queueSearchBar.text = ""
            queueSearchBar.resignFirstResponder()
            queueSearchResults = []
            tableView.reloadData()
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

    // MARK: 长按待播清单歌曲拖拽调整顺序

    @objc private func handleQueueLongPress(_ gr: UILongPressGestureRecognizer) {
        let upNextSection = isAddingToQueue ? 1 : 0
        let loc = gr.location(in: tableView)

        switch gr.state {
        case .began:
            guard let ip = tableView.indexPathForRow(at: loc), ip.section == upNextSection,
                  let cell = tableView.cellForRow(at: ip) else { return }
            Haptic.light()
            draggingIndexPath = ip
            if let snap = cell.snapshotView(afterScreenUpdates: false) {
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
            }
        case .changed:
            guard let snap = dragSnapshot, let srcIP = draggingIndexPath else { return }
            snap.center = CGPoint(x: snap.center.x, y: loc.y)
            if let dstIP = tableView.indexPathForRow(at: loc),
               dstIP.section == upNextSection, dstIP != srcIP {
                AudioEngine.shared.moveUpNextItem(from: srcIP.row, to: dstIP.row)
                tableView.moveRow(at: srcIP, to: dstIP)
                draggingIndexPath = dstIP
            }
        default:
            if let ip = draggingIndexPath, let cell = tableView.cellForRow(at: ip) {
                cell.alpha = 1.0
            }
            dragSnapshot?.removeFromSuperview()
            dragSnapshot = nil
            draggingIndexPath = nil
        }
    }

    // MARK: 待播清单「+」搜索框（300ms 防抖检索服务端）

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        queueSearchWorkItem?.cancel()
        queueSearchTask?.cancel()
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            queueSearchResults = []
            tableView.reloadData()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queueSearchTask = SubsonicAPI.shared.search(query: q, artistCount: 0, albumCount: 0, songCount: 20) { [weak self] result in
                guard let self = self else { return }
                if case .success(let r) = result {
                    self.queueSearchResults = r.songs
                    self.tableView.reloadData()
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
        if touch.view is UISlider { return false }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: view)
        // 只响应向下拉，且当表在顶部（或直接按住顶部 grabber）时才触发下拉关闭
        guard v.y > 0, abs(v.y) > abs(v.x) else { return false }
        let loc = pan.location(in: view)
        if loc.y <= grabberView.frame.maxY + 12 { return true }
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

        titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        titleLabel.textColor = Theme.primaryText
        titleLabel.backgroundColor = .white
        titleLabel.isOpaque = true
        titleLabel.lineBreakMode = .byTruncatingTail

        artistLabel.font = UIFont.systemFont(ofSize: 12)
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
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 88, radius: 0, serverSize: 150)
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

        badgeLabel.text = "+ 置顶"
        badgeLabel.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = Theme.accent
        badgeLabel.textAlignment = .center
        badgeLabel.backgroundColor = Theme.accent.withAlphaComponent(0.10)
        badgeLabel.layer.cornerRadius = 11
        badgeLabel.layer.masksToBounds = true

        contentView.addSubview(coverView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)
        contentView.addSubview(badgeLabel)
        contentView.addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(song: Song, showSeparator: Bool) {
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 88, radius: 0, serverSize: 150)
        titleLabel.text = song.title
        artistLabel.text = [song.artist, song.album].compactMap { $0 }.joined(separator: " · ")
        bottomLine.isHidden = !showSeparator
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

// MARK: - 截图 2 样式「更多」动作卡片（顶部歌曲信息 + 红色动作列表 + 红心/斜杠心双键 + 独立取消）

private final class MoreActionSheetController: UIViewController {
    var onShare: ((Song) -> Void)?
    var onAddToPlaylist: ((Song) -> Void)?

    private let song: Song
    private let dimView = UIView()
    private let cardView = UIView()
    private let cancelButton = UIButton(type: .custom)

    private let coverView = CoverImageView()
    private let songTitleLabel = UILabel()
    private let songArtistLabel = UILabel()
    private let songAlbumLabel = UILabel()
    private let chevronView = UIImageView()

    private var actionRows: [UIControl] = []
    private let heartTopLine = Theme.makeHairlineView()
    private let likeButton = UIButton(type: .custom)
    private let dislikeButton = UIButton(type: .custom)
    private let splitLine = Theme.makeHairlineView()

    init(song: Song) {
        self.song = song
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        dimView.backgroundColor = UIColor(white: 0, alpha: 0.36)
        dimView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dismissSelf)))
        view.addSubview(dimView)

        cardView.backgroundColor = UIColor(red: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0, alpha: 0.98)
        cardView.layer.cornerRadius = 14
        cardView.layer.masksToBounds = true
        view.addSubview(cardView)

        // 头部歌曲信息
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 120, radius: 6, serverSize: 150)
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

        for v in [coverView, songTitleLabel, songArtistLabel, songAlbumLabel, chevronView] {
            cardView.addSubview(v)
        }

        // 操作列表（与截图 2 一致：左红字 + 右红图标）
        let items: [(String, IconFactory.Kind, Selector)] = [
            ("下一首播放", .playNext, #selector(playNextTapped)),
            ("添加到歌单...", .addPlaylist, #selector(addToPlaylistTapped)),
            ("分享歌曲...", .share, #selector(shareTapped))
        ]
        for (title, icon, sel) in items {
            let row = makeActionRow(title: title, icon: icon, action: sel)
            actionRows.append(row)
            cardView.addSubview(row)
        }

        // 底部双列：喜欢 / 不喜欢（对应 Navidrome /rest/star & /rest/unstar）
        likeButton.setImage(IconFactory.image(.heart, size: 24), for: .normal)
        likeButton.tintColor = Theme.accent
        likeButton.addTarget(self, action: #selector(likeTapped), for: .touchUpInside)

        dislikeButton.setImage(IconFactory.image(.heartSlash, size: 24), for: .normal)
        dislikeButton.tintColor = Theme.accent
        dislikeButton.addTarget(self, action: #selector(dislikeTapped), for: .touchUpInside)

        cardView.addSubview(heartTopLine)
        cardView.addSubview(likeButton)
        cardView.addSubview(dislikeButton)
        cardView.addSubview(splitLine)

        // 底部独立圆角「取消」按钮
        cancelButton.backgroundColor = .white
        cancelButton.layer.cornerRadius = 14
        cancelButton.setTitle("取消", for: .normal)
        cancelButton.setTitleColor(Theme.accent, for: .normal)
        cancelButton.titleLabel?.font = UIFont.systemFont(ofSize: 18, weight: .semibold)
        cancelButton.addTarget(self, action: #selector(dismissSelf), for: .touchUpInside)
        view.addSubview(cancelButton)
    }

    private func makeActionRow(title: String, icon: IconFactory.Kind, action: Selector) -> UIControl {
        let row = UIControl()
        row.backgroundColor = .clear
        row.addTarget(self, action: action, for: .touchUpInside)

        let topLine = Theme.makeHairlineView()
        topLine.tag = 100
        let lbl = UILabel()
        lbl.text = title
        lbl.font = UIFont.systemFont(ofSize: 17)
        lbl.textColor = Theme.accent
        lbl.tag = 101
        lbl.isUserInteractionEnabled = false

        let iv = UIImageView(image: IconFactory.image(icon, size: 22))
        iv.tintColor = Theme.accent
        iv.contentMode = .scaleAspectFit
        iv.tag = 102
        iv.isUserInteractionEnabled = false

        row.addSubview(topLine)
        row.addSubview(lbl)
        row.addSubview(iv)
        return row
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
        let rowH: CGFloat = 54
        let heartH: CGFloat = 54
        let cardH = headerH + CGFloat(actionRows.count) * rowH + heartH

        let cancelY = h - bottomSafe - 10 - cancelH
        cancelButton.frame = CGRect(x: cardX, y: cancelY, width: cardW, height: cancelH)
        cardView.frame = CGRect(x: cardX, y: cancelY - 8 - cardH, width: cardW, height: cardH)

        coverView.frame = CGRect(x: 14, y: 14, width: 58, height: 58)
        chevronView.frame = CGRect(x: cardW - 26, y: 36, width: 12, height: 14)
        let tx: CGFloat = 84
        let tw = max(0, chevronView.frame.minX - 8 - tx)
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

        heartTopLine.frame = CGRect(x: 0, y: y, width: cardW, height: Theme.hairline)

        likeButton.frame = CGRect(x: 0, y: y, width: cardW / 2, height: heartH)
        dislikeButton.frame = CGRect(x: cardW / 2, y: y, width: cardW / 2, height: heartH)
        splitLine.frame = CGRect(x: cardW / 2, y: y, width: Theme.hairline, height: heartH)
    }

    @objc private func dismissSelf() { dismiss(animated: true, completion: nil) }

    @objc private func playNextTapped() {
        AudioEngine.shared.playNextInQueue(song)
        dismiss(animated: true, completion: nil)
    }

    @objc private func addToPlaylistTapped() {
        let cb = onAddToPlaylist
        let s = song
        dismiss(animated: true) { cb?(s) }
    }

    @objc private func shareTapped() {
        let cb = onShare
        let s = song
        dismiss(animated: true) { cb?(s) }
    }

    @objc private func likeTapped() {
        Haptic.light()
        SubsonicAPI.shared.star(songID: song.id, starred: true) { _ in }
        dismiss(animated: true, completion: nil)
    }

    @objc private func dislikeTapped() {
        Haptic.light()
        SubsonicAPI.shared.star(songID: song.id, starred: false) { _ in }
        dismiss(animated: true, completion: nil)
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
