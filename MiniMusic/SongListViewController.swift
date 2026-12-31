import UIKit

// MARK: - 通用曲目页（专辑 / 艺人 / 歌单 / 随机推荐歌曲 共用，顶部提供“播放”与“随机播放”双按钮）

final class SongListViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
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
    private var headerYear: Int?
    private var showsRowCovers: Bool = true

    private var tableView: UITableView!
    private let headerView = SongListHeaderView()
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .gray)
    private var didLoad = false
    private var requestTask: URLSessionDataTask?
    private var prefetchTokens: [IndexPath: ImageLoadToken] = [:]
    private var loadGeneration = 0

    init(album: Album) {
        source = .album(album)
        headerTitle = album.name
        headerSubtitle = album.artist ?? "专辑"
        headerCoverID = album.coverArt
        headerYear = album.year
        songs = []
        showsRowCovers = false // 专辑内曲目显示序号，与原生《音乐》一致
        super.init(nibName: nil, bundle: nil)
        title = ""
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
        headerSubtitle = "热门歌曲"
        headerCoverID = artist.coverArt
        showsRowCovers = true
        super.init(nibName: nil, bundle: nil)
        title = artist.name
        navigationItem.largeTitleDisplayMode = .never
    }

    /// 歌曲入口（规范 3.2：默认拉取 100 首随机曲目，严禁拉全库；支持“换一批”/下拉刷新并引导去搜索）
    init(randomSongsTitle: String = "随机歌曲") {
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
        headerSubtitle = "云端同步的收藏"
        headerCoverID = nil
        showsRowCovers = true
        super.init(nibName: nil, bundle: nil)
        title = ""
        navigationItem.largeTitleDisplayMode = .never
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        tableView = UITableView(frame: view.bounds, style: .plain)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.prefetchDataSource = self
        tableView.rowHeight = Theme.rowDouble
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
        } else {
            let moreItem = UIBarButtonItem(image: IconFactory.image(.moreDots, size: 20), style: .plain,
                                           target: self, action: #selector(listMoreTapped(_:)))
            moreItem.accessibilityLabel = "更多操作"
            navigationItem.rightBarButtonItem = moreItem
        }
        tableView.tableFooterView = UIView(frame: .zero)

        let isStarred: Bool
        if case .starredSongs = source { isStarred = true } else { isStarred = false }
        headerView.configure(coverID: headerCoverID, title: headerTitle, subtitle: headerSubtitle, isStarred: isStarred)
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
        NotificationCenter.default.addObserver(self, selector: #selector(playlistsChanged),
                                               name: .mmPlaylistsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(serverConfigChanged),
                                               name: .mmServerConfigChanged, object: nil)
        if case .starredSongs = source {
            NotificationCenter.default.addObserver(self, selector: #selector(favoritesChanged),
                                                   name: .mmFavoritesChanged, object: nil)
        }
    }

    /// 取消收藏后立即从“我喜欢”移除；别处新增的收藏在下次进入时刷新
    @objc private func favoritesChanged() {
        let store = FavoritesStore.shared
        let kept = songs.filter { store.contains($0.id) }
        if kept.count != songs.count {
            finishLoading(.success(kept))
        } else if store.count > songs.count {
            didLoad = false
        }
    }

    deinit {
        requestTask?.cancel()
        cancelAllPrefetches()
        NotificationCenter.default.removeObserver(self)
    }

    private func cancelAllPrefetches() {
        for (_, token) in prefetchTokens { token.cancel() }
        prefetchTokens.removeAll(keepingCapacity: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !didLoad { loadData() }
        playbackChanged()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if tableView.frame != view.bounds {
            tableView.frame = view.bounds
        }
        updateHeaderFrame(force: false)
        let w = view.bounds.width
        statusLabel.frame = CGRect(x: 24, y: 250, width: max(0, w - 48), height: 72)
    }

    /// 底部引导视图：提示用户使用搜索框检索全库（不拉取全库到本地）
    private func makeRandomSearchGuideFooter() -> UIView {
        let footer = UIView(frame: CGRect(x: 0, y: 0, width: 375, height: 112))
        let label = UILabel(frame: CGRect(x: 16, y: 16, width: 343, height: 20))
        label.autoresizingMask = [.flexibleWidth]
        label.font = UIFont.systemFont(ofSize: 13)
        label.textColor = Theme.secondaryText
        label.textAlignment = .center
        label.text = "没找到想听的歌？"
        footer.addSubview(label)

        let btn = UIButton(type: .custom)
        btn.frame = CGRect(x: (375 - 140) / 2, y: 46, width: 140, height: 44)
        btn.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin]
        btn.backgroundColor = Theme.buttonBackground
        btn.layer.cornerRadius = 8
        btn.setTitle("去搜索", for: .normal)
        btn.setTitleColor(Theme.accent, for: .normal)
        btn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 15)
        btn.tintColor = Theme.accent
        btn.setImage(IconFactory.image(.search, size: 16), for: .normal)
        btn.imageEdgeInsets = UIEdgeInsets(top: 0, left: -4, bottom: 0, right: 6)
        btn.addTarget(self, action: #selector(openSearch), for: .touchUpInside)
        footer.addSubview(btn)
        return footer
    }

    @objc private func openSearch() { MainContainerController.current?.openSearch() }

    @objc private func listMoreTapped(_ sender: UIBarButtonItem) {
        let sheet = UIAlertController(title: headerTitle, message: nil, preferredStyle: .actionSheet)
        if !songs.isEmpty {
            sheet.addAction(UIAlertAction(title: "整组下一首播放", style: .default) { [weak self] _ in
                guard let self = self else { return }
                Haptic.light()
                AudioEngine.shared.playNextInQueue(self.songs)
                Toast.show("已将 \(self.songs.count) 首歌曲加入下一首")
            })
            sheet.addAction(UIAlertAction(title: "整组添加到队尾", style: .default) { [weak self] _ in
                guard let self = self else { return }
                Haptic.light()
                AudioEngine.shared.addToQueueEnd(self.songs)
                Toast.show("已将 \(self.songs.count) 首歌曲添加到队尾")
            })
        }
        if case .playlist(let pl) = source {
            sheet.addAction(UIAlertAction(title: "删除歌单", style: .destructive) { [weak self] _ in
                guard let self = self else { return }
                let confirm = UIAlertController(title: "删除歌单“\(pl.name)”？", message: "不会删除歌曲文件。", preferredStyle: .alert)
                confirm.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
                confirm.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
                    SubsonicAPI.shared.deletePlaylist(playlistID: pl.id) { res in
                        switch res {
                        case .success:
                            Toast.show("已删除歌单")
                            self.navigationController?.popViewController(animated: true)
                        case .failure:
                            Toast.show("删除歌单失败")
                        }
                    }
                })
                self.present(confirm, animated: true, completion: nil)
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        sheet.popoverPresentationController?.barButtonItem = sender
        present(sheet, animated: true, completion: nil)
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

    @objc private func playlistsChanged() {
        if case .playlist = source, viewIfLoaded?.window != nil {
            loadData()
        }
    }

    @objc private func loadData() {
        didLoad = true
        requestTask?.cancel()
        cancelAllPrefetches()
        loadGeneration += 1
        if !songs.isEmpty { updateHeaderFrame(force: false) }

        switch source {
        case .album(let album):
            startLoadingIfNeeded()
            requestTask = SubsonicAPI.shared.getAlbum(id: album.id) { [weak self] result in
                guard let self = self else { return }
                if case .success(let d) = result {
                    self.headerTitle = d.album.name
                    self.headerSubtitle = d.album.artist ?? self.headerSubtitle
                    self.headerCoverID = d.album.coverArt ?? self.headerCoverID
                    self.headerYear = d.album.year ?? self.headerYear
                    self.headerView.configure(coverID: self.headerCoverID, title: self.headerTitle, subtitle: self.headerSubtitle)
                }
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
            let gen = loadGeneration
            requestTask = SubsonicAPI.shared.getArtistTopSongs(artist: artist) { [weak self] result in
                guard let self = self, gen == self.loadGeneration else { return }
                self.finishLoading(result)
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
            didLoad = true
            songs = list
            statusLabel.text = list.isEmpty ? "暂无曲目" : nil
            statusLabel.isHidden = !list.isEmpty
        case .failure(let e):
            if songs.isEmpty {
                statusLabel.text = e.localizedDescription + "\n（点击重试）"
                statusLabel.isHidden = false
            } else {
                Toast.show("刷新失败") { [weak self] in self?.loadData() }
            }
        }
        updateHeaderFrame(force: false)
        if case .randomSongs = source {
            tableView.tableFooterView = songs.isEmpty ? UIView(frame: .zero) : makeRandomSearchGuideFooter()
            if !songs.isEmpty {
                headerView.setCountText("共 \(songs.count) 首随机曲目 · 下拉可换一批")
            } else {
                headerView.setCountText("\(songs.count) 首歌曲")
            }
        } else if case .album = source, let y = headerYear, y > 0 {
            headerView.setCountText("\(y) 年 · \(songs.count) 首歌曲")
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
        if case .album = source { cell.hidesAlbumLink = true }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard songs.indices.contains(indexPath.row) else { return }
        // 若已开启随机播放，点选曲目时保持随机模式并打乱后续曲目
        AudioEngine.shared.play(songs: songs, startIndex: indexPath.row, shuffle: AudioEngine.shared.isShuffle)
    }

    /// 左滑“下一首播放”（歌单页同时提供“移出歌单”）
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard songs.indices.contains(indexPath.row) else { return nil }
        let song = songs[indexPath.row]
        var actions: [UIContextualAction] = []
        if case .playlist(let pl) = source {
            let remove = UIContextualAction(style: .destructive, title: "移出歌单") { [weak self] _, _, done in
                guard let self = self else { done(false); return }
                let row = indexPath.row
                SubsonicAPI.shared.removeSongFromPlaylist(playlistID: pl.id, songIndex: row) { res in
                    switch res {
                    case .success:
                        if self.songs.indices.contains(row) {
                            self.songs.remove(at: row)
                            self.headerView.setCountText("\(self.songs.count) 首歌曲")
                            self.headerView.setButtonsEnabled(!self.songs.isEmpty)
                            self.tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .automatic)
                        }
                        Toast.show("已从歌单移除")
                        done(true)
                    case .failure:
                        Toast.show("移出歌单失败")
                        done(false)
                    }
                }
            }
            remove.backgroundColor = Theme.accent
            actions.append(remove)
        }
        let nextAction = UIContextualAction(style: .normal, title: "下一首播放") { _, _, done in
            SongActions.playNext(song)
            done(true)
        }
        nextAction.backgroundColor = actions.isEmpty ? Theme.accent : UIColor(red: 0x58 / 255.0, green: 0x56 / 255.0, blue: 0xD6 / 255.0, alpha: 1.0)
        actions.append(nextAction)
        return UISwipeActionsConfiguration(actions: actions)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        switch source {
        case .album, .starredSongs:
            let showNavTitle = scrollView.contentOffset.y > 90
            let targetTitle = showNavTitle ? headerTitle : ""
            if navigationItem.title != targetTitle {
                navigationItem.title = targetTitle
            }
        default:
            break
        }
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

    // MARK: UITableViewDataSourcePrefetching

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        guard showsRowCovers else { return }
        for ip in indexPaths {
            guard ip.row >= 0, ip.row < songs.count, prefetchTokens[ip] == nil else { continue }
            guard let cid = songs[ip.row].coverArt, !cid.isEmpty else { continue }
            if ImageDownsampler.shared.cachedImage(coverArtID: cid, pixelSize: 88, radius: Theme.thumbRadius) != nil { continue }
            if let token = ImageDownsampler.shared.load(
                coverArtID: cid, serverSize: 150, pixelSize: 88, radius: Theme.thumbRadius, completion: { _ in }
            ) {
                prefetchTokens[ip] = token
            }
        }
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        for ip in indexPaths {
            prefetchTokens.removeValue(forKey: ip)?.cancel()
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
    private let moreButton = UIButton(type: .custom)
    private var song: Song?
    var hidesAlbumLink = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .white
        contentView.backgroundColor = .white
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = UIColor(white: 0.96, alpha: 1.0)

        numberLabel.font = UIFont.systemFont(ofSize: 14)
        numberLabel.textColor = Theme.secondaryText
        numberLabel.textAlignment = .center

        titleLabel.font = UIFont.systemFont(ofSize: 16)
        titleLabel.lineBreakMode = .byTruncatingTail
        artistLabel.font = UIFont.systemFont(ofSize: 13)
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

        moreButton.setImage(IconFactory.image(.moreDots, size: 18), for: .normal)
        moreButton.tintColor = Theme.secondaryText
        moreButton.accessibilityLabel = "更多操作"
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        contentView.addSubview(moreButton)
        contentView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:))))
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: "更多操作", target: self, selector: #selector(accessibilityMore))]
    }

    @objc private func accessibilityMore() -> Bool { moreTapped(); return true }

    @objc private func moreTapped() {
        guard let song = song else { return }
        SongActions.presentMenu(for: song, fromPlayer: false, showAlbumLink: !hidesAlbumLink)
    }

    @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        Haptic.light()
        moreTapped()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(song: Song, index: Int, showsCover: Bool, isCurrent: Bool, showSeparator: Bool) {
        representedSongId = song.id
        self.song = song
        self.showsCover = showsCover

        if showsCover {
            coverView.isHidden = false
            numberLabel.isHidden = true
            // 先设直角占位图再后台加载（CoverImageView 内部同样记录 representedID 并在赋值前校验）
            coverView.setCover(coverArtID: song.coverArt, pixelSize: 88, radius: Theme.thumbRadius, serverSize: 150)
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
        moreButton.frame = CGRect(x: w - 48, y: (h - 44) / 2, width: 44, height: 44)
        let contentRight = w - 48
        let durationX = contentRight - 46
        durationLabel.frame = CGRect(x: durationX, y: (h - 20) / 2, width: 46, height: 20)

        let waveReserved: CGFloat = (!waveView.isHidden && showsCover) ? 24 : 0
        if showsCover {
            let waveRight = hasDuration ? durationX - 2 : contentRight
            waveView.frame = CGRect(x: waveRight - 16, y: (h - 14) / 2, width: 16, height: 14)
        } else {
            waveView.frame = CGRect(x: 16 + (44 - 16) / 2, y: (h - 14) / 2, width: 16, height: 14)
        }

        let rightLimit = (hasDuration ? durationX - 4 : contentRight) - waveReserved
        let textW = max(0, rightLimit - textX)

        titleLabel.frame = CGRect(x: textX, y: (h - 40) / 2, width: textW, height: 22)
        artistLabel.frame = CGRect(x: textX, y: (h - 40) / 2 + 22, width: textW, height: 18)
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
        song = nil
        hidesAlbumLink = false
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
        tileContainer.layer.cornerRadius = Theme.cardRadius
        tileContainer.layer.masksToBounds = false // 仅纯色圆角背景，GPU 零离屏
        tileIcon.image = IconFactory.image(.musicNote, size: 60)
        tileIcon.tintColor = Theme.accent
        tileIcon.contentMode = .scaleAspectFit
        tileContainer.addSubview(tileIcon)

        titleLabel.font = UIFont.boldSystemFont(ofSize: 22)
        titleLabel.textColor = Theme.primaryText
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = UIFont.systemFont(ofSize: 14)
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
        let primary = title == "播放"
        btn.backgroundColor = primary ? Theme.accent : Theme.buttonBackground
        btn.layer.cornerRadius = Theme.cardRadius
        btn.layer.masksToBounds = false
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(primary ? .white : Theme.accent, for: .normal)
        btn.setTitleColor((primary ? UIColor.white : Theme.accent).withAlphaComponent(0.5), for: .disabled)
        btn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
        btn.tintColor = primary ? .white : Theme.accent
        btn.setImage(IconFactory.image(icon, size: 15), for: .normal)
        btn.imageEdgeInsets = UIEdgeInsets(top: 0, left: -2, bottom: 0, right: 6)
    }

    func configure(coverID: String?, title: String, subtitle: String, isStarred: Bool = false) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
        tileContainer.backgroundColor = isStarred ? Theme.accentSoft : Theme.buttonBackground
        tileIcon.image = IconFactory.image(isStarred ? .heart : .musicNote, size: isStarred ? 52 : 60)
        if let cid = coverID, !cid.isEmpty {
            coverView.isHidden = false
            tileContainer.isHidden = true
            coverView.setCover(coverArtID: cid, pixelSize: 320, radius: Theme.cardRadius, serverSize: 320)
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

        let infoX: CGFloat = 164
        let infoW = max(0, w - infoX - 16)
        titleLabel.frame = CGRect(x: infoX, y: 16, width: infoW, height: 56)
        subtitleLabel.frame = CGRect(x: infoX, y: 76, width: infoW, height: 22)
        countLabel.frame = CGRect(x: infoX, y: 102, width: infoW, height: 18)

        let btnW = floor((w - 32 - 12) / 2)
        playButton.frame = CGRect(x: 16, y: 158, width: btnW, height: 44)
        shuffleButton.frame = CGRect(x: 16 + btnW + 12, y: 158, width: btnW, height: 44)
    }
}
