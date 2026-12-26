import UIKit

// MARK: - 通用曲目页（专辑 / 艺人 / 歌单 / 随机推荐歌曲 共用，顶部提供“播放”与“随机播放”双按钮）

final class SongListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private enum Source {
        case album(Album)
        case playlist(Playlist)
        case artistSongs(Artist)
        case randomSongs
        case starredSongs
    }

    private let source: Source
    private var songs: [Song] = []
    private var headerCoverID: String?
    private var headerTitle: String = ""
    private var headerSubtitle: String = ""
    private var showsRowCovers: Bool = true

    private var tableView: UITableView!
    private let headerView = SongListHeaderView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .gray)
    private var didLoad = false
    private var requestTask: URLSessionDataTask?

    init(album: Album) {
        source = .album(album)
        headerTitle = album.name
        headerSubtitle = album.artist ?? "专辑"
        headerCoverID = album.coverArt
        songs = []
        showsRowCovers = false // 专辑内曲目显示序号，与原生《音乐》一致
        super.init(nibName: nil, bundle: nil)
        title = album.name
        navigationItem.largeTitleDisplayMode = .never
    }

    init(playlist: Playlist) {
        source = .playlist(playlist)
        headerTitle = playlist.name
        headerSubtitle = "云端歌单"
        headerCoverID = playlist.coverArt
        songs = []
        showsRowCovers = true
        super.init(nibName: nil, bundle: nil)
        title = playlist.name
        navigationItem.largeTitleDisplayMode = .never
    }

    convenience init(artist: Artist) {
        self.init(artistSource: artist)
    }

    private init(artistSource artist: Artist) {
        source = .artistSongs(artist)
        headerTitle = artist.name
        headerSubtitle = artist.albumCount.map { "\($0) 张专辑 · 相关曲目" } ?? "艺人曲目"
        headerCoverID = artist.coverArt
        showsRowCovers = true
        super.init(nibName: nil, bundle: nil)
        title = artist.name
        navigationItem.largeTitleDisplayMode = .never
    }

    /// 歌曲入口（规范 3.2：默认拉取 100 首随机曲目，严禁拉全库；支持“换一批”/下拉刷新并引导去搜索）
    init(randomSongsTitle: String = "歌曲") {
        source = .randomSongs
        headerTitle = randomSongsTitle
        headerSubtitle = "100 首随机推荐 · 可在搜索框检索全库"
        headerCoverID = nil
        showsRowCovers = true
        super.init(nibName: nil, bundle: nil)
        title = randomSongsTitle
        navigationItem.largeTitleDisplayMode = .never
    }

    /// 我喜欢（红心收藏列表：/rest/getStarred2）
    init(starredTitle: String = "我喜欢") {
        source = .starredSongs
        headerTitle = starredTitle
        headerSubtitle = "红心收藏曲目 · 与 Navidrome 云端同步"
        headerCoverID = nil
        showsRowCovers = true
        super.init(nibName: nil, bundle: nil)
        title = starredTitle
        navigationItem.largeTitleDisplayMode = .never
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        tableView = UITableView(frame: view.bounds, style: .plain)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 56 // 规范 2.3：固定行高，关闭动态估算
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.separatorStyle = .none
        tableView.keyboardDismissMode = .onDrag
        tableView.register(SongCell.self, forCellReuseIdentifier: "song")
        view.addSubview(tableView)

        if case .randomSongs = source {
            // 导航栏右侧“换一批”按钮（iPhone 搜索标签在 Tab 2，iPad 使用边栏顶部搜索框）
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "换一批", style: .plain,
                                                                target: self, action: #selector(loadData))
            tableView.tableFooterView = makeRandomSearchGuideFooter()
        } else {
            tableView.tableFooterView = UIView(frame: .zero)
        }

        headerView.configure(coverID: headerCoverID, title: headerTitle, subtitle: headerSubtitle)
        headerView.onPlay = { [weak self] in self?.playAll(shuffle: false) }
        headerView.onShuffle = { [weak self] in self?.playAll(shuffle: true) }
        updateHeaderFrame(force: true)
        tableView.tableHeaderView = headerView

        let refresh = UIRefreshControl()
        refresh.tintColor = Theme.accent
        refresh.addTarget(self, action: #selector(loadData), for: .valueChanged)
        tableView.refreshControl = refresh

        statusLabel.font = UIFont.systemFont(ofSize: 14)
        statusLabel.textColor = Theme.secondaryText
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isUserInteractionEnabled = true
        statusLabel.isHidden = true
        statusLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(loadData)))
        view.addSubview(statusLabel)

        spinner.hidesWhenStopped = true
        spinner.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY + 40)
        spinner.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        view.addSubview(spinner)

        NotificationCenter.default.addObserver(self, selector: #selector(playbackChanged),
                                               name: .mmPlaybackChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(serverConfigChanged),
                                               name: .mmServerConfigChanged, object: nil)
    }

    deinit {
        requestTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !didLoad { loadData() }
        playbackChanged()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateHeaderFrame(force: false)
        let w = view.bounds.width
        statusLabel.frame = CGRect(x: 24, y: 250, width: max(0, w - 48), height: 72)
    }

    /// 底部引导视图：提示用户使用搜索框检索全库（不拉取全库到本地）
    private func makeRandomSearchGuideFooter() -> UIView {
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: 375, height: 64))
        let label = UILabel(frame: CGRect(x: 16, y: 8, width: 343, height: 48))
        label.autoresizingMask = [.flexibleWidth]
        label.font = UIFont.systemFont(ofSize: 12)
        label.textColor = Theme.secondaryText
        label.textAlignment = .center
        label.numberOfLines = 2
        if UIDevice.current.userInterfaceIdiom == .pad {
            label.text = "仅随机展示 100 首曲目，避免全量拉取撑爆内存\n想听更多？请使用左侧顶部搜索框检索全库"
        } else {
            label.text = "仅随机展示 100 首曲目，避免全量拉取撑爆内存\n想听更多？请前往底部「搜索」标签输入关键词检索全库"
        }
        footer.addSubview(label)
        return footer
    }

    private func updateHeaderFrame(force: Bool) {
        let w = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        if force || headerView.frame.width != w {
            headerView.frame = CGRect(x: 0, y: 0, width: w, height: 218)
            headerView.setNeedsLayout()
            tableView.tableHeaderView = headerView
        }
        headerView.setButtonsEnabled(!songs.isEmpty)
    }

    @objc private func serverConfigChanged() {
        didLoad = false
        if viewIfLoaded?.window != nil { loadData() }
    }

    @objc private func loadData() {
        didLoad = true
        requestTask?.cancel()
        if !songs.isEmpty { updateHeaderFrame(force: false) }

        switch source {
        case .album(let album):
            startLoadingIfNeeded()
            requestTask = SubsonicAPI.shared.getAlbum(id: album.id) { [weak self] result in
                guard let self = self else { return }
                self.finishLoading(result.map { $0.songs })
            }
        case .playlist(let playlist):
            startLoadingIfNeeded()
            requestTask = SubsonicAPI.shared.getPlaylist(id: playlist.id) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let detail):
                    self.headerTitle = detail.playlist.name
                    self.headerView.configure(coverID: detail.playlist.coverArt ?? self.headerCoverID,
                                              title: self.headerTitle, subtitle: self.headerSubtitle)
                    self.finishLoading(.success(detail.songs))
                case .failure(let e):
                    self.finishLoading(.failure(e))
                }
            }
        case .artistSongs(let artist):
            startLoadingIfNeeded()
            requestTask = SubsonicAPI.shared.search(query: artist.name, artistCount: 0, albumCount: 0, songCount: 50) { [weak self] result in
                guard let self = self else { return }
                self.finishLoading(result.map { $0.songs })
            }
        case .randomSongs:
            startLoadingIfNeeded()
            // 规范 3.2：仅请求 /rest/getRandomSongs?size=100
            requestTask = SubsonicAPI.shared.getRandomSongs(size: 100) { [weak self] result in
                guard let self = self else { return }
                self.finishLoading(result)
            }
        case .starredSongs:
            startLoadingIfNeeded()
            requestTask = SubsonicAPI.shared.getStarredSongs { [weak self] result in
                guard let self = self else { return }
                self.finishLoading(result)
            }
        }
    }

    private func startLoadingIfNeeded() {
        if songs.isEmpty {
            spinner.startAnimating()
            statusLabel.isHidden = true
        }
    }

    private func finishLoading(_ result: Result<[Song], Error>) {
        tableView.refreshControl?.endRefreshing()
        spinner.stopAnimating()
        switch result {
        case .success(let list):
            songs = list
            statusLabel.text = list.isEmpty ? "暂无曲目" : nil
            statusLabel.isHidden = !list.isEmpty
        case .failure(let e):
            if songs.isEmpty {
                statusLabel.text = e.localizedDescription + "\n（点击重试）"
                statusLabel.isHidden = false
            }
        }
        updateHeaderFrame(force: false)
        if case .randomSongs = source, !songs.isEmpty {
            headerView.setCountText("共 \(songs.count) 首随机曲目 · 下拉可换一批")
        } else {
            headerView.setCountText("\(songs.count) 首歌曲")
        }
        tableView.reloadData()
    }

    private func playAll(shuffle: Bool) {
        guard !songs.isEmpty else { return }
        if shuffle {
            let start = Int(arc4random_uniform(UInt32(songs.count)))
            AudioEngine.shared.play(songs: songs, startIndex: start, shuffle: true)
        } else {
            AudioEngine.shared.play(songs: songs, startIndex: 0, shuffle: false)
        }
    }

    // MARK: UITableView

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return songs.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "song", for: indexPath) as! SongCell
        let song = songs[indexPath.row]
        cell.configure(song: song, index: indexPath.row, showsCover: showsRowCovers,
                       isCurrent: AudioEngine.shared.currentSong?.id == song.id,
                       showSeparator: indexPath.row < songs.count - 1)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard songs.indices.contains(indexPath.row) else { return }
        // 若已开启随机播放，点选曲目时保持随机模式并打乱后续曲目
        AudioEngine.shared.play(songs: songs, startIndex: indexPath.row, shuffle: AudioEngine.shared.isShuffle)
    }

    /// 左滑“下一首播放”（iOS 11+ UISwipeActionsConfiguration，iOS 12 原生支持）
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard songs.indices.contains(indexPath.row) else { return nil }
        let song = songs[indexPath.row]
        let action = UIContextualAction(style: .normal, title: "下一首播放") { _, _, done in
            AudioEngine.shared.playNextInQueue(song)
            done(true)
        }
        action.backgroundColor = Theme.accent
        return UISwipeActionsConfiguration(actions: [action])
    }

    @objc private func playbackChanged() {
        guard viewIfLoaded?.window != nil else { return }
        let currentID = AudioEngine.shared.currentSong?.id
        for cell in tableView.visibleCells {
            if let songCell = cell as? SongCell {
                songCell.updatePlayingHighlight(currentID != nil && currentID == songCell.representedSongId)
            }
        }
    }
}

