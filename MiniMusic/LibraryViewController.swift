import UIKit

// MARK: - 资料库与自适应多列专辑网格（iPhone 2 列 / iPad 竖屏 3 列、横屏 4 列）

final class LibraryViewController: UIViewController {
    enum Mode {
        case home           // 上半分类列表 + 下半“最近添加”网格
        case recentlyAdded  // 最近添加网格
        case albums         // 全部专辑（分页 size=30）
        case artists        // 艺人索引列表
        case artistAlbums(Artist) // 某艺人的全部专辑网格

        var navTitle: String {
            switch self {
            case .home: return "资料库"
            case .recentlyAdded: return "最近添加"
            case .albums: return "专辑"
            case .artists: return "艺人"
            case .artistAlbums(let a): return a.name
            }
        }
    }

    var onOpenSettings: (() -> Void)?

    private let mode: Mode
    private var collectionView: UICollectionView!
    private let statusLabel = UILabel()
    private var homeHeaderBar: UIView?
    private let homeTitleLabel = UILabel()
    private let homeAvatarButton = ProfileAvatarButton(diameter: 34)
    private let homeHeaderLine = Theme.makeHairlineView()

    private var albums: [Album] = []
    private var albumIDSet = Set<String>()
    private var artistIndexes: [ArtistIndex] = []
    private var isLoading = false
    private var didInitialLoad = false
    private var hasMoreAlbums = true
    private var nextAlbumOffset = 0
    private let albumPageSize = 40 // 规范 3.2：固定 size=40 分页
    private var requestTask: URLSessionDataTask?
    private var prefetchTokens: [IndexPath: ImageLoadToken] = [:]
    private var footerStatus: String?
    private var pageFailed = false
    private var isFetchingArtistSongs = false
    private var lastLayoutWidth: CGFloat = 0
    private let artistIndexBar = ArtistSectionIndexView()
    private var albumSort = UserDefaults.standard.string(forKey: "mm_album_sort") ?? "alphabeticalByName"
    private let sortOptions: [(title: String, type: String)] = [
        ("按名称", "alphabeticalByName"), ("按艺人", "alphabeticalByArtist"),
        ("最近添加", "newest"), ("最近播放", "recent"), ("最常播放", "frequent"), ("随机", "random")
    ]

    private let homeCategories: [(title: String, icon: IconFactory.Kind)] = [
        ("我喜欢", .heart), ("艺人", .person), ("专辑", .album), ("随机歌曲", .shuffle)
    ]

    init(mode: Mode) {
        self.mode = mode
        super.init(nibName: nil, bundle: nil)
        title = mode.navTitle
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        let flow = UICollectionViewFlowLayout()
        flow.scrollDirection = .vertical
        flow.estimatedItemSize = .zero // 关闭自撑估算，完全由 delegate 精确给出尺寸

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: flow)
        collectionView.backgroundColor = Theme.background
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.tintColor = Theme.accent
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.register(ListItemCell.self, forCellWithReuseIdentifier: "list")
        collectionView.register(AlbumGridCell.self, forCellWithReuseIdentifier: "album")
        collectionView.register(ArtistGridCell.self, forCellWithReuseIdentifier: "artistGrid")
        collectionView.register(SectionHeaderView.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                withReuseIdentifier: "header")
        collectionView.register(ArtistDetailHeaderView.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
                                withReuseIdentifier: "artistHeader")
        collectionView.register(StatusFooterView.self,
                                forSupplementaryViewOfKind: UICollectionView.elementKindSectionFooter,
                                withReuseIdentifier: "status")
        view.addSubview(collectionView)

        if case .home = mode {
            let bar = UIView()
            bar.backgroundColor = Theme.background
            bar.isOpaque = true
            homeTitleLabel.text = "资料库"
            homeTitleLabel.accessibilityTraits = .header
            homeTitleLabel.font = UIFont.boldSystemFont(ofSize: 34)
            homeTitleLabel.textColor = Theme.primaryText
            homeAvatarButton.addTarget(self, action: #selector(avatarTapped), for: .touchUpInside)
            bar.addSubview(homeTitleLabel)
            bar.addSubview(homeAvatarButton)
            bar.addSubview(homeHeaderLine)
            view.addSubview(bar)
            homeHeaderBar = bar
        }

        let refresh = UIRefreshControl()
        refresh.tintColor = Theme.accent
        refresh.addTarget(self, action: #selector(reloadData), for: .valueChanged)
        collectionView.refreshControl = refresh

        statusLabel.font = UIFont.systemFont(ofSize: 14)
        statusLabel.textColor = Theme.secondaryText
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isUserInteractionEnabled = true
        statusLabel.isHidden = true
        statusLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(reloadData)))
        view.addSubview(statusLabel)

        if case .artistAlbums = mode {
            let moreItem = UIBarButtonItem(image: IconFactory.image(.moreDots, size: 20), style: .plain,
                                           target: self, action: #selector(artistMoreTapped(_:)))
            moreItem.accessibilityLabel = "更多操作"
            let topItem = UIBarButtonItem(title: "热门歌曲", style: .plain,
                                          target: self, action: #selector(openArtistAllSongs))
            navigationItem.rightBarButtonItems = [moreItem, topItem]
        }
        if case .artists = mode {
            artistIndexBar.isHidden = true
            artistIndexBar.onSelect = { [weak self] idx in
                guard let self = self, idx >= 0, idx < self.artistIndexes.count else { return }
                let ip = IndexPath(item: 0, section: idx)
                if let attrs = self.collectionView.layoutAttributesForSupplementaryElement(
                    ofKind: UICollectionView.elementKindSectionHeader, at: ip) {
                    let maxY = max(0, self.collectionView.contentSize.height - self.collectionView.bounds.height + self.collectionView.adjustedContentInset.bottom)
                    let y = max(-self.collectionView.adjustedContentInset.top, min(maxY, attrs.frame.minY))
                    self.collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                } else {
                    self.collectionView.scrollToItem(at: ip, at: .top, animated: false)
                }
            }
            view.addSubview(artistIndexBar)
        }
        if case .albums = mode {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "排序", style: .plain,
                                                                target: self, action: #selector(chooseSort(_:)))
        }

        NotificationCenter.default.addObserver(self, selector: #selector(serverConfigChanged),
                                               name: .mmServerConfigChanged, object: nil)
    }

    @objc private func avatarTapped() {
        onOpenSettings?()
    }

    @objc private func openArtistAllSongs() {
        guard case .artistAlbums(let artist) = mode, let nav = navigationController else { return }
        pushWithInlineTitle(SongListViewController(artist: artist), on: nav)
    }

    @objc private func artistMoreTapped(_ sender: UIBarButtonItem) {
        guard case .artistAlbums(let artist) = mode else { return }
        let sheet = UIAlertController(title: artist.name, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: "热门歌曲下一首播放", style: .default) { [weak self] _ in
            self?.enqueueArtistSongs(artist: artist, playNext: true)
        })
        sheet.addAction(UIAlertAction(title: "热门歌曲添加到队尾", style: .default) { [weak self] _ in
            self?.enqueueArtistSongs(artist: artist, playNext: false)
        })
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        sheet.popoverPresentationController?.barButtonItem = sender
        present(sheet, animated: true, completion: nil)
    }

    private func enqueueArtistSongs(artist: Artist, playNext: Bool) {
        guard !isFetchingArtistSongs else { return }
        Haptic.light()
        isFetchingArtistSongs = true
        _ = SubsonicAPI.shared.getArtistTopSongs(artist: artist, count: 60) { [weak self] result in
            self?.isFetchingArtistSongs = false
            switch result {
            case .success(let songs) where !songs.isEmpty:
                if playNext {
                    AudioEngine.shared.playNextInQueue(songs)
                    Toast.show("已将 \(songs.count) 首歌曲加入下一首")
                } else {
                    AudioEngine.shared.addToQueueEnd(songs)
                    Toast.show("已将 \(songs.count) 首歌曲添加到队尾")
                }
            case .success:
                Toast.show("该艺人暂无可播放歌曲")
            case .failure:
                Toast.show("加载艺人歌曲失败")
            }
        }
    }

