import UIKit
import AVKit
import MediaPlayer

// MARK: - iPad 竖屏音响底座播放页（接近全屏，控制区在封面 / 歌词 / 清单三种模式下保持不动）

final class DockPlayerController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate, UIGestureRecognizerDelegate {
    private enum Mode { case cover, lyrics, queue }

    private let card = UIView()
    private let closeButton = UIButton(type: .custom)
    private let nowLabel = UILabel()
    private let moreButton = UIButton(type: .custom)

    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let favoriteButton = UIButton(type: .custom)

    private let lyricsView = DynamicLyricsView()
    private let queueTable = UITableView(frame: .zero, style: .plain)
    private let queueHeader = UIView()
    private let queueTitle = UILabel()
    private let queueCount = UILabel()
    private let queueClear = UIButton(type: .system)
    private let queuePlus = UIButton(type: .custom)
    private let queueSearch = UISearchBar()
    private var draggingIndexPath: IndexPath?
    private var dragSourceIndexPath: IndexPath?
    private var dragSnapshot: UIView?
    private lazy var handleDrag = UIPanGestureRecognizer(target: self, action: #selector(handleQueueDrag(_:)))

    private let slider = ScrubSlider()
    private let elapsedLabel = UILabel()
    private let remainLabel = UILabel()
    private let bufferingSpinner = UIActivityIndicatorView(style: .gray)
    private let shuffleButton = UIButton(type: .custom)
    private let prevButton = UIButton(type: .custom)
    private let playButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)
    private let repeatButton = UIButton(type: .custom)
    private let volLow = UIImageView()
    private let volHigh = UIImageView()
    private let volumeView = MPVolumeView()
    private let lyricsButton = UIButton(type: .custom)
    private let queueButton = UIButton(type: .custom)
    private let routePicker = AirPlayRouteButton(iconSize: 28)