// MARK: - 曲目行（固定 56pt，封面 44×44 或序号，全 frame 布局零离屏裁剪）

final class SongCell: UITableViewCell {
    /// 规范 3.4：记录当前绑定的歌曲 id，用于异步封面回调防串图校验
    private(set) var representedSongId: String?
    private let coverView = CoverImageView()
    private let numberLabel = UILabel()
    private let waveView = SoundWaveIndicatorView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let durationLabel = UILabel()
    private let bottomLine = Theme.makeHairlineView()
    private var showsCover = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .white
        contentView.backgroundColor = .white
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = UIColor(white: 0.96, alpha: 1.0)

        numberLabel.font = UIFont.systemFont(ofSize: 14)
        numberLabel.textColor = Theme.secondaryText
        numberLabel.textAlignment = .center

        titleLabel.font = UIFont.systemFont(ofSize: 15)
        titleLabel.lineBreakMode = .byTruncatingTail
        artistLabel.font = UIFont.systemFont(ofSize: 12)
        artistLabel.textColor = Theme.secondaryText
        artistLabel.lineBreakMode = .byTruncatingTail
        durationLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        durationLabel.textColor = Theme.secondaryText
        durationLabel.textAlignment = .right
        for label in [titleLabel, artistLabel, durationLabel] {
            label.backgroundColor = .white
            label.isOpaque = true
        }