    @objc private func chooseSort(_ sender: UIBarButtonItem) {
        let sheet = UIAlertController(title: "专辑排序", message: nil, preferredStyle: .actionSheet)
        for opt in sortOptions {
            let title = opt.type == albumSort ? "✓ " + opt.title : opt.title
            sheet.addAction(UIAlertAction(title: title, style: .default) { [weak self] _ in
                guard let self = self else { return }
                self.albumSort = opt.type
                UserDefaults.standard.set(opt.type, forKey: "mm_album_sort")
                self.albums = []
                self.albumIDSet.removeAll()
                self.hasMoreAlbums = true
                self.nextAlbumOffset = 0
                self.collectionView.reloadData()
                self.collectionView.setContentOffset(CGPoint(x: 0, y: -self.collectionView.adjustedContentInset.top), animated: false)
                self.reloadData()
            })
        }
        sheet.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        sheet.popoverPresentationController?.barButtonItem = sender
        present(sheet, animated: true, completion: nil)
    }

    private func playArtistSongs(artist: Artist, shuffle: Bool) {
        guard !isFetchingArtistSongs else { return }
        Haptic.light()
        isFetchingArtistSongs = true
        _ = SubsonicAPI.shared.getArtistTopSongs(artist: artist, count: 60) { [weak self] result in
            self?.isFetchingArtistSongs = false
            switch result {
            case .success(let songs) where !songs.isEmpty:
                let start = shuffle ? Int(arc4random_uniform(UInt32(songs.count))) : 0
                AudioEngine.shared.play(songs: songs, startIndex: start, shuffle: shuffle)
            case .success:
                Toast.show("没有找到这位艺人的歌曲")
            case .failure:
                Toast.show("艺人歌曲加载失败") { [weak self] in self?.playArtistSongs(artist: artist, shuffle: shuffle) }
            }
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
        if case .home = mode {
            navigationController?.setNavigationBarHidden(true, animated: animated)
        }
        if !didInitialLoad {
            reloadData()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if case .home = mode {
            navigationController?.setNavigationBarHidden(false, animated: animated)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        let topSafe = view.safeAreaInsets.top
        if let bar = homeHeaderBar {
            // 一级页标题栏 64pt，与歌单、搜索页对齐
            let barH = topSafe + 64
            bar.frame = CGRect(x: 0, y: 0, width: w, height: barH)
            homeTitleLabel.frame = CGRect(x: 16, y: topSafe + 11, width: max(0, w - 80), height: 42)
            homeAvatarButton.frame = CGRect(x: w - 16 - 34, y: topSafe + 15, width: 34, height: 34)
            homeHeaderLine.frame = CGRect(x: 0, y: barH - Theme.hairline, width: w, height: Theme.hairline)
            collectionView.frame = CGRect(x: 0, y: barH, width: w, height: max(0, h - barH))
        } else {
            collectionView.frame = view.bounds
        }
        if abs(w - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = w
            collectionView.collectionViewLayout.invalidateLayout()
        }
        if case .artists = mode {
            let topSafe = view.safeAreaInsets.top
            let bottomSafe = view.safeAreaInsets.bottom
            let barH = max(120, h - topSafe - bottomSafe - 24)
            artistIndexBar.frame = CGRect(x: w - 24, y: topSafe + 12, width: 22, height: barH)
        }
        statusLabel.frame = CGRect(x: 24, y: h * 0.36, width: max(0, w - 48), height: 72)
    }

    // MARK: 数据加载

    @objc private func serverConfigChanged() {
        requestTask?.cancel()
        requestTask = nil
        cancelAllPrefetches()
        isLoading = false
        didInitialLoad = false
        albums = []
        albumIDSet.removeAll(keepingCapacity: false)
        artistIndexes = []
        hasMoreAlbums = true
        nextAlbumOffset = 0
        if viewIfLoaded?.window != nil {
            reloadData()
        }
    }

    @objc private func reloadData() {
        requestTask?.cancel()
        requestTask = nil
        cancelAllPrefetches()
        isLoading = false
        didInitialLoad = true
        pageFailed = false
        switch mode {
        case .home, .recentlyAdded, .albums:
            loadAlbumPage(reset: true)
        case .artists:
            loadArtists()
        case .artistAlbums(let artist):
            loadArtistAlbums(artist)
        }
    }

    private func showStatus(_ text: String?, retry: Bool = false) {
        let message = text.map { retry ? $0 + "\n（点击重试）" : $0 }
        // 首页和艺人页顶部有固定内容，状态放进下方的专辑区域
        switch mode {
        case .home, .artistAlbums:
            guard footerStatus != message else { return }
            footerStatus = message
            for v in collectionView.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter) {
                (v as? StatusFooterView)?.configure(text: message)
            }
            collectionView.collectionViewLayout.invalidateLayout()
            return
        default: break
        }
        if let message = message {
            statusLabel.text = message
            statusLabel.isHidden = false
        } else {
            statusLabel.isHidden = true
        }
    }

    private var albumListType: String {
        if case .albums = mode { return albumSort }
        return "newest"
    }

    /// 统一分页拉取（规范 3.2：size=40，offset 步进；返回 count < 40 时 hasMore = false 终止）
    private func loadAlbumPage(reset: Bool) {
        guard !isLoading else { return }
        if !reset && !hasMoreAlbums { return }
        isLoading = true
        if reset && albums.isEmpty {
            showStatus("加载中...")
        }
        let offset = reset ? 0 : nextAlbumOffset
        let pageSize = albumPageSize
        requestTask = SubsonicAPI.shared.getAlbumList(type: albumListType, size: pageSize, offset: offset) { [weak self] result in
            guard let self = self else { return }
            self.requestTask = nil
            self.isLoading = false
            self.collectionView.refreshControl?.endRefreshing()
            switch result {
            case .success(let page):
                // 终止条件：返回数量 < 40 即视为没有下一页
                self.hasMoreAlbums = (page.count >= pageSize)
                if reset {
                    self.albums = page
                    self.albumIDSet.removeAll(keepingCapacity: true)
                    for album in page { self.albumIDSet.insert(album.id) }
                    self.nextAlbumOffset = page.count
                    self.showStatus(self.albums.isEmpty ? "暂无专辑" : nil)
                    self.collectionView.reloadData()
                } else {
                    self.nextAlbumOffset = offset + page.count
                    let newAlbums = page.filter { self.albumIDSet.insert($0.id).inserted }
                    let start = self.albums.count
                    self.albums.append(contentsOf: newAlbums)
                    self.showStatus(self.albums.isEmpty ? "暂无专辑" : nil)
                    if !newAlbums.isEmpty {
                        let section: Int
                        if case .home = self.mode { section = 1 } else { section = 0 }
                        let newIndexPaths = (start..<(start + newAlbums.count)).map {
                            IndexPath(item: $0, section: section)
                        }
                        self.collectionView.insertItems(at: newIndexPaths)
                    }
                }
            case .failure(let e):
                if self.albums.isEmpty {
                    self.showStatus(SubsonicAPI.shared.isConfigured ? e.localizedDescription : "请先在“设置”中配置服务器", retry: true)
                    self.collectionView.reloadData()
                } else if reset {
                    Toast.show("刷新失败") { [weak self] in self?.reloadData() }
                } else {
                    // 暂停自动翻页，避免弱网下连续重试
                    self.pageFailed = true
                    Toast.show("更多专辑加载失败") { [weak self] in
                        self?.pageFailed = false
                        self?.loadAlbumPage(reset: false)
                    }
                }
            }
        }
    }

    private func loadArtists() {
        isLoading = true
        if artistIndexes.isEmpty { showStatus("加载中...") }
        requestTask = SubsonicAPI.shared.getArtists { [weak self] result in
            guard let self = self else { return }
            self.requestTask = nil
            self.isLoading = false
            self.collectionView.refreshControl?.endRefreshing()
            switch result {
            case .success(let list):
                self.artistIndexes = list.filter { !$0.artists.isEmpty }
                self.artistIndexBar.setTitles(self.artistIndexes.map { $0.name })
                self.artistIndexBar.isHidden = self.artistIndexes.isEmpty
                self.showStatus(self.artistIndexes.isEmpty ? "暂无艺人" : nil)
                self.collectionView.reloadData()
            case .failure(let e):
                if !self.artistIndexes.isEmpty {
                    Toast.show("刷新失败") { [weak self] in self?.reloadData() }
                    return
                }
                self.showStatus(SubsonicAPI.shared.isConfigured ? e.localizedDescription : "请先在“设置”中配置服务器", retry: true)
            }
        }
    }

    private func loadArtistAlbums(_ artist: Artist) {
        isLoading = true
        hasMoreAlbums = false
        if albums.isEmpty { showStatus("加载中...") }
        requestTask = SubsonicAPI.shared.getArtistAlbums(id: artist.id) { [weak self] result in
            guard let self = self else { return }
            self.requestTask = nil
            self.isLoading = false
            self.collectionView.refreshControl?.endRefreshing()
            switch result {
            case .success(let list):
                self.albums = list
                self.albumIDSet = Set(list.map { $0.id })
                self.showStatus(list.isEmpty ? "该艺人暂无专辑" : nil)
                self.collectionView.reloadData()
            case .failure(let e):
                if self.albums.isEmpty {
                    self.showStatus(e.localizedDescription, retry: true)
                } else {
                    Toast.show("刷新失败") { [weak self] in self?.reloadData() }
                }
            }
        }
    }

    // MARK: 自适应列数（iPhone 375pt → 2 列；iPad 448pt 详情 → 3 列；704pt 横屏详情 → 4 列）

    private func columnCount(for width: CGFloat) -> Int {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return width >= 620 ? 4 : (width >= 400 ? 3 : 2)
        }
        return width >= 620 ? 4 : (width >= 480 ? 3 : 2)
    }

    private func artistColumnCount(for width: CGFloat) -> Int {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return width >= 620 ? 4 : 3
        }
        return width >= 480 ? 4 : 3
    }

