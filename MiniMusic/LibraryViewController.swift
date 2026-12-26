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

    private let homeCategories: [(title: String, icon: IconFactory.Kind)] = [
        ("我喜欢", .heart), ("艺人", .person), ("专辑", .album), ("歌曲", .musicNote)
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
        view.addSubview(collectionView)

        if case .home = mode {
            let bar = UIView()
            bar.backgroundColor = Theme.background
            bar.isOpaque = true
            homeTitleLabel.text = "资料库"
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
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "全部歌曲", style: .plain,
                                                                target: self, action: #selector(openArtistAllSongs))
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

    private func playArtistSongs(artist: Artist, shuffle: Bool) {
        Haptic.light()
        _ = SubsonicAPI.shared.search(query: artist.name, artistCount: 0, albumCount: 0, songCount: 60) { result in
            if case .success(let r) = result, !r.songs.isEmpty {
                let start = shuffle ? Int(arc4random_uniform(UInt32(r.songs.count))) : 0
                AudioEngine.shared.play(songs: r.songs, startIndex: start, shuffle: shuffle)
            }
        }
    }

    deinit {
        requestTask?.cancel()
        NotificationCenter.default.removeObserver(self)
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
            // 与 iOS 12 原生 Large Title NavigationBar（44pt 顶栏 + 52pt 大标题 = 96pt）完全同高，
            // 切换 资料库 / 歌单 / 搜索 三个 Tab 时顶部空间与大字基线零跳动
            let barH = topSafe + 96
            bar.frame = CGRect(x: 0, y: 0, width: w, height: barH)
            // 大字“资料库”与右侧 34pt 圆形头像位于原生大标题行（y = topSafe + 44 .. 96）内水平居中对齐
            homeTitleLabel.frame = CGRect(x: 16, y: topSafe + 48, width: max(0, w - 80), height: 41)
            homeAvatarButton.frame = CGRect(x: w - 16 - 34, y: topSafe + 51, width: 34, height: 34)
            homeHeaderLine.frame = CGRect(x: 0, y: barH - Theme.hairline, width: w, height: Theme.hairline)
            collectionView.frame = CGRect(x: 0, y: barH, width: w, height: max(0, h - barH))
        } else {
            collectionView.frame = view.bounds
        }
        statusLabel.frame = CGRect(x: 24, y: h * 0.36, width: max(0, w - 48), height: 72)
    }

    // MARK: 数据加载

    @objc private func serverConfigChanged() {
        requestTask?.cancel()
        requestTask = nil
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
        isLoading = false
        didInitialLoad = true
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
        if let text = text {
            statusLabel.text = retry ? text + "\n（点击重试）" : text
            statusLabel.isHidden = false
        } else {
            statusLabel.isHidden = true
        }
    }

    private var albumListType: String {
        if case .albums = mode { return "alphabeticalByName" }
        return "newest"
    }

    /// 统一分页拉取（规范 3.2：size=40，offset 步进；返回 count < 40 时 hasMore = false 终止）
    private func loadAlbumPage(reset: Bool) {
        guard !isLoading else { return }
        if !reset && !hasMoreAlbums { return }
        isLoading = true
        if reset {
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
                if reset || self.albums.isEmpty {
                    self.showStatus(SubsonicAPI.shared.isConfigured ? e.localizedDescription : "请先在“设置”中配置服务器", retry: true)
                    self.collectionView.reloadData()
                }
            }
        }
    }

    private func loadArtists() {
        isLoading = true
        showStatus("加载中...")
        requestTask = SubsonicAPI.shared.getArtists { [weak self] result in
            guard let self = self else { return }
            self.requestTask = nil
            self.isLoading = false
            self.collectionView.refreshControl?.endRefreshing()
            switch result {
            case .success(let list):
                self.artistIndexes = list.filter { !$0.artists.isEmpty }
                self.showStatus(self.artistIndexes.isEmpty ? "暂无艺人" : nil)
                self.collectionView.reloadData()
            case .failure(let e):
                self.showStatus(SubsonicAPI.shared.isConfigured ? e.localizedDescription : "请先在“设置”中配置服务器", retry: true)
            }
        }
    }

    private func loadArtistAlbums(_ artist: Artist) {
        isLoading = true
        showStatus("加载中...")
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
                self.showStatus(e.localizedDescription, retry: true)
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

    func indexTitles(for collectionView: UICollectionView) -> [String]? {
        guard case .artists = mode, !artistIndexes.isEmpty else { return nil }
        return artistIndexes.map { $0.name }
    }

    func collectionView(_ collectionView: UICollectionView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
        guard !artistIndexes.isEmpty else { return 0 }
        return max(0, min(index, artistIndexes.count - 1))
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
            let itemW = floor((w - 32 - 16 * (cols - 1)) / cols)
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

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        // 规范 3.2：willDisplay 渲染到末尾前 8 个且 !isLoading && hasMore 时自动请求下一页（40 条）
        guard !isListSection(indexPath.section),
              !isArtistGridMode,
              indexPath.item >= albums.count - 8,
              !isLoading,
              hasMoreAlbums else { return }
        loadAlbumPage(reset: false)
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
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
                    pushWithInlineTitle(SongListViewController(randomSongsTitle: "歌曲"), on: nav)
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

        nameLabel.font = UIFont.boldSystemFont(ofSize: 24)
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
        sectionTitle.font = UIFont.boldSystemFont(ofSize: 19)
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
        btn.backgroundColor = Theme.buttonBackground
        btn.layer.cornerRadius = 10
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(Theme.accent, for: .normal)
        btn.titleLabel?.font = UIFont.boldSystemFont(ofSize: 15)
        btn.tintColor = Theme.accent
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

        nameLabel.frame = CGRect(x: 20, y: 140, width: max(0, w - 40), height: 28)
        countLabel.frame = CGRect(x: 20, y: 170, width: max(0, w - 40), height: 18)

        let btnW = floor((w - 32 - 12) / 2)
        playButton.frame = CGRect(x: 16, y: 198, width: btnW, height: 44)
        shuffleButton.frame = CGRect(x: 16 + btnW + 12, y: 198, width: btnW, height: 44)

        divider.frame = CGRect(x: 16, y: 252, width: max(0, w - 32), height: Theme.hairline)
        sectionTitle.frame = CGRect(x: 16, y: 258, width: max(0, w - 32), height: 24)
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
        coverView.setCover(coverArtID: album.coverArt, pixelSize: 320, radius: 4, serverSize: 320)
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
        iconView.image = IconFactory.image(icon, size: 23)
        titleLabel.text = title
        titleLabel.font = UIFont.systemFont(ofSize: 16)
    }

    func configureArtist(_ artist: Artist) {
        titleLabel.text = artist.name
        titleLabel.font = UIFont.systemFont(ofSize: 16)
        if let cid = artist.coverArt, !cid.isEmpty {
            iconView.isHidden = true
            avatarView.isHidden = false
            // 列表缩略图统一 88px 下采样 + 直角方形微缩图（规范 3.4）
            avatarView.setCover(coverArtID: cid, pixelSize: 88, radius: 0, serverSize: 150)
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
        chevronView.frame = CGRect(x: w - 26, y: (h - 14) / 2, width: 12, height: 14)
        titleLabel.frame = CGRect(x: 60, y: 0, width: max(0, w - 60 - 38), height: h)
        bottomLine.frame = CGRect(x: 60, y: h - Theme.hairline, width: max(0, w - 60), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        avatarView.cancelLoad()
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

// MARK: - 通用 56pt 曲目/列表行单元格（手算 frame，可复用于歌单、搜索、全部歌曲）

final class MediaListCell: UITableViewCell {
    let coverView = CoverImageView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let bottomLine = Theme.makeHairlineView()
    private var rowHeightRef: CGFloat = 56

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .white
        contentView.backgroundColor = .white
        selectedBackgroundView = UIView()
        selectedBackgroundView?.backgroundColor = UIColor(white: 0.95, alpha: 1.0)

        titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        titleLabel.textColor = Theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = UIFont.systemFont(ofSize: 12)
        subtitleLabel.textColor = Theme.secondaryText
        subtitleLabel.lineBreakMode = .byTruncatingTail
        iconView.contentMode = .scaleAspectFit

        contentView.addSubview(coverView)
        contentView.addSubview(iconView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(subtitleLabel)
        contentView.addSubview(bottomLine)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, subtitle: String, coverID: String?, icon: IconFactory.Kind,
                   iconTint: UIColor = Theme.secondaryText, rowHeight: CGFloat = 56, showsHairline: Bool = true) {
        rowHeightRef = rowHeight
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        bottomLine.isHidden = !showsHairline

        if coverID != nil {
            iconView.isHidden = true
            coverView.isHidden = false
            // 列表 Cell 内封面：88×88px 硬解 + 直角方形（radius=0），禁用阴影与圆角
            coverView.setCover(coverArtID: coverID, pixelSize: 88, radius: 0, serverSize: 150)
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

    func setTitleHighlight(_ highlight: Bool) {
        titleLabel.textColor = highlight ? Theme.accent : Theme.primaryText
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        let h = bounds.height
        rowHeightRef = h
        coverView.frame = CGRect(x: 16, y: (h - 44) / 2, width: 44, height: 44)
        iconView.frame = CGRect(x: 16 + 10, y: (h - 24) / 2, width: 24, height: 24)

        let textX: CGFloat = 72
        let textW = max(0, w - textX - 16)
        if subtitleLabel.isHidden {
            titleLabel.frame = CGRect(x: textX, y: 0, width: textW, height: h)
        } else {
            titleLabel.frame = CGRect(x: textX, y: (h - 44) / 2, width: textW, height: 22)
            subtitleLabel.frame = CGRect(x: textX, y: (h - 44) / 2 + 22, width: textW, height: 20)
        }
        bottomLine.frame = CGRect(x: textX, y: h - Theme.hairline, width: max(0, w - textX), height: Theme.hairline)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        coverView.cancelLoad()
    }
}

// MARK: - 歌单列表页（iPhone“歌单”标签）

final class PlaylistsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var tableView: UITableView!
    private let statusLabel = UILabel()
    private var playlists: [Playlist] = []
    private var didLoad = false
    private var requestTask: URLSessionDataTask?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        tableView = UITableView(frame: view.bounds, style: .plain)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 56
        tableView.estimatedRowHeight = 0
        tableView.tableFooterView = UIView(frame: .zero)
        tableView.separatorStyle = .none
        tableView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        tableView.register(MediaListCell.self, forCellReuseIdentifier: "playlist")
        view.addSubview(tableView)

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
    }

    deinit {
        requestTask?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !didLoad { loadPlaylists() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        statusLabel.frame = CGRect(x: 24, y: view.bounds.height * 0.36, width: view.bounds.width - 48, height: 72)
    }

    @objc private func loadPlaylists() {
        didLoad = true
        requestTask?.cancel()
        statusLabel.text = "加载中..."
        statusLabel.isHidden = false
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
                self.statusLabel.text = e.localizedDescription
                self.statusLabel.isHidden = false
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
        let p = playlists[indexPath.row]
        let vc = SongListViewController(playlist: p)
        vc.navigationItem.largeTitleDisplayMode = .never
        navigationController?.pushViewController(vc, animated: true)
    }
}

// MARK: - 本地最近搜索历史（最多 8 条）

private enum RecentSearchStore {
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
        tableView.rowHeight = 56
        tableView.estimatedRowHeight = 0
        tableView.sectionHeaderHeight = 32
        tableView.estimatedSectionHeaderHeight = 0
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
        view.addSubview(statusLabel)

        spinner.hidesWhenStopped = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: spinner)

        NotificationCenter.default.addObserver(self, selector: #selector(playbackChanged),
                                               name: .mmPlaybackChanged, object: nil)

        if !query.isEmpty {
            runSearch(query: query)
        } else {
            showRecentSearchesIfAvailable()
        }
    }

    private func showRecentSearchesIfAvailable() {
        let recents = RecentSearchStore.items()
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

        RecentSearchStore.add(q)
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
                self.statusLabel.text = e.localizedDescription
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

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat { return 32 }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let w = max(320, tableView.bounds.width)
        let v = UIView(frame: CGRect(x: 0, y: 0, width: w, height: 32))
        v.backgroundColor = Theme.background
        let l = UILabel(frame: CGRect(x: 16, y: 0, width: 200, height: 32))
        l.text = self.tableView(tableView, titleForHeaderInSection: section)
        l.font = UIFont.boldSystemFont(ofSize: 14)
        l.textColor = Theme.secondaryText
        v.addSubview(l)
        if sections.indices.contains(section), case .recent = sections[section] {
            let clearBtn = UIButton(type: .system)
            clearBtn.setTitle("清空", for: .normal)
            clearBtn.setTitleColor(Theme.accent, for: .normal)
            clearBtn.titleLabel?.font = UIFont.systemFont(ofSize: 13, weight: .medium)
            clearBtn.frame = CGRect(x: w - 64, y: 0, width: 48, height: 32)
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
            cell.configure(title: list[indexPath.row], subtitle: "", coverID: nil, icon: .clock, iconTint: Theme.secondaryText)
            cell.setTitleHighlight(false)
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
            cell.setTitleHighlight(AudioEngine.shared.currentSong?.id == s.id)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        view.endEditing(true)
        guard sections.indices.contains(indexPath.section) else { return }
        switch sections[indexPath.section] {
        case .recent(let list):
            let term = list[indexPath.row]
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
            AudioEngine.shared.play(songs: list, startIndex: indexPath.row, shuffle: false)
            tableView.reloadRows(at: [indexPath], with: .none)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        playbackChanged()
    }

    @objc private func playbackChanged() {
        guard viewIfLoaded?.window != nil else { return }
        // 刷新可见歌曲行的当前播放红色高亮
        for ip in tableView.indexPathsForVisibleRows ?? [] {
            guard sections.indices.contains(ip.section), case .songs(let list) = sections[ip.section],
                  list.indices.contains(ip.row) else { continue }
            if let cell = tableView.cellForRow(at: ip) as? MediaListCell {
                cell.setTitleHighlight(AudioEngine.shared.currentSong?.id == list[ip.row].id)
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
        let generation = searchGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, generation == self.searchGeneration else { return }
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
        runSearch(query: searchBar.text ?? "")
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchWorkItem?.cancel()
        searchGeneration += 1
        searchBar.text = ""
        searchBar.setShowsCancelButton(false, animated: true)
        searchBar.resignFirstResponder()
        runSearch(query: "")
    }
}