        waveView.isHidden = true

        contentView.addSubview(coverView)
        contentView.addSubview(numberLabel)
        contentView.addSubview(waveView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)
        contentView.addSubview(durationLabel)
        contentView.addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(song: Song, index: Int, showsCover: Bool, isCurrent: Bool, showSeparator: Bool) {
        representedSongId = song.id
        self.showsCover = showsCover

        if showsCover {
            coverView.isHidden = false
            numberLabel.isHidden = true
            // 先设直角占位图再后台加载（CoverImageView 内部同样记录 representedID 并在赋值前校验）
            coverView.setCover(coverArtID: song.coverArt, pixelSize: 88, radius: 0, serverSize: 150)
        } else {
            coverView.cancelLoad()
            coverView.isHidden = true
            numberLabel.isHidden = false
            numberLabel.text = "\(index + 1)"
        }

        titleLabel.text = song.title
        artistLabel.text = song.artist ?? song.album ?? ""
        durationLabel.text = (song.duration ?? 0) > 0 ? mmFormatTime(Double(song.duration ?? 0)) : ""
        bottomLine.isHidden = !showSeparator
        updatePlayingHighlight(isCurrent)
        setNeedsLayout()
    }

    func updatePlayingHighlight(_ isCurrent: Bool) {
        titleLabel.textColor = isCurrent ? Theme.accent : Theme.primaryText
        numberLabel.textColor = isCurrent ? Theme.accent : Theme.secondaryText
        waveView.isHidden = !isCurrent
        if isCurrent {
            waveView.setAnimating(AudioEngine.shared.isPlaying)
        } else {
            waveView.setAnimating(false)
        }
        if !showsCover {
            numberLabel.isHidden = isCurrent
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = bounds.height
        coverView.frame = CGRect(x: 16, y: (h - 44) / 2, width: 44, height: 44)
        numberLabel.frame = CGRect(x: 16, y: 0, width: 44, height: h)

        let textX: CGFloat = showsCover ? 72 : 62
        let hasDuration = !(durationLabel.text?.isEmpty ?? true)
        let durationX = w - 16 - 50
        durationLabel.frame = CGRect(x: durationX, y: (h - 20) / 2, width: 50, height: 20)

        let waveReserved: CGFloat = (!waveView.isHidden && showsCover) ? 24 : 0
        if showsCover {
            let waveRight = hasDuration ? durationX - 6 : w - 16
            waveView.frame = CGRect(x: waveRight - 16, y: (h - 14) / 2, width: 16, height: 14)
        } else {
            waveView.frame = CGRect(x: 16 + (44 - 16) / 2, y: (h - 14) / 2, width: 16, height: 14)
        }

        let rightLimit = (hasDuration ? durationX - 8 : w - 16) - waveReserved
        let textW = max(0, rightLimit - textX)

        titleLabel.frame = CGRect(x: textX, y: (h - 40) / 2, width: textW, height: 22)
        artistLabel.frame = CGRect(x: textX, y: (h - 40) / 2 + 20, width: textW, height: 19)
        bottomLine.frame = CGRect(x: textX, y: h - Theme.hairline, width: max(0, w - textX), height: Theme.hairline)
    }

    private func updateLabelBackgrounds(highlighted: Bool, selected: Bool) {
        let active = highlighted || selected
        let color: UIColor = active ? .clear : .white
        for label in [titleLabel, artistLabel, durationLabel] {
            label.backgroundColor = color
            label.isOpaque = !active
        }
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        updateLabelBackgrounds(highlighted: highlighted, selected: isSelected)
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        updateLabelBackgrounds(highlighted: isHighlighted, selected: selected)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
        representedSongId = nil
    }
}

// MARK: - 曲目页顶部头部（封面 + 信息 + 并排播放/随机播放按钮）

final class SongListHeaderView: UIView {
    var onPlay: (() -> Void)?
    var onShuffle: (() -> Void)?