    private func isListSection(_ section: Int) -> Bool {
        if case .home = mode { return section == 0 }
        return false
    }

    private var isArtistGridMode: Bool {
        if case .artists = mode { return true }
        return false
    }
}

extension LibraryViewController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {

    func numberOfSections(in collectionView: UICollectionView) -> Int {
        switch mode {
        case .home: return 2
        case .artists: return artistIndexes.count
        default: return 1
        }
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        if isListSection(section) {
            return homeCategories.count
        }
        if isArtistGridMode {
            return artistIndexes[section].artists.count
        }
        return albums.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        if isListSection(indexPath.section) {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "list", for: indexPath) as! ListItemCell
            let item = homeCategories[indexPath.item]
            cell.configureCategory(title: item.title, icon: item.icon)
            return cell
        }
        if isArtistGridMode {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "artistGrid", for: indexPath) as! ArtistGridCell
            cell.configure(artist: artistIndexes[indexPath.section].artists[indexPath.item])
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "album", for: indexPath) as! AlbumGridCell
        cell.configure(album: albums[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView,
                        viewForSupplementaryElementOfKind kind: String,
                        at indexPath: IndexPath) -> UICollectionReusableView {
        if kind == UICollectionView.elementKindSectionFooter {
            let footer = collectionView.dequeueReusableSupplementaryView(ofKind: kind, withReuseIdentifier: "status",
                                                                         for: indexPath) as! StatusFooterView
            footer.configure(text: footerStatus)
            footer.onTap = { [weak self] in
                guard let self = self, !self.isLoading else { return }
                if !SubsonicAPI.shared.isConfigured {
                    MainContainerController.current?.presentSettings()
                    return
                }
                self.reloadData()
            }
            return footer
        }
        if case .artistAlbums(let artist) = mode {
            let header = collectionView.dequeueReusableSupplementaryView(
                ofKind: UICollectionView.elementKindSectionHeader,
                withReuseIdentifier: "artistHeader", for: indexPath) as! ArtistDetailHeaderView
            header.configure(artist: artist, albumCount: albums.count)
            header.onPlay = { [weak self] in self?.playArtistSongs(artist: artist, shuffle: false) }
            header.onShuffle = { [weak self] in self?.playArtistSongs(artist: artist, shuffle: true) }
            return header
        }
        let header = collectionView.dequeueReusableSupplementaryView(
            ofKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: "header", for: indexPath) as! SectionHeaderView
        if case .home = mode, indexPath.section == 1 {
            header.configure(title: "最近添加", isCategoryHeader: true)
        } else {
            let letter = artistIndexes.indices.contains(indexPath.section) ? artistIndexes[indexPath.section].name : ""
            header.configure(title: letter, isCategoryHeader: false)
        }
        return header
    }

    // MARK: UICollectionViewDelegateFlowLayout

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        sizeForItemAt indexPath: IndexPath) -> CGSize {
        let w = collectionView.bounds.width
        guard w > 0 else { return CGSize(width: 150, height: 198) }
        if isListSection(indexPath.section) {
            return CGSize(width: w, height: 52)
        }
        if isArtistGridMode {
            let cols = CGFloat(artistColumnCount(for: w))
            let rightPad: CGFloat = artistIndexes.isEmpty ? 16 : 28
            let itemW = floor((w - 16 - rightPad - 16 * (cols - 1)) / cols)
            return CGSize(width: itemW, height: itemW + 46)
        }
        let cols = CGFloat(columnCount(for: w))
        let itemW = floor((w - 32 - 16 * (cols - 1)) / cols)
        return CGSize(width: itemW, height: itemW + 48)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        insetForSectionAt section: Int) -> UIEdgeInsets {
        if isListSection(section) {
            return UIEdgeInsets(top: 0, left: 0, bottom: 8, right: 0)
        }
        if isArtistGridMode {
            return UIEdgeInsets(top: 2, left: 16, bottom: 16, right: artistIndexes.isEmpty ? 16 : 28)
        }
        return UIEdgeInsets(top: 2, left: 16, bottom: 16, right: 16)
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        minimumLineSpacingForSectionAt section: Int) -> CGFloat {
        return isListSection(section) ? 0 : 20
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        minimumInteritemSpacingForSectionAt section: Int) -> CGFloat {
        return isListSection(section) ? 0 : 16
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        referenceSizeForHeaderInSection section: Int) -> CGSize {
        let w = collectionView.bounds.width
        if case .artistAlbums = mode { return CGSize(width: w, height: 286) }
        if case .home = mode, section == 1 { return CGSize(width: w, height: 42) }
        if case .artists = mode { return CGSize(width: w, height: 30) }
        return .zero
    }

    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout,
                        referenceSizeForFooterInSection section: Int) -> CGSize {
        guard footerStatus != nil, !isListSection(section) else { return .zero }
        return CGSize(width: collectionView.bounds.width, height: 120)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pageFailed = false // 用户再次拖动时恢复自动翻页
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        // 规范 3.2：willDisplay 渲染到末尾前 8 个且 !isLoading && hasMore 时自动请求下一页（40 条）；艺人详情页不分页拉全库
        if case .artistAlbums = mode { return }
        guard !isListSection(indexPath.section),
              !isArtistGridMode,
              indexPath.item >= albums.count - 8,
              !isLoading, !pageFailed,
              hasMoreAlbums else { return }
        loadAlbumPage(reset: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let nav = navigationController else { return }
        if isListSection(indexPath.section) {
            if case .home = mode {
                switch indexPath.item {
                case 0:
                    pushWithInlineTitle(SongListViewController(starredTitle: "我喜欢"), on: nav)
                case 1:
                    pushWithInlineTitle(LibraryViewController(mode: .artists), on: nav)
                case 2:
                    pushWithInlineTitle(LibraryViewController(mode: .albums), on: nav)
                default:
                    pushWithInlineTitle(SongListViewController(randomSongsTitle: "随机歌曲"), on: nav)
                }
                return
            }
            return
        }
        if isArtistGridMode {
            let artist = artistIndexes[indexPath.section].artists[indexPath.item]
            pushWithInlineTitle(LibraryViewController(mode: .artistAlbums(artist)), on: nav)
            return
        }
        let album = albums[indexPath.item]
        pushWithInlineTitle(SongListViewController(album: album), on: nav)
    }

    private func pushWithInlineTitle(_ vc: UIViewController, on nav: UINavigationController) {
        vc.navigationItem.largeTitleDisplayMode = .never
        nav.pushViewController(vc, animated: true)
    }
}