    private var mode: Mode = .cover
    private var isScrubbing = false
    private var lastSongID: String?
    private var lastCoverSide: CGFloat = 0
    private var adding = false
    private var searchResults: [Song] = []
    private var addedIDs: [String] = []
    private var searchWork: DispatchWorkItem?
    private var searchTask: URLSessionDataTask?
    private var previousIdleTimer = false

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1)

        card.backgroundColor = Theme.background
        card.layer.cornerRadius = 20
        card.clipsToBounds = true
        view.addSubview(card)

        closeButton.setImage(IconFactory.image(.chevronDown, size: 28), for: .normal)
        closeButton.tintColor = Theme.iconSecondary
        closeButton.accessibilityLabel = "收起播放页"
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        nowLabel.text = "正在播放"
        nowLabel.font = UIFont.systemFont(ofSize: 17, weight: .semibold)
        nowLabel.textColor = Theme.secondaryText
        nowLabel.textAlignment = .center

        moreButton.setImage(IconFactory.image(.moreDots, size: 28), for: .normal)
        moreButton.tintColor = Theme.iconSecondary
        moreButton.backgroundColor = .clear
        moreButton.layer.cornerRadius = 0
        moreButton.accessibilityLabel = "更多操作"
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)

        titleLabel.font = UIFont.boldSystemFont(ofSize: 34)
        titleLabel.textColor = Theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = UIFont.systemFont(ofSize: 22)
        subtitleLabel.textColor = Theme.secondaryText
        subtitleLabel.lineBreakMode = .byTruncatingTail

        favoriteButton.backgroundColor = Theme.buttonBackground
        favoriteButton.layer.cornerRadius = 28
        favoriteButton.addTarget(self, action: #selector(favoriteTapped), for: .touchUpInside)

        lyricsView.lineSize = 30
        lyricsView.activeSize = 44
        lyricsView.centered = true
        lyricsView.lineGap = 28
        lyricsView.onSeek = { AudioEngine.shared.seek(to: $0) }
        lyricsView.isHidden = true

        queueTable.dataSource = self
        queueTable.delegate = self
        queueTable.rowHeight = 80
        queueTable.estimatedRowHeight = 0
        queueTable.estimatedSectionHeaderHeight = 0
        queueTable.estimatedSectionFooterHeight = 0
        queueTable.separatorStyle = .none
        queueTable.keyboardDismissMode = .onDrag
        queueTable.isHidden = true
        queueTable.allowsSelectionDuringEditing = true
        queueTable.register(DockQueueCell.self, forCellReuseIdentifier: "dock")
        handleDrag.delegate = self
        queueTable.addGestureRecognizer(handleDrag)

        queueTitle.text = "接下来播放"
        queueTitle.font = UIFont.boldSystemFont(ofSize: 20)
        queueCount.font = UIFont.systemFont(ofSize: 16)
        queueCount.textColor = Theme.secondaryText
        queueClear.setTitle("清空", for: .normal)
        queueClear.setTitleColor(Theme.accent, for: .normal)
        queueClear.titleLabel?.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        queueClear.addTarget(self, action: #selector(clearQueueTapped), for: .touchUpInside)
        queuePlus.backgroundColor = Theme.buttonBackground
        queuePlus.layer.cornerRadius = 20
        queuePlus.tintColor = Theme.accent
        queuePlus.setImage(IconFactory.image(.plus, size: 20), for: .normal)
        queuePlus.accessibilityLabel = "添加歌曲到待播清单"
        queuePlus.addTarget(self, action: #selector(toggleAdd), for: .touchUpInside)
        queueSearch.delegate = self
        queueSearch.placeholder = "搜索歌曲，可连续添加多首"
        queueSearch.searchBarStyle = .minimal
        queueSearch.tintColor = Theme.accent
        queueSearch.returnKeyType = .search
        queueSearch.isHidden = true
        queueHeader.addSubview(queueTitle)
        queueHeader.addSubview(queueCount)
        queueHeader.addSubview(queueClear)
        queueHeader.addSubview(queuePlus)
        queueHeader.addSubview(queueSearch)

        slider.setMinimumTrackImage(makeTrackImage(color: Theme.accent, height: 6), for: .normal)
        slider.setMaximumTrackImage(makeTrackImage(color: Theme.track, height: 6), for: .normal)
        slider.addTarget(self, action: #selector(scrubBegan), for: .touchDown)
        slider.addTarget(self, action: #selector(scrubMoved), for: .valueChanged)
        slider.addTarget(self, action: #selector(scrubEnded), for: [.touchUpInside, .touchUpOutside])
        slider.addTarget(self, action: #selector(scrubCancelled), for: .touchCancel)
        elapsedLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .regular)
        remainLabel.font = elapsedLabel.font
        elapsedLabel.textColor = Theme.secondaryText
        remainLabel.textColor = Theme.secondaryText
        remainLabel.textAlignment = .right
        bufferingSpinner.hidesWhenStopped = true

        configureIcon(shuffleButton, .shuffle, 28, #selector(shuffleTapped), "随机播放")
        configureIcon(prevButton, .prevDouble, 36, #selector(prevTapped), "上一首")
        configureIcon(nextButton, .nextDouble, 36, #selector(nextTapped), "下一首")
        configureIcon(repeatButton, .repeatAll, 28, #selector(repeatTapped), "循环播放")
        playButton.backgroundColor = Theme.primaryText
        playButton.layer.cornerRadius = 48
        playButton.tintColor = .white
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)

        volLow.image = IconFactory.image(.volLow, size: 24)
        volHigh.image = IconFactory.image(.volHigh, size: 24)
        volLow.tintColor = Theme.iconSecondary
        volHigh.tintColor = Theme.iconSecondary
        volumeView.showsRouteButton = false
        volumeView.tintColor = Theme.secondaryText
        volumeView.setMinimumVolumeSliderImage(makeTrackImage(color: Theme.secondaryText, height: 6), for: .normal)
        volumeView.setMaximumVolumeSliderImage(makeTrackImage(color: Theme.track, height: 6), for: .normal)

        configureIcon(lyricsButton, .lyrics, 28, #selector(lyricsTapped), "歌词")
        configureIcon(queueButton, .queue, 28, #selector(queueTapped), "待播清单")
        lyricsButton.tintColor = Theme.iconSecondary
        queueButton.tintColor = Theme.iconSecondary
        routePicker.updateRouteAppearance()

        for v in [closeButton, nowLabel, moreButton, coverView, titleLabel, subtitleLabel, favoriteButton,
                  lyricsView, queueTable, queueHeader, slider, elapsedLabel, remainLabel, bufferingSpinner,
                  shuffleButton, prevButton, playButton, nextButton, repeatButton,
                  volLow, volumeView, volHigh, lyricsButton, routePicker, queueButton] as [UIView] {
            card.addSubview(v)
        }

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refresh), name: .mmPlaybackChanged, object: nil)
        nc.addObserver(self, selector: #selector(tick), name: .mmProgressTick, object: nil)
        nc.addObserver(self, selector: #selector(refreshFavorite), name: .mmFavoritesChanged, object: nil)
        nc.addObserver(self, selector: #selector(keyboardChanged(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        if !FavoritesStore.shared.isLoaded { FavoritesStore.shared.refresh() }
        refresh()
    }

    @objc private func keyboardChanged(_ note: Notification) {
        guard let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let local = view.convert(end, from: nil)
        let tableBottomInView = card.convert(CGPoint(x: 0, y: queueTable.frame.maxY), to: view).y
        let overlap = max(0, tableBottomInView - local.minY)
        queueTable.contentInset.bottom = overlap
        queueTable.scrollIndicatorInsets.bottom = overlap
    }

    private func makeTrackImage(color: UIColor, height: CGFloat) -> UIImage {
        let size = CGSize(width: height + 2, height: height)
        UIGraphicsBeginImageContextWithOptions(size, false, 0)
        color.setFill()
        UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: height / 2).fill()
        let img = UIGraphicsGetImageFromCurrentImageContext() ?? UIImage()
        UIGraphicsEndImageContext()
        let cap = height / 2
        return img.resizableImage(withCapInsets: UIEdgeInsets(top: 0, left: cap, bottom: 0, right: cap))
    }

    deinit {
        searchWork?.cancel()
        searchTask?.cancel()
        lyricsView.cancelLoading()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        AudioEngine.shared.setProgressFrequency(mode == .lyrics ? .lyrics : .sheet)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        AudioEngine.shared.setProgressFrequency(.normal)
        if isBeingDismissed {
            coverView.cancelLoad()
            coverView.image = nil
            lyricsView.cancelLoading()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let b = view.bounds
        let top = view.safeAreaInsets.top + 4
        let bottom = max(12, view.safeAreaInsets.bottom)
        card.frame = CGRect(x: 12, y: top, width: b.width - 24, height: b.height - top - bottom)
        let w = card.bounds.width
        let h = card.bounds.height
        let inset: CGFloat = 36

        closeButton.frame = CGRect(x: inset - 14, y: 8, width: 56, height: 56)
        moreButton.frame = CGRect(x: w - inset - 42, y: 8, width: 56, height: 56)
        nowLabel.frame = CGRect(x: 84, y: 8, width: w - 168, height: 56)

        let utilY = h - 20 - 48
        let volY = utilY - 16 - 28
        let transY = volY - 16 - 96
        let timeY = transY - 8 - 22
        let sliderY = timeY - 24

        let slot = (w - inset * 2) / 3
        lyricsButton.frame = CGRect(x: inset, y: utilY, width: slot, height: 48)
        routePicker.frame = CGRect(x: inset + slot, y: utilY, width: slot, height: 48)
        queueButton.frame = CGRect(x: inset + slot * 2, y: utilY, width: slot, height: 48)

        volLow.frame = CGRect(x: inset, y: volY + 2, width: 24, height: 24)
        volHigh.frame = CGRect(x: w - inset - 24, y: volY + 2, width: 24, height: 24)
        volumeView.frame = CGRect(x: inset + 36, y: volY, width: max(0, w - inset * 2 - 72), height: 28)

        let mid = w / 2
        playButton.frame = CGRect(x: mid - 48, y: transY, width: 96, height: 96)
        prevButton.frame = CGRect(x: mid - 48 - 24 - 80, y: transY + 8, width: 80, height: 80)
        nextButton.frame = CGRect(x: mid + 48 + 24, y: transY + 8, width: 80, height: 80)
        shuffleButton.frame = CGRect(x: inset, y: transY + 20, width: 56, height: 56)
        repeatButton.frame = CGRect(x: w - inset - 56, y: transY + 20, width: 56, height: 56)

        slider.frame = CGRect(x: inset, y: sliderY, width: w - inset * 2, height: 24)
        elapsedLabel.frame = CGRect(x: inset, y: timeY, width: 120, height: 22)
        remainLabel.frame = CGRect(x: w - inset - 120, y: timeY, width: 120, height: 22)
        bufferingSpinner.center = CGPoint(x: w / 2, y: timeY + 11)

        let contentTop: CGFloat = 72
        let contentBottom = sliderY - 16
        if mode == .cover {
            let metaH: CGFloat = 72
            let side = min(w - inset * 2, max(180, contentBottom - contentTop - metaH - 20))
            coverView.frame = CGRect(x: (w - side) / 2, y: contentTop, width: side, height: side)
            coverView.layer.cornerRadius = 16
            let metaY = coverView.frame.maxY + 16
            favoriteButton.frame = CGRect(x: w - inset - 56, y: metaY + 4, width: 56, height: 56)
            titleLabel.font = UIFont.boldSystemFont(ofSize: 34)
            subtitleLabel.font = UIFont.systemFont(ofSize: 22)
            titleLabel.frame = CGRect(x: inset, y: metaY, width: favoriteButton.frame.minX - inset - 16, height: 42)
            subtitleLabel.frame = CGRect(x: inset, y: metaY + 44, width: titleLabel.frame.width, height: 28)
            loadCover(side: side, radius: 16)
        } else {
            coverView.frame = CGRect(x: inset, y: contentTop, width: 72, height: 72)
            coverView.layer.cornerRadius = 8
            favoriteButton.frame = CGRect(x: w - inset - 56, y: contentTop + 8, width: 56, height: 56)
            titleLabel.font = UIFont.boldSystemFont(ofSize: 24)
            subtitleLabel.font = UIFont.systemFont(ofSize: 17)
            let textX = coverView.frame.maxX + 16
            titleLabel.frame = CGRect(x: textX, y: contentTop + 6, width: favoriteButton.frame.minX - textX - 12, height: 34)
            subtitleLabel.frame = CGRect(x: textX, y: contentTop + 42, width: titleLabel.frame.width, height: 24)
            loadCover(side: 72, radius: 8)
            let bodyY = contentTop + 88
            let bodyH = max(0, contentBottom - bodyY)
            lyricsView.frame = CGRect(x: inset, y: bodyY, width: w - inset * 2, height: bodyH)
            queueHeader.frame = CGRect(x: 0, y: bodyY, width: w, height: adding ? 108 : 48)
            let titleFitW = ceil(queueTitle.sizeThatFits(CGSize(width: 200, height: 28)).width)
            queueTitle.frame = CGRect(x: inset, y: 8, width: titleFitW, height: 28)
            queueCount.frame = CGRect(x: inset + titleFitW + 10, y: 12, width: 96, height: 22)
            queuePlus.frame = CGRect(x: w - inset - 40, y: 4, width: 40, height: 40)
            queueClear.frame = CGRect(x: queuePlus.frame.minX - 12 - 52, y: 4, width: 52, height: 40)
            queueSearch.frame = CGRect(x: inset - 8, y: 52, width: w - inset * 2 + 16, height: 48)
            queueTable.frame = CGRect(x: 0, y: queueHeader.frame.maxY, width: w, height: max(0, contentBottom - queueHeader.frame.maxY))
        }

        coverView.isHidden = false
        lyricsView.isHidden = mode != .lyrics
        queueTable.isHidden = mode != .queue
        queueHeader.isHidden = mode != .queue
    }

    private func configureIcon(_ button: UIButton, _ kind: IconFactory.Kind, _ size: CGFloat, _ action: Selector, _ label: String) {
        button.setImage(IconFactory.image(kind, size: size), for: .normal)
        button.tintColor = Theme.primaryText
        button.accessibilityLabel = label
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func loadCover(side: CGFloat, radius: CGFloat) {
        guard abs(side - lastCoverSide) > 1 || AudioEngine.shared.currentSong?.id != lastSongID else { return }
        lastCoverSide = side
        let song = AudioEngine.shared.currentSong
        lastSongID = song?.id
        let pixels = min(1024, max(160, Int(side * UIScreen.main.scale)))
        coverView.setCover(coverArtID: song?.coverArt, pixelSize: pixels, radius: radius, serverSize: pixels)
    }

    @objc private func refresh() {
        let engine = AudioEngine.shared
        let song = engine.currentSong
        titleLabel.text = song?.title ?? "未在播放"
        subtitleLabel.text = [song?.artist, song?.album].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        playButton.setImage(IconFactory.image(engine.isPlaying ? .pause : .play, size: 40), for: .normal)
        playButton.accessibilityLabel = engine.isPlaying ? "暂停" : "播放"
        shuffleButton.tintColor = engine.isShuffle ? Theme.accent : Theme.iconSecondary
        shuffleButton.backgroundColor = engine.isShuffle ? Theme.accentSoft : Theme.buttonBackground
        shuffleButton.layer.cornerRadius = 28
        shuffleButton.accessibilityValue = engine.isShuffle ? "开" : "关"
        repeatButton.tintColor = engine.repeatMode == .off ? Theme.iconSecondary : Theme.accent
        repeatButton.backgroundColor = engine.repeatMode == .off ? Theme.buttonBackground : Theme.accentSoft
        repeatButton.layer.cornerRadius = 28
        repeatButton.setImage(IconFactory.image(engine.repeatMode == .one ? .repeatOne : .repeatAll, size: 28), for: .normal)
        switch engine.repeatMode {
        case .off: repeatButton.accessibilityValue = "关闭"
        case .all: repeatButton.accessibilityValue = "列表循环"
        case .one: repeatButton.accessibilityValue = "单曲循环"
        }
        if engine.isBuffering {
            if !bufferingSpinner.isAnimating { bufferingSpinner.startAnimating() }
        } else {
            bufferingSpinner.stopAnimating()
        }
        refreshFavorite()
        if song?.id != lastSongID {
            lastCoverSide = 0
            addedIDs = []
        }
        if mode == .lyrics { lyricsView.loadIfNeeded(for: song) }
        queueCount.text = "\(engine.upNextSongs.count) 首"
        queueClear.isHidden = engine.upNextSongs.isEmpty
        queueTable.reloadData()
        tick()
        view.setNeedsLayout()
    }

    @objc private func refreshFavorite() {
        let on = AudioEngine.shared.currentSong.map { FavoritesStore.shared.contains($0.id) } ?? false
        favoriteButton.setImage(IconFactory.image(on ? .heart : .heartOutline, size: 30), for: .normal)
        favoriteButton.tintColor = on ? Theme.accent : Theme.iconSecondary
        favoriteButton.accessibilityLabel = on ? "取消喜欢" : "喜欢"
    }

    @objc private func tick() {
        guard !isScrubbing else { return }
        let dur = AudioEngine.shared.duration
        let cur = AudioEngine.shared.currentTime
        slider.maximumValue = Float(max(dur, 1))
        slider.value = Float(min(cur, max(dur, 1)))
        elapsedLabel.text = mmFormatTime(cur)
        remainLabel.text = "-" + mmFormatTime(max(0, dur - cur))
        if mode == .lyrics { lyricsView.sync(to: cur, animated: true) }
    }

    private func setMode(_ next: Mode) {
        mode = next
        lyricsButton.tintColor = next == .lyrics ? Theme.accent : Theme.iconSecondary
        lyricsButton.accessibilityTraits = next == .lyrics ? [.button, .selected] : .button
        queueButton.tintColor = next == .queue ? Theme.accent : Theme.iconSecondary
        queueButton.accessibilityTraits = next == .queue ? [.button, .selected] : .button
        AudioEngine.shared.setProgressFrequency(next == .lyrics ? .lyrics : .sheet)
        if next == .lyrics {
            lyricsView.loadIfNeeded(for: AudioEngine.shared.currentSong)
            lyricsView.sync(to: AudioEngine.shared.currentTime, animated: false)
        }
        if next != .queue {
            adding = false
            queueSearch.isHidden = true
            updateQueuePlusButton()
        }
        view.setNeedsLayout()
    }

    @objc private func closeTapped() { dismiss(animated: true, completion: nil) }
    @objc private func moreTapped() {
        guard let song = AudioEngine.shared.currentSong else { return }
        SongActions.presentMenu(for: song, fromPlayer: true, showAlbumLink: true)
    }
    @objc private func favoriteTapped() {
        guard let song = AudioEngine.shared.currentSong else { return }
        Haptic.light()
        SongActions.toggleFavorite(song)
    }
    @objc private func playTapped() { Haptic.light(); AudioEngine.shared.togglePlayPause() }
    @objc private func nextTapped() { Haptic.light(); AudioEngine.shared.next(userInitiated: true) }
    @objc private func prevTapped() { Haptic.light(); AudioEngine.shared.previous() }
    @objc private func shuffleTapped() { Haptic.light(); AudioEngine.shared.toggleShuffle() }
    @objc private func repeatTapped() { Haptic.light(); AudioEngine.shared.cycleRepeatMode() }
    @objc private func lyricsTapped() { setMode(mode == .lyrics ? .cover : .lyrics) }
    @objc private func queueTapped() { setMode(mode == .queue ? .cover : .queue) }

    @objc private func scrubBegan() { isScrubbing = true }
    @objc private func scrubMoved() {
        let val = TimeInterval(slider.value)
        let dur = AudioEngine.shared.duration
        elapsedLabel.text = mmFormatTime(val)
        remainLabel.text = "-" + mmFormatTime(max(0, dur - val))
        if !isScrubbing && UIAccessibility.isVoiceOverRunning { AudioEngine.shared.seek(to: val) }
    }
    @objc private func scrubEnded() {
        guard isScrubbing else { return }
        isScrubbing = false
        AudioEngine.shared.seek(to: TimeInterval(slider.value))
        tick()
    }
    @objc private func scrubCancelled() {
        isScrubbing = false
        tick()
    }

    private func updateQueuePlusButton() {
        queuePlus.accessibilityLabel = adding ? "关闭添加" : "添加歌曲到待播清单"
        queuePlus.setImage(IconFactory.image(adding ? .close : .plus, size: 18), for: .normal)
    }

    @objc private func toggleAdd() {
        adding.toggle()
        queueSearch.isHidden = !adding
        updateQueuePlusButton()
        if adding {
            queueSearch.becomeFirstResponder()
        } else {
            searchWork?.cancel()
            searchTask?.cancel()
            queueSearch.text = ""
            queueSearch.resignFirstResponder()
            searchResults = []
            addedIDs = []
        }
        queueTable.reloadData()
        view.setNeedsLayout()
    }

    func numberOfSections(in tableView: UITableView) -> Int { return adding ? 2 : 1 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if adding && section == 0 { return searchResults.count }
        return AudioEngine.shared.upNextSongs.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "dock", for: indexPath) as! DockQueueCell
        if adding && indexPath.section == 0 {
            let song = searchResults[indexPath.row]
            cell.configure(song: song, showsHandle: false, note: addedIDs.contains(song.id) ? "已添加" : "添加")
        } else {
            cell.configure(song: AudioEngine.shared.upNextSongs[indexPath.row], showsHandle: true, note: nil)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if adding && indexPath.section == 0 {
            let song = searchResults[indexPath.row]
            guard !addedIDs.contains(song.id) else { Toast.show("这首歌刚刚已添加"); return }
            AudioEngine.shared.insertUpNext(song, at: addedIDs.count)
            addedIDs.append(song.id)
            Toast.show("已加入待播清单")
            queueTable.reloadData()
            return
        }
        AudioEngine.shared.playUpNextItem(at: indexPath.row)
    }

    @objc private func clearQueueTapped() {
        Haptic.light()
        AudioEngine.shared.clearUpNext()
        Toast.show("已清空待播清单")
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === handleDrag, mode == .queue else { return false }
        let p = touch.location(in: queueTable)
        guard p.x >= queueTable.bounds.width - 76,
              let ip = queueTable.indexPathForRow(at: p),
              ip.section == (adding ? 1 : 0) else { return false }
        return true
    }

    @objc private func handleQueueDrag(_ pan: UIPanGestureRecognizer) {
        let loc = pan.location(in: queueTable)
        switch pan.state {
        case .began:
            guard let ip = queueTable.indexPathForRow(at: loc),
                  ip.section == (adding ? 1 : 0),
                  let cell = queueTable.cellForRow(at: ip) else { return }
            Haptic.light()
            draggingIndexPath = ip
            dragSourceIndexPath = ip
            let snap = cell.snapshotView(afterScreenUpdates: false) ?? UIView(frame: cell.frame)
            snap.frame = cell.frame
            snap.alpha = 0.92
            queueTable.addSubview(snap)
            dragSnapshot = snap
            cell.alpha = 0
        case .changed:
            guard let snap = dragSnapshot, let current = draggingIndexPath else { return }
            snap.center.y = loc.y
            let clampedY = max(4, min(queueTable.contentSize.height - 4, loc.y))
            if let dst = queueTable.indexPathForRow(at: CGPoint(x: queueTable.bounds.midX, y: clampedY)),
               dst.section == current.section, dst != current {
                queueTable.moveRow(at: current, to: dst)
                draggingIndexPath = dst
            }
        case .ended, .cancelled, .failed:
            guard let dst = draggingIndexPath, let src = dragSourceIndexPath else { return }
            draggingIndexPath = nil
            dragSourceIndexPath = nil
            dragSnapshot?.removeFromSuperview()
            dragSnapshot = nil
            for c in queueTable.visibleCells { c.alpha = 1 }
            if pan.state == .ended && src != dst {
                AudioEngine.shared.moveUpNextItem(from: src.row, to: dst.row)
            } else {
                queueTable.reloadData()
            }
        default:
            break
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        if adding && indexPath.section == 0 { return nil }
        let del = UIContextualAction(style: .destructive, title: "删除") { _, _, done in
            AudioEngine.shared.removeUpNextItem(at: indexPath.row)
            done(true)
        }
        del.backgroundColor = Theme.accent
        return UISwipeActionsConfiguration(actions: [del])
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchBar.resignFirstResponder()
    }

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        searchWork?.cancel()
        searchTask?.cancel()
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { searchResults = []; queueTable.reloadData(); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.queueSearch.mmIsComposing {
                self.searchWork = nil
                self.searchBar(self.queueSearch, textDidChange: self.queueSearch.text ?? "")
                return
            }
            self.searchTask = SubsonicAPI.shared.search(query: q, artistCount: 0, albumCount: 0, songCount: 20) { [weak self] result in
                guard let self = self, self.adding else { return }
                if case .success(let r) = result {
                    self.searchResults = r.songs
                    self.queueTable.reloadData()
                } else {
                    Toast.show("搜索失败")
                }
            }
        }
        searchWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}

private final class DockQueueCell: UITableViewCell {
    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let handle = UIImageView()
    private let noteLabel = UILabel()
    private let line = Theme.makeHairlineView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        titleLabel.font = UIFont.systemFont(ofSize: 20)
        subtitleLabel.font = UIFont.systemFont(ofSize: 16)
        subtitleLabel.textColor = Theme.secondaryText
        handle.image = IconFactory.image(.dragHandle, size: 24)
        handle.tintColor = Theme.tertiaryText
        noteLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        noteLabel.textColor = Theme.accent
        noteLabel.textAlignment = .right
        contentView.addSubview(coverView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(subtitleLabel)
        contentView.addSubview(handle)
        contentView.addSubview(noteLabel)
        contentView.addSubview(line)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(song: Song, showsHandle: Bool, note: String?) {
        coverView.setCover(coverArtID: song.coverArt, pixelSize: 120, radius: 8, serverSize: 150)
        titleLabel.text = song.title
        subtitleLabel.text = [song.artist, song.album].compactMap { $0 }.joined(separator: " · ")
        handle.isHidden = !showsHandle
        noteLabel.isHidden = note == nil
        noteLabel.text = note
        showsReorderControl = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        coverView.frame = CGRect(x: 36, y: (h - 60) / 2, width: 60, height: 60)
        handle.frame = CGRect(x: w - 36 - 24, y: (h - 24) / 2, width: 24, height: 24)
        noteLabel.frame = CGRect(x: w - 36 - 72, y: 0, width: 72, height: h)
        let textX: CGFloat = 112
        let right = !noteLabel.isHidden ? (noteLabel.frame.minX - 8) : (handle.isHidden ? (w - 36) : (handle.frame.minX - 12))
        titleLabel.frame = CGRect(x: textX, y: 16, width: max(0, right - textX), height: 26)
        subtitleLabel.frame = CGRect(x: textX, y: 42, width: titleLabel.frame.width, height: 22)
        line.frame = CGRect(x: textX, y: h - Theme.hairline, width: max(0, w - textX - 36), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
    }
}