    private let coverView = CoverImageView()
    private let tileContainer = UIView()
    private let tileIcon = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let countLabel = UILabel()
    private let playButton = UIButton(type: .custom)
    private let shuffleButton = UIButton(type: .custom)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.background

        coverView.isHidden = true
        tileContainer.backgroundColor = Theme.buttonBackground
        tileContainer.layer.cornerRadius = 8
        tileContainer.layer.masksToBounds = false // 仅纯色圆角背景，GPU 零离屏
        tileIcon.image = IconFactory.image(.musicNote, size: 60)
        tileIcon.tintColor = Theme.accent
        tileIcon.contentMode = .scaleAspectFit
        tileContainer.addSubview(tileIcon)

        titleLabel.font = UIFont.boldSystemFont(ofSize: 17)
        titleLabel.textColor = Theme.primaryText
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = UIFont.systemFont(ofSize: 13)
        subtitleLabel.textColor = Theme.secondaryText
        subtitleLabel.lineBreakMode = .byTruncatingTail

        countLabel.font = UIFont.systemFont(ofSize: 12)
        countLabel.textColor = Theme.secondaryText

        styleActionButton(playButton, title: "播放", icon: .play)
        styleActionButton(shuffleButton, title: "随机播放", icon: .shuffle)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)

        addSubview(tileContainer)
        addSubview(coverView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(countLabel)
        addSubview(playButton)
        addSubview(shuffleButton)
    }