extension LibraryViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for ip in indexPaths {
            guard !isListSection(ip.section), prefetchTokens[ip] == nil else { continue }
            if isArtistGridMode {
                guard ip.section >= 0, ip.section < artistIndexes.count else { continue }
                let list = artistIndexes[ip.section].artists
                guard ip.item >= 0, ip.item < list.count, let cid = list[ip.item].coverArt, !cid.isEmpty else { continue }
                if ImageDownsampler.shared.cachedImage(coverArtID: cid, pixelSize: 240, radius: 120) != nil { continue }
                if let token = ImageDownsampler.shared.load(
                    coverArtID: cid, serverSize: 240, pixelSize: 240, radius: 120, completion: { _ in }
                ) {
                    prefetchTokens[ip] = token
                }
            } else {
                guard ip.item >= 0, ip.item < albums.count, let cid = albums[ip.item].coverArt, !cid.isEmpty else { continue }
                if ImageDownsampler.shared.cachedImage(coverArtID: cid, pixelSize: 320, radius: Theme.cardRadius) != nil { continue }
                if let token = ImageDownsampler.shared.load(
                    coverArtID: cid, serverSize: 320, pixelSize: 320, radius: Theme.cardRadius, completion: { _ in }
                ) {
                    prefetchTokens[ip] = token
                }
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for ip in indexPaths {
            prefetchTokens.removeValue(forKey: ip)?.cancel()
        }
    }
}

// MARK: - 艺人详情顶部头部（居中圆形头像 + 艺人名字 + 播放/随机播放一行 + 专辑标题）

final class ArtistDetailHeaderView: UICollectionReusableView {
    var onPlay: (() -> Void)?
    var onShuffle: (() -> Void)?

    private let avatarView = CoverImageView()
    private let fallbackCircle = UIView()
    private let fallbackIcon = UIImageView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()
    private let playButton = UIButton(type: .custom)
    private let shuffleButton = UIButton(type: .custom)
    private let divider = Theme.makeHairlineView()
    private let sectionTitle = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.background

        fallbackCircle.backgroundColor = Theme.buttonBackground
        fallbackIcon.image = IconFactory.image(.person, size: 52)
        fallbackIcon.tintColor = Theme.accent
        fallbackIcon.contentMode = .scaleAspectFit
        fallbackCircle.addSubview(fallbackIcon)

        nameLabel.font = UIFont.boldSystemFont(ofSize: 22)
        nameLabel.textColor = Theme.primaryText
        nameLabel.textAlignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail

        countLabel.font = UIFont.systemFont(ofSize: 13)
        countLabel.textColor = Theme.secondaryText
        countLabel.textAlignment = .center

        styleActionButton(playButton, title: "播放", icon: .play)
        styleActionButton(shuffleButton, title: "随机播放", icon: .shuffle)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)

        sectionTitle.text = "专辑"
        sectionTitle.font = UIFont.boldSystemFont(ofSize: 20)
        sectionTitle.textColor = Theme.primaryText

        addSubview(fallbackCircle)
        addSubview(avatarView)
        addSubview(nameLabel)
        addSubview(countLabel)
        addSubview(playButton)
        addSubview(shuffleButton)
        addSubview(divider)
        addSubview(sectionTitle)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func styleActionButton(_ btn: UIButton, title: String, icon: IconFactory.Kind) {
        let primary = title == "播放"
        btn.backgroundColor = primary ? Theme.accent : Theme.buttonBackground
        btn.layer.cornerRadius = Theme.cardRadius
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(primary ? .white : Theme.accent, for: .normal)
        btn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 16)
        btn.tintColor = primary ? .white : Theme.accent
        btn.setImage(IconFactory.image(icon, size: 15), for: .normal)
        btn.imageEdgeInsets = UIEdgeInsets(top: 0, left: -2, bottom: 0, right: 6)
    }

    func configure(artist: Artist, albumCount: Int) {
        nameLabel.text = artist.name
        let cnt = albumCount > 0 ? albumCount : (artist.albumCount ?? 0)
        countLabel.text = cnt > 0 ? "\(cnt) 张专辑" : "艺人"
        if let cid = artist.coverArt, !cid.isEmpty {
            fallbackCircle.isHidden = true
            avatarView.isHidden = false
            avatarView.setCover(coverArtID: cid, pixelSize: 240, radius: 120, serverSize: 240)
        } else {
            avatarView.cancelLoad()
            avatarView.isHidden = true
            fallbackCircle.isHidden = false
        }
        setNeedsLayout()
    }

    @objc private func playTapped() { onPlay?() }
    @objc private func shuffleTapped() { onShuffle?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        let side: CGFloat = 116
        avatarView.frame = CGRect(x: (w - side) / 2, y: 14, width: side, height: side)
        fallbackCircle.frame = avatarView.frame
        fallbackCircle.layer.cornerRadius = side / 2
        fallbackIcon.frame = CGRect(x: (side - 52) / 2, y: (side - 52) / 2, width: 52, height: 52)

        nameLabel.frame = CGRect(x: 16, y: 140, width: max(0, w - 32), height: 28)
        countLabel.frame = CGRect(x: 16, y: 170, width: max(0, w - 32), height: 18)

        let btnW = floor((w - 32 - 12) / 2)
        playButton.frame = CGRect(x: 16, y: 198, width: btnW, height: 44)
        shuffleButton.frame = CGRect(x: 16 + btnW + 12, y: 198, width: btnW, height: 44)

        divider.frame = CGRect(x: 16, y: 252, width: max(0, w - 32), height: Theme.hairline)
        sectionTitle.frame = CGRect(x: 16, y: 258, width: max(0, w - 32), height: 26)
    }
}

// MARK: - 圆形头像艺人网格单元格（后台预渲染正圆位图，零 GPU 离屏裁剪）

final class ArtistGridCell: UICollectionViewCell {
    private let avatarView = CoverImageView()
    private let fallbackCircle = UIView()
    private let fallbackIcon = UIImageView()
    private let nameLabel = UILabel()
    private let countLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        contentView.backgroundColor = .white
        isOpaque = true
        contentView.isOpaque = true

        fallbackCircle.backgroundColor = Theme.buttonBackground
        fallbackIcon.image = IconFactory.image(.person, size: 38)
        fallbackIcon.tintColor = Theme.accent
        fallbackIcon.contentMode = .scaleAspectFit
        fallbackCircle.addSubview(fallbackIcon)

        nameLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        nameLabel.textColor = Theme.primaryText
        nameLabel.textAlignment = .center
        nameLabel.backgroundColor = .white
        nameLabel.isOpaque = true
        nameLabel.lineBreakMode = .byTruncatingTail

        countLabel.font = UIFont.systemFont(ofSize: 12)
        countLabel.textColor = Theme.secondaryText
        countLabel.textAlignment = .center
        countLabel.backgroundColor = .white
        countLabel.isOpaque = true
        countLabel.lineBreakMode = .byTruncatingTail

        contentView.addSubview(fallbackCircle)
        contentView.addSubview(avatarView)
        contentView.addSubview(nameLabel)
        contentView.addSubview(countLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(artist: Artist) {
        nameLabel.text = artist.name
        countLabel.text = artist.albumCount.map { "\($0) 张专辑" } ?? "艺人"
        if let cid = artist.coverArt, !cid.isEmpty {
            fallbackCircle.isHidden = true
            avatarView.isHidden = false
            // 后台硬解 240px 并预裁剪为正圆位图（radius=120），零离屏裁剪开销
            avatarView.setCover(coverArtID: cid, pixelSize: 240, radius: 120, serverSize: 240)
        } else {
            avatarView.cancelLoad()
            avatarView.isHidden = true
            fallbackCircle.isHidden = false
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width
        avatarView.frame = CGRect(x: 0, y: 0, width: side, height: side)
        fallbackCircle.frame = avatarView.frame
        fallbackCircle.layer.cornerRadius = side / 2
        fallbackIcon.frame = CGRect(x: (side - 38) / 2, y: (side - 38) / 2, width: 38, height: 38)
        nameLabel.frame = CGRect(x: 0, y: side + 6, width: side, height: 19)
        countLabel.frame = CGRect(x: 0, y: side + 25, width: side, height: 17)
    }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.65 : 1.0 }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancelLoad()
        contentView.alpha = 1.0
    }
}

// MARK: - 集合视图单元格与分组头

final class AlbumGridCell: UICollectionViewCell {
    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        contentView.backgroundColor = .white
        isOpaque = true
        contentView.isOpaque = true
        titleLabel.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        titleLabel.textColor = Theme.primaryText
        titleLabel.backgroundColor = .white
        titleLabel.isOpaque = true
        titleLabel.lineBreakMode = .byTruncatingTail
        artistLabel.font = UIFont.systemFont(ofSize: 12)
        artistLabel.textColor = Theme.secondaryText
        artistLabel.backgroundColor = .white
        artistLabel.isOpaque = true
        artistLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(coverView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(artistLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(album: Album) {
        titleLabel.text = album.name
        artistLabel.text = album.artist ?? ""
        coverView.setCover(coverArtID: album.coverArt, pixelSize: 320, radius: Theme.cardRadius, serverSize: 320)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width
        coverView.frame = CGRect(x: 0, y: 0, width: side, height: side)
        titleLabel.frame = CGRect(x: 0, y: side + 5, width: side, height: 20)
        artistLabel.frame = CGRect(x: 0, y: side + 25, width: side, height: 18)
    }

    override var isHighlighted: Bool {
        didSet { contentView.alpha = isHighlighted ? 0.65 : 1.0 }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
        contentView.alpha = 1.0
    }
}

final class ListItemCell: UICollectionViewCell {
    private let iconView = UIImageView()
    private let avatarView = CoverImageView()
    private let titleLabel = UILabel()
    private let chevronView = UIImageView()
    private let bottomLine = Theme.makeHairlineView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        contentView.backgroundColor = .white
        iconView.tintColor = Theme.accent
        iconView.contentMode = .scaleAspectFit
        chevronView.image = IconFactory.image(.chevron, size: 14)
        chevronView.tintColor = Theme.chevronGray
        chevronView.contentMode = .scaleAspectFit
        titleLabel.font = UIFont.systemFont(ofSize: 16)
        titleLabel.textColor = Theme.primaryText

        contentView.addSubview(iconView)
        contentView.addSubview(avatarView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(chevronView)
        contentView.addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configureCategory(title: String, icon: IconFactory.Kind) {
        avatarView.cancelLoad()
        avatarView.isHidden = true
        iconView.isHidden = false
        iconView.image = IconFactory.image(icon, size: 22)
        titleLabel.text = title
        titleLabel.font = UIFont.systemFont(ofSize: 16)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .button
    }

    override var isHighlighted: Bool {
        didSet { contentView.backgroundColor = isHighlighted ? Theme.buttonBackground : .white }
    }

    func configureArtist(_ artist: Artist) {
        titleLabel.text = artist.name
        titleLabel.font = UIFont.systemFont(ofSize: 16)
        if let cid = artist.coverArt, !cid.isEmpty {
            iconView.isHidden = true
            avatarView.isHidden = false
            // 列表缩略图统一 88px 下采样 + 直角方形微缩图（规范 3.4）
            avatarView.setCover(coverArtID: cid, pixelSize: 88, radius: Theme.thumbRadius, serverSize: 150)
        } else {
            avatarView.cancelLoad()
            avatarView.isHidden = true
            iconView.isHidden = false
            iconView.image = IconFactory.image(.person, size: 24)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        // 两个槽位都始终计算 frame（中心对齐 x=34），避免切换显示后位置陈旧
        avatarView.frame = CGRect(x: 16, y: (h - 36) / 2, width: 36, height: 36)
        iconView.frame = CGRect(x: 22, y: (h - 24) / 2, width: 24, height: 24)
        chevronView.frame = CGRect(x: w - 28, y: (h - 14) / 2, width: 12, height: 14)
        titleLabel.frame = CGRect(x: 60, y: 0, width: max(0, w - 60 - 40), height: h)
        bottomLine.frame = CGRect(x: 60, y: h - Theme.hairline, width: max(0, w - 60), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancelLoad()
        contentView.backgroundColor = .white
    }
}

final class SectionHeaderView: UICollectionReusableView {
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textColor = Theme.primaryText
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, isCategoryHeader: Bool) {
        label.text = title
        if isCategoryHeader {
            label.font = UIFont.boldSystemFont(ofSize: 20)
            label.textColor = Theme.primaryText
            backgroundColor = Theme.background
        } else {
            label.font = UIFont.boldSystemFont(ofSize: 13)
            label.textColor = Theme.secondaryText
            backgroundColor = Theme.background
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 16, y: 0, width: max(0, bounds.width - 32), height: bounds.height)
    }
}

final class StatusFooterView: UICollectionReusableView {
    var onTap: (() -> Void)?
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = UIFont.systemFont(ofSize: 14)
        label.textColor = Theme.secondaryText
        label.textAlignment = .center
        label.numberOfLines = 0
        addSubview(label)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String?) { label.text = text }
    @objc private func tapped() { onTap?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 24, dy: 8)
    }
}

// MARK: - 通用 56pt 曲目/列表行单元格（手算 frame，可复用于歌单、搜索、全部歌曲）

final class MediaListCell: UITableViewCell {
    let coverView = CoverImageView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let soundWave = SoundWaveIndicatorView()
    private let bottomLine = Theme.makeHairlineView()
    private var rowHeightRef: CGFloat = 60
    private let trailingButton = UIButton(type: .custom)
    private var trailingAction: (() -> Void)?
    private lazy var longPress = UILongPressGestureRecognizer(target: self, action: #selector(longPressed(_:)))

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .white
        contentView.backgroundColor = .white
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = UIColor(white: 0.96, alpha: 1.0)

        titleLabel.font = UIFont.systemFont(ofSize: 16)
        titleLabel.textColor = Theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = UIFont.systemFont(ofSize: 13)
        subtitleLabel.textColor = Theme.secondaryText
        subtitleLabel.lineBreakMode = .byTruncatingTail
        iconView.contentMode = .scaleAspectFit
        soundWave.isHidden = true

        contentView.addSubview(coverView)
        contentView.addSubview(iconView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(subtitleLabel)
        contentView.addSubview(soundWave)
        contentView.addSubview(bottomLine)

        trailingButton.tintColor = Theme.secondaryText
        trailingButton.isHidden = true
        trailingButton.addTarget(self, action: #selector(trailingTapped), for: .touchUpInside)
        contentView.addSubview(trailingButton)
        longPress.isEnabled = false
        contentView.addGestureRecognizer(longPress)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setTrailingAction(icon: IconFactory.Kind, label: String, longPressEnabled: Bool, action: @escaping () -> Void) {
        trailingAction = action
        trailingButton.setImage(IconFactory.image(icon, size: 18), for: .normal)
        trailingButton.accessibilityLabel = label
        trailingButton.isHidden = false
        longPress.isEnabled = longPressEnabled
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: label, target: self, selector: #selector(accessibilityTrailing))]
        setNeedsLayout()
    }

    @objc private func trailingTapped() { trailingAction?() }
    @objc private func accessibilityTrailing() -> Bool { trailingAction?(); return true }

    @objc private func longPressed(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        Haptic.light()
        trailingAction?()
    }

    func configure(title: String, subtitle: String, coverID: String?, icon: IconFactory.Kind,
                   iconTint: UIColor = Theme.iconSecondary, rowHeight: CGFloat = 60, showsHairline: Bool = true) {
        rowHeightRef = rowHeight
        trailingAction = nil
        trailingButton.isHidden = true
        longPress.isEnabled = false
        accessibilityCustomActions = nil
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        bottomLine.isHidden = !showsHairline

        if coverID != nil {
            iconView.isHidden = true
            coverView.isHidden = false
            // 列表 Cell 内封面：88×88px 硬解 + 直角方形（radius=0），禁用阴影与圆角
            coverView.setCover(coverArtID: coverID, pixelSize: 88, radius: Theme.thumbRadius, serverSize: 150)
        } else {
            coverView.cancelLoad()
            coverView.isHidden = true
            iconView.isHidden = false
            iconView.tintColor = iconTint
            iconView.image = IconFactory.image(icon, size: 24)
        }
        setTitleHighlight(false)
        setNeedsLayout()
    }

    func setTitleHighlight(_ highlight: Bool, animated: Bool = false) {
        titleLabel.textColor = highlight ? Theme.accent : Theme.primaryText
        soundWave.isHidden = !highlight
        soundWave.setAnimating(highlight && animated)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let h = bounds.height
        rowHeightRef = h
        coverView.frame = CGRect(x: 16, y: (h - 44) / 2, width: 44, height: 44)
        iconView.frame = CGRect(x: 16 + 10, y: (h - 24) / 2, width: 24, height: 24)

        let textX: CGFloat = 72
        trailingButton.frame = CGRect(x: w - 48, y: (h - 44) / 2, width: 44, height: 44)
        let rightLimit = trailingButton.isHidden ? (w - 16) : (w - 52)
        let waveReserved: CGFloat = soundWave.isHidden ? 0 : 22
        if !soundWave.isHidden {
            soundWave.frame = CGRect(x: rightLimit - 16, y: (h - 14) / 2, width: 14, height: 14)
        }
        let textW = max(0, rightLimit - waveReserved - textX)
        if subtitleLabel.isHidden {
            titleLabel.frame = CGRect(x: textX, y: 0, width: textW, height: h)
        } else {
            titleLabel.frame = CGRect(x: textX, y: (h - 40) / 2, width: textW, height: 22)
            subtitleLabel.frame = CGRect(x: textX, y: (h - 40) / 2 + 22, width: textW, height: 18)
        }
        bottomLine.frame = CGRect(x: textX, y: h - Theme.hairline, width: max(0, w - textX), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
        soundWave.setAnimating(false)
        soundWave.isHidden = true
    }
}

// MARK: - iOS 12 兼容的右侧 A-Z 字母索引条（零离屏开销，支持点击与滑动快速定位）

private final class ArtistSectionIndexView: UIControl {
    var onSelect: ((Int) -> Void)?
    private var labels: [UILabel] = []
    private var lastIndex: Int = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setTitles(_ titles: [String]) {
        for l in labels { l.removeFromSuperview() }
        labels = titles.map { t in
            let l = UILabel()
            l.text = t
            l.font = UIFont.boldSystemFont(ofSize: 11)
            l.textColor = Theme.accent
            l.textAlignment = .center
            l.isUserInteractionEnabled = false
            addSubview(l)
            return l
        }
        lastIndex = -1
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !labels.isEmpty else { return }
        let rowH = min(18, bounds.height / CGFloat(labels.count))
        let totalH = rowH * CGFloat(labels.count)
        let startY = (bounds.height - totalH) / 2
        for (i, l) in labels.enumerated() {
            l.frame = CGRect(x: 0, y: startY + CGFloat(i) * rowH, width: bounds.width, height: rowH)
        }
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        selectAt(touch.location(in: self).y)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        selectAt(touch.location(in: self).y)
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        lastIndex = -1
    }

    private func selectAt(_ y: CGFloat) {
        guard !labels.isEmpty else { return }
        let rowH = min(18, bounds.height / CGFloat(labels.count))
        let totalH = rowH * CGFloat(labels.count)
        let startY = (bounds.height - totalH) / 2
        let raw = Int(floor((y - startY) / max(1, rowH)))
        let idx = max(0, min(labels.count - 1, raw))
        if idx != lastIndex {
            lastIndex = idx
            Haptic.light()
            onSelect?(idx)
        }
    }
}

// MARK: - 歌单列表页（iPhone“歌单”标签）

final class PlaylistsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var tableView: UITableView!
    private let statusLabel = UILabel()
    private let headerBar = UIView()
    private let headerTitle = UILabel()
    private let addButton = UIButton(type: .custom)
    private let headerLine = Theme.makeHairlineView()
    private var playlists: [Playlist] = []
    private var didLoad = false
    private var requestTask: URLSessionDataTask?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        tableView = UITableView(frame: view.bounds, style: .plain)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = Theme.rowDouble
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.tableFooterView = UIView(frame: .zero)
        tableView.separatorStyle = .none
        tableView.register(MediaListCell.self, forCellReuseIdentifier: "playlist")
        view.addSubview(tableView)

        headerBar.backgroundColor = Theme.background
        headerBar.isOpaque = true
        headerTitle.text = "歌单"
        headerTitle.font = UIFont.boldSystemFont(ofSize: 34)
        headerTitle.textColor = Theme.primaryText
        headerTitle.accessibilityTraits = .header
        addButton.setImage(IconFactory.image(.plus, size: 22), for: .normal)
        addButton.tintColor = Theme.accent
        addButton.accessibilityLabel = "新建歌单"
        addButton.addTarget(self, action: #selector(createPlaylistTapped), for: .touchUpInside)
        headerBar.addSubview(headerTitle)
        headerBar.addSubview(addButton)
        headerBar.addSubview(headerLine)
        view.addSubview(headerBar)

        let refresh = UIRefreshControl()
        refresh.tintColor = Theme.accent
        refresh.addTarget(self, action: #selector(loadPlaylists), for: .valueChanged)
        tableView.refreshControl = refresh

        statusLabel.font = UIFont.systemFont(ofSize: 14)
        statusLabel.textColor = Theme.secondaryText
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.isHidden = true
        statusLabel.isUserInteractionEnabled = true
        statusLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(loadPlaylists)))
        view.addSubview(statusLabel)

        NotificationCenter.default.addObserver(self, selector: #selector(loadPlaylists),
                                               name: .mmServerConfigChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(loadPlaylists),
                                               name: .mmPlaylistsChanged, object: nil)
    }

    @objc private func createPlaylistTapped() {
        let alert = UIAlertController(title: "新建歌单", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "输入歌单名称"
            f.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "创建", style: .default) { [weak self] _ in
            let name = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            SubsonicAPI.shared.createPlaylist(name: name) { res in
                switch res {
                case .success:
                    Toast.show("已创建歌单“\(name)”")
                    self?.loadPlaylists()
                case .failure:
                    Toast.show("创建歌单失败")
                }
            }
        })
        present(alert, animated: true, completion: nil)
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
        navigationController?.setNavigationBarHidden(true, animated: animated)
        if !didLoad { loadPlaylists() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        let barH = view.safeAreaInsets.top + 64
        headerBar.frame = CGRect(x: 0, y: 0, width: w, height: barH)
        headerTitle.frame = CGRect(x: 16, y: view.safeAreaInsets.top + 11, width: max(0, w - 80), height: 42)
        addButton.frame = CGRect(x: w - 12 - 44, y: view.safeAreaInsets.top + 10, width: 44, height: 44)
        headerLine.frame = CGRect(x: 0, y: barH - Theme.hairline, width: w, height: Theme.hairline)
        tableView.frame = CGRect(x: 0, y: barH, width: w, height: max(0, h - barH))
        statusLabel.frame = CGRect(x: 24, y: view.bounds.height * 0.36, width: max(0, view.bounds.width - 48), height: 72)
    }

    @objc private func loadPlaylists() {
        didLoad = true
        requestTask?.cancel()
        if playlists.isEmpty {
            statusLabel.text = "加载中..."
            statusLabel.isHidden = false
        }
        requestTask = SubsonicAPI.shared.getPlaylists { [weak self] result in
            guard let self = self else { return }
            self.requestTask = nil
            self.tableView.refreshControl?.endRefreshing()
            switch result {
            case .success(let list):
                self.playlists = list
                self.statusLabel.isHidden = !list.isEmpty
                if list.isEmpty { self.statusLabel.text = "暂无云端歌单" }
            case .failure(let e):
                if self.playlists.isEmpty {
                    self.statusLabel.text = e.localizedDescription + "\n（点击重试）"
                    self.statusLabel.isHidden = false
                } else {
                    Toast.show("歌单刷新失败") { [weak self] in self?.loadPlaylists() }
                }
            }
            self.tableView.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return playlists.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "playlist", for: indexPath) as! MediaListCell
        let p = playlists[indexPath.row]
        let sub = p.songCount.map { "\($0) 首歌曲" } ?? "云端歌单"
        cell.configure(title: p.name, subtitle: sub, coverID: p.coverArt, icon: .playlist)
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let p = playlists[indexPath.row]
        let vc = SongListViewController(playlist: p)
        vc.navigationItem.largeTitleDisplayMode = .never
        navigationController?.pushViewController(vc, animated: true)
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let p = playlists[indexPath.row]
        let del = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, done in
            guard let self = self else { done(false); return }
            let confirm = UIAlertController(title: "删除歌单“\(p.name)”？", message: "不会删除歌曲文件。", preferredStyle: .alert)
            confirm.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in done(false) })
            confirm.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
                SubsonicAPI.shared.deletePlaylist(playlistID: p.id) { res in
                    switch res {
                    case .success:
                        Toast.show("已删除歌单")
                        done(true)
                    case .failure:
                        Toast.show("删除歌单失败")
                        done(false)
                    }
                }
            })
            self.present(confirm, animated: true, completion: nil)
        }
        del.backgroundColor = Theme.accent
        return UISwipeActionsConfiguration(actions: [del])
    }
}