    convenience init() {
        self.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func styleActionButton(_ btn: UIButton, title: String, icon: IconFactory.Kind) {
        btn.backgroundColor = Theme.buttonBackground // #F2F2F7
        btn.layer.cornerRadius = 8
        btn.layer.masksToBounds = false
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(Theme.accent, for: .normal) // #FA2D48
        btn.setTitleColor(Theme.accent.withAlphaComponent(0.5), for: .disabled)
        btn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
        btn.tintColor = Theme.accent
        btn.setImage(IconFactory.image(icon, size: 15), for: .normal)
        btn.imageEdgeInsets = UIEdgeInsets(top: 0, left: -2, bottom: 0, right: 6)
    }

    func configure(coverID: String?, title: String, subtitle: String) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        if let cid = coverID, !cid.isEmpty {
            coverView.isHidden = false
            tileContainer.isHidden = true
            coverView.setCover(coverArtID: cid, pixelSize: 320, radius: 6, serverSize: 320)
        } else {
            coverView.cancelLoad()
            coverView.isHidden = true
            tileContainer.isHidden = false
        }
        setNeedsLayout()
    }

    func setCountText(_ text: String) {
        countLabel.text = text
    }

    func setButtonsEnabled(_ enabled: Bool) {
        playButton.isEnabled = enabled
        shuffleButton.isEnabled = enabled
        playButton.alpha = enabled ? 1.0 : 0.55
        shuffleButton.alpha = enabled ? 1.0 : 0.55
    }

    @objc private func playTapped() { onPlay?() }
    @objc private func shuffleTapped() { onShuffle?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        coverView.frame = CGRect(x: 16, y: 14, width: 132, height: 132)
        tileContainer.frame = coverView.frame
        tileIcon.frame = CGRect(x: 36, y: 36, width: 60, height: 60)

        let infoX: CGFloat = 162
        let infoW = max(0, w - infoX - 16)
        titleLabel.frame = CGRect(x: infoX, y: 20, width: infoW, height: 44)
        subtitleLabel.frame = CGRect(x: infoX, y: 68, width: infoW, height: 20)
        countLabel.frame = CGRect(x: infoX, y: 92, width: infoW, height: 20)

        let btnW = floor((w - 32 - 12) / 2)
        playButton.frame = CGRect(x: 16, y: 158, width: btnW, height: 44)
        shuffleButton.frame = CGRect(x: 16 + btnW + 12, y: 158, width: btnW, height: 44)
    }
}