// MARK: - 本地最近搜索历史（最多 8 条）

enum RecentSearchStore {
    private static let key = "mm_recent_searches"

    static func items() -> [String] {
        return UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func add(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        var list = items().filter { $0.caseInsensitiveCompare(q) != .orderedSame }
        list.insert(q, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        UserDefaults.standard.set(list, forKey: key)
    }

    static func remove(_ query: String) {
        UserDefaults.standard.set(items().filter { $0 != query }, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - 全局聚合搜索页（/rest/search3，300ms 防抖，艺人/专辑/歌曲分组 + 最近搜索）

final class SearchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate {
    private let embedsSearchBar: Bool
    private var query: String
    private let searchBar = UISearchBar()
    private var searchHeader: UIView?
    private var tableView: UITableView!
    private let statusLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .gray)
    private let headerBar = UIView()
    private let headerTitle = UILabel()
    private let headerLine = Theme.makeHairlineView()

    private var searchWorkItem: DispatchWorkItem?
    private var searchGeneration = 0
    private var searchTask: URLSessionDataTask?

    private enum ResultSection {
        case recent([String])
        case artists([Artist])
        case albums([Album])
        case songs([Song])
    }
    private var sections: [ResultSection] = []

    init(embedsSearchBar: Bool, initialQuery: String = "") {
        self.embedsSearchBar = embedsSearchBar
        self.query = initialQuery
        super.init(nibName: nil, bundle: nil)
        title = "搜索"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        tableView = UITableView(frame: view.bounds, style: .plain)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = Theme.rowDouble
        tableView.estimatedRowHeight = 0
        tableView.sectionHeaderHeight = 32
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.separatorStyle = .none
        tableView.keyboardDismissMode = .onDrag
        tableView.tableFooterView = UIView(frame: .zero)
        tableView.register(MediaListCell.self, forCellReuseIdentifier: "search")
        view.addSubview(tableView)

        if embedsSearchBar {
            searchBar.delegate = self
            searchBar.placeholder = "艺人、专辑、歌曲"
            searchBar.searchBarStyle = .minimal
            searchBar.setBackgroundImage(UIImage(), for: .any, barMetrics: .default)
            searchBar.tintColor = Theme.accent
            searchBar.barTintColor = Theme.background
            searchBar.returnKeyType = .search
            searchBar.text = query

            let header = UIView(frame: CGRect(x: 0, y: 0, width: view.bounds.width, height: 54))
            header.backgroundColor = Theme.background
            header.addSubview(searchBar)
            tableView.tableHeaderView = header
            searchHeader = header
        }

        statusLabel.font = UIFont.systemFont(ofSize: 14)
        statusLabel.textColor = Theme.secondaryText
        statusLabel.textAlignment = .center
        statusLabel.numberOfLines = 0
        statusLabel.text = "输入关键词，搜索艺人、专辑与歌曲"
        statusLabel.isUserInteractionEnabled = true
        statusLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(retrySearch)))
        view.addSubview(statusLabel)

        spinner.hidesWhenStopped = true
        if embedsSearchBar {
            headerBar.backgroundColor = Theme.background
            headerBar.isOpaque = true
            headerTitle.text = "搜索"
            headerTitle.font = UIFont.boldSystemFont(ofSize: 34)
            headerTitle.textColor = Theme.primaryText
            headerTitle.accessibilityTraits = .header
            headerBar.addSubview(headerTitle)
            headerBar.addSubview(spinner)
            headerBar.addSubview(headerLine)
            view.addSubview(headerBar)
        } else {
            navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)
        }

        NotificationCenter.default.addObserver(self, selector: #selector(playbackChanged),
                                               name: .mmPlaybackChanged, object: nil)

        if !query.isEmpty {
            runSearch(query: query)
        } else {
            showRecentSearchesIfAvailable()
        }
    }

    func focusSearch() {
        loadViewIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.searchBar.becomeFirstResponder() }
    }

    @objc private func retrySearch() {
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { runSearch(query: query) }
    }

    private func showRecentSearchesIfAvailable() {
        let recents = embedsSearchBar ? RecentSearchStore.items() : []
        if !recents.isEmpty {
            sections = [.recent(recents)]
            statusLabel.isHidden = true
        } else {
            sections = []
            statusLabel.text = "输入关键词，搜索艺人、专辑与歌曲"
            statusLabel.isHidden = false
        }
        tableView.reloadData()
    }

    @objc private func clearRecentTapped() {
        RecentSearchStore.clear()
        showRecentSearchesIfAvailable()
    }

    deinit {
        searchWorkItem?.cancel()
        searchTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        var top: CGFloat = 0
        if embedsSearchBar {
            let barH = view.safeAreaInsets.top + 64
            headerBar.frame = CGRect(x: 0, y: 0, width: w, height: barH)
            headerTitle.frame = CGRect(x: 16, y: view.safeAreaInsets.top + 11, width: max(0, w - 64), height: 42)
            spinner.center = CGPoint(x: w - 28, y: view.safeAreaInsets.top + 32)
            headerLine.frame = CGRect(x: 0, y: barH - Theme.hairline, width: w, height: Theme.hairline)
            top = barH
        }
        tableView.frame = CGRect(x: 0, y: top, width: w, height: max(0, h - top))
        statusLabel.frame = CGRect(x: 24, y: h * 0.32, width: max(0, w - 48), height: 72)
        if let header = searchHeader, header.frame.width != w {
            header.frame = CGRect(x: 0, y: 0, width: w, height: 54)
            searchBar.frame = CGRect(x: 8, y: 5, width: w - 16, height: 44)
            tableView.tableHeaderView = header
        } else if embedsSearchBar {
            searchBar.frame = CGRect(x: 8, y: 5, width: w - 16, height: 44)
        }
    }

    /// 供 iPad 侧边栏搜索框直接驱动右侧详情区（侧边栏已做 300ms DispatchWorkItem 防抖，此处立即检索）
    func updateQuery(_ text: String) {
        query = text
        searchWorkItem?.cancel()
        searchGeneration += 1
        if embedsSearchBar {
            searchBar.text = text
        }
        runSearch(query: text)
    }

    private func runSearch(query raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()

        guard !q.isEmpty else {
            spinner.stopAnimating()
            showRecentSearchesIfAvailable()
            return
        }

        spinner.startAnimating()
        statusLabel.isHidden = true
        // 规范 3.2：搜索完全下沉服务端，artistCount=5, albumCount=10, songCount=30
        searchTask = SubsonicAPI.shared.search(query: q, artistCount: 5, albumCount: 10, songCount: 30) { [weak self] result in
            guard let self = self else { return }
            // 只接收与当前关键词一致的最新结果
            guard self.query.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
            self.spinner.stopAnimating()
            switch result {
            case .success(let r):
                var built: [ResultSection] = []
                if !r.artists.isEmpty { built.append(.artists(r.artists)) }
                if !r.albums.isEmpty { built.append(.albums(r.albums)) }
                if !r.songs.isEmpty { built.append(.songs(r.songs)) }
                self.sections = built
                self.statusLabel.text = built.isEmpty ? "未找到与“\(q)”相关的内容" : nil
                self.statusLabel.isHidden = !built.isEmpty
            case .failure(let e):
                self.sections = []
                self.statusLabel.text = e.localizedDescription + "\n（点击重试）"
                self.statusLabel.isHidden = false
            }
            self.tableView.reloadData()
        }
    }

    private func sectionCount() -> Int { return sections.count }

    func numberOfSections(in tableView: UITableView) -> Int { return sectionCount() }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard sections.indices.contains(section) else { return 0 }
        switch sections[section] {
        case .recent(let r): return r.count
        case .artists(let a): return a.count
        case .albums(let a): return a.count
        case .songs(let s): return s.count
        }
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard sections.indices.contains(section) else { return nil }
        switch sections[section] {
        case .recent: return "最近搜索"
        case .artists: return "艺人"
        case .albums: return "专辑"
        case .songs: return "歌曲"
        }
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if sections.indices.contains(indexPath.section), case .recent = sections[indexPath.section] {
            return Theme.rowSingle
        }
        return Theme.rowDouble
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { return 32 }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let w = max(320, tableView.bounds.width)
        let v = UIView(frame: CGRect(x: 0, y: 0, width: w, height: 32))
        v.backgroundColor = Theme.background
        let l = UILabel(frame: CGRect(x: 16, y: 0, width: 200, height: 32))
        l.text = self.tableView(tableView, titleForHeaderInSection: section)
        l.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        l.textColor = Theme.secondaryText
        v.addSubview(l)
        if sections.indices.contains(section), case .recent = sections[section] {
            let clearBtn = UIButton(type: .system)
            clearBtn.setTitle("清空", for: .normal)
            clearBtn.setTitleColor(Theme.accent, for: .normal)
            clearBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            clearBtn.frame = CGRect(x: w - 64, y: 0, width: 48, height: 32)
            clearBtn.autoresizingMask = [.flexibleLeftMargin]
            clearBtn.addTarget(self, action: #selector(clearRecentTapped), for: .touchUpInside)
            v.addSubview(clearBtn)
        }
        return v
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "search", for: indexPath) as! MediaListCell
        guard sections.indices.contains(indexPath.section) else { return cell }
        switch sections[indexPath.section] {
        case .recent(let list):
            let term = list[indexPath.row]
            cell.configure(title: term, subtitle: "", coverID: nil, icon: .clock, iconTint: Theme.iconSecondary, rowHeight: Theme.rowSingle)
            cell.setTitleHighlight(false)
            cell.setTrailingAction(icon: .close, label: "删除这条搜索记录", longPressEnabled: false) { [weak self] in
                RecentSearchStore.remove(term)
                self?.showRecentSearchesIfAvailable()
            }
        case .artists(let list):
            let a = list[indexPath.row]
            cell.configure(title: a.name, subtitle: a.albumCount.map { "\($0) 张专辑" } ?? "艺人",
                           coverID: a.coverArt, icon: .person, iconTint: Theme.accent)
            cell.setTitleHighlight(false)
        case .albums(let list):
            let a = list[indexPath.row]
            cell.configure(title: a.name, subtitle: a.artist ?? "专辑",
                           coverID: a.coverArt, icon: .album, iconTint: Theme.accent)
            cell.setTitleHighlight(false)
        case .songs(let list):
            let s = list[indexPath.row]
            cell.configure(title: s.title, subtitle: [s.artist, s.album].compactMap { $0 }.joined(separator: " · "),
                           coverID: s.coverArt, icon: .musicNote, iconTint: Theme.accent)
            let isCurrent = AudioEngine.shared.currentSong?.id == s.id
            cell.setTitleHighlight(isCurrent, animated: isCurrent && AudioEngine.shared.isPlaying)
            cell.setTrailingAction(icon: .moreDots, label: "更多操作", longPressEnabled: true) { [weak self] in
                guard let self = self else { return }
                RecentSearchStore.add(self.query)
                self.view.endEditing(true)
                SongActions.presentMenu(for: s, fromPlayer: false, showAlbumLink: true)
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        view.endEditing(true)
        guard sections.indices.contains(indexPath.section) else { return }
        RecentSearchStore.add(query)
        switch sections[indexPath.section] {
        case .recent(let list):
            let term = list[indexPath.row]
            RecentSearchStore.add(term)
            updateQuery(term)
        case .artists(let list):
            let vc = LibraryViewController(mode: .artistAlbums(list[indexPath.row]))
            vc.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(vc, animated: true)
        case .albums(let list):
            let vc = SongListViewController(album: list[indexPath.row])
            vc.navigationItem.largeTitleDisplayMode = .never
            navigationController?.pushViewController(vc, animated: true)
        case .songs(let list):
            AudioEngine.shared.playNowKeepingQueue(list[indexPath.row])
        }
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        guard sections.indices.contains(indexPath.section),
              case .songs(let list) = sections[indexPath.section],
              list.indices.contains(indexPath.row) else { return nil }
        let song = list[indexPath.row]
        let nextAction = UIContextualAction(style: .normal, title: "下一首播放") { _, _, done in
            SongActions.playNext(song)
            done(true)
        }
        nextAction.backgroundColor = Theme.accent
        return UISwipeActionsConfiguration(actions: [nextAction])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if embedsSearchBar {
            navigationController?.setNavigationBarHidden(true, animated: animated)
        }
        playbackChanged()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if embedsSearchBar {
            navigationController?.setNavigationBarHidden(false, animated: animated)
        }
    }

    @objc private func playbackChanged() {
        guard viewIfLoaded?.window != nil else { return }
        // 刷新可见歌曲行的当前播放红色高亮
        for ip in tableView.indexPathsForVisibleRows ?? [] {
            guard sections.indices.contains(ip.section), case .songs(let list) = sections[ip.section],
                  list.indices.contains(ip.row) else { continue }
            if let cell = tableView.cellForRow(at: ip) as? MediaListCell {
                let isCurrent = AudioEngine.shared.currentSong?.id == list[ip.row].id
                cell.setTitleHighlight(isCurrent, animated: isCurrent && AudioEngine.shared.isPlaying)
            }
        }
    }

    // MARK: UISearchBarDelegate

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        query = searchText
        // 规范 3.2：DispatchWorkItem 取消前序任务 + 代次双保险，300ms 防抖
        searchWorkItem?.cancel()
        searchGeneration += 1
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            runSearch(query: "") // 关键词为空直接清空界面，不发网络请求
            return
        }
        scheduleSearch()
    }

    private func scheduleSearch() {
        let generation = searchGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, generation == self.searchGeneration else { return }
            // 输入法组字期间不搜索；确认候选词时文本可能不变，所以继续轮询
            if self.searchBar.mmIsComposing {
                self.scheduleSearch()
                return
            }
            self.query = self.searchBar.text ?? ""
            self.runSearch(query: self.query)
        }
        searchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) {
        searchBar.setShowsCancelButton(true, animated: true)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchWorkItem?.cancel()
        searchGeneration += 1
        searchBar.setShowsCancelButton(false, animated: true)
        searchBar.resignFirstResponder()
        query = searchBar.text ?? ""
        RecentSearchStore.add(query)
        runSearch(query: query)
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchWorkItem?.cancel()
        searchGeneration += 1
        searchBar.text = ""
        query = ""
        searchBar.setShowsCancelButton(false, animated: true)
        searchBar.resignFirstResponder()
        runSearch(query: "")
    }
}
