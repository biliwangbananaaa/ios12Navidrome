import UIKit

// MARK: - iPad 边栏选项

enum SidebarSelection: Equatable {
    case recentlyAdded
    case favorites
    case artists
    case albums
    case songs
    case playlist(Playlist)
    case settings
}

// MARK: - iPad 专用左侧 320pt 导航边栏（还原 iOS 12 iPad《音乐》分栏）

final class iPadSidebarController: UIViewController, UITableViewDelegate, UITableViewDataSource, UISearchBarDelegate {
    /// notify 为 true 时才向外发出 onSelect（内部 UI 高亮同步请传 false，避免循环回调）
    var onSelect: ((SidebarSelection) -> Void)?
    var onSearch: ((String) -> Void)?

    private let tableView = UITableView(frame: .zero, style: .grouped)
    private let headerBar = UIView()
    private let headerTitleLabel = UILabel()
    private let profileNameLabel = UILabel()
    private let avatarButton = ProfileAvatarButton(diameter: 32)
    private let searchBar = UISearchBar()
    private let searchContainer = UIView()
    private let searchBottomLine = Theme.makeHairlineView()

    private var playlists: [Playlist] = []
    private var currentSelection: SidebarSelection = .recentlyAdded
    private var searchWorkItem: DispatchWorkItem?
    private var hasRequestedPlaylists = false

    private let libraryItems: [(title: String, icon: IconFactory.Kind, sel: SidebarSelection)] = [
        ("最近添加", .clock, .recentlyAdded),
        ("我喜欢", .heart, .favorites),
        ("艺人", .person, .artists),
        ("专辑", .album, .albums),
        ("随机歌曲", .shuffle, .songs)
    ]

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.sidebarBackground

        headerBar.backgroundColor = Theme.sidebarBackground
        headerTitleLabel.text = "MiniMusic"
        headerTitleLabel.font = UIFont.boldSystemFont(ofSize: 22)
        headerTitleLabel.textColor = Theme.primaryText
        headerTitleLabel.accessibilityTraits = .header
        profileNameLabel.font = UIFont.systemFont(ofSize: 12)
        profileNameLabel.textColor = Theme.secondaryText
        profileNameLabel.textAlignment = .right
        profileNameLabel.lineBreakMode = .byTruncatingTail
        profileNameLabel.text = UserProfileStore.shared.displayName
        avatarButton.addTarget(self, action: #selector(settingsTapped), for: .touchUpInside)
        headerBar.addSubview(headerTitleLabel)
        headerBar.addSubview(profileNameLabel)
        headerBar.addSubview(avatarButton)
        view.addSubview(headerBar)

        searchContainer.backgroundColor = Theme.sidebarBackground
        searchBar.delegate = self
        searchBar.placeholder = "艺人、专辑、歌曲"
        searchBar.searchBarStyle = .minimal
        searchBar.setBackgroundImage(UIImage(), for: .any, barMetrics: .default)
        searchBar.barTintColor = Theme.sidebarBackground
        searchBar.tintColor = Theme.accent
        searchBar.returnKeyType = .search
        searchBar.autocapitalizationType = .none
        searchContainer.addSubview(searchBar)
        searchContainer.addSubview(searchBottomLine)
        view.addSubview(searchContainer)

        tableView.delegate = self
        tableView.dataSource = self
        tableView.backgroundColor = Theme.sidebarBackground
        tableView.backgroundView = nil
        tableView.separatorStyle = .none
        tableView.rowHeight = 44
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.showsVerticalScrollIndicator = true
        tableView.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNonzeroMagnitude))
        tableView.tableFooterView = UIView(frame: .zero)
        tableView.register(SidebarRowCell.self, forCellReuseIdentifier: "row")

        let refresh = UIRefreshControl()
        refresh.tintColor = Theme.accent
        refresh.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        tableView.refreshControl = refresh

        view.addSubview(tableView)

        NotificationCenter.default.addObserver(self, selector: #selector(serverConfigChanged),
                                               name: .mmServerConfigChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(playlistsChanged),
                                               name: .mmPlaylistsChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(profileChanged),
                                               name: .mmProfileChanged, object: nil)
    }

    @objc private func playlistsChanged() {
        loadPlaylists()
    }

    @objc private func profileChanged() {
        profileNameLabel.text = UserProfileStore.shared.displayName
    }

    deinit {
        searchWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !hasRequestedPlaylists, SubsonicAPI.shared.isConfigured {
            loadPlaylists()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height
        let topSafe = view.safeAreaInsets.top

        headerBar.frame = CGRect(x: 0, y: 0, width: w, height: topSafe + 48)
        headerTitleLabel.frame = CGRect(x: 16, y: topSafe + 8, width: 120, height: 32)
        avatarButton.frame = CGRect(x: w - 16 - 32, y: topSafe + 8, width: 32, height: 32)
        profileNameLabel.frame = CGRect(x: 140, y: topSafe + 14, width: max(0, avatarButton.frame.minX - 148), height: 20)

        let searchY = headerBar.frame.maxY
        searchContainer.frame = CGRect(x: 0, y: searchY, width: w, height: 48)
        searchBar.frame = CGRect(x: 8, y: 2, width: w - 16, height: 44)
        searchBottomLine.frame = CGRect(x: 0, y: 48 - Theme.hairline, width: w, height: Theme.hairline)

        let tableY = searchContainer.frame.maxY
        tableView.frame = CGRect(x: 0, y: tableY, width: w, height: max(0, h - tableY))
    }

    // MARK: 数据加载

    private func loadPlaylists() {
        hasRequestedPlaylists = true
        _ = SubsonicAPI.shared.getPlaylists { [weak self] result in
            guard let self = self else { return }
            self.tableView.refreshControl?.endRefreshing()
            if case .success(let list) = result {
                self.playlists = list
                self.tableView.reloadSections(IndexSet(integer: 1), with: .none)
                self.select(self.currentSelection, notify: false)
            }
        }
    }

    @objc private func pullToRefresh() {
        loadPlaylists()
    }

    @objc private func serverConfigChanged() {
        hasRequestedPlaylists = false
        playlists = []
        loadPlaylists()
    }

    // MARK: 外部状态同步

    func select(_ selection: SidebarSelection, notify: Bool) {
        currentSelection = selection
        tableView.indexPathsForSelectedRows?.forEach { tableView.deselectRow(at: $0, animated: false) }

        var target: IndexPath?
        switch selection {
        case .recentlyAdded: target = IndexPath(row: 0, section: 0)
        case .favorites: target = IndexPath(row: 1, section: 0)
        case .artists: target = IndexPath(row: 2, section: 0)
        case .albums: target = IndexPath(row: 3, section: 0)
        case .songs: target = IndexPath(row: 4, section: 0)
        case .playlist(let p):
            if let row = playlists.firstIndex(where: { $0.id == p.id }) {
                target = IndexPath(row: row, section: 1)
            }
        case .settings:
            target = nil
        }
        if let ip = target {
            tableView.selectRow(at: ip, animated: false, scrollPosition: .none)
        }
        if notify {
            onSelect?(selection)
        }
    }

    // MARK: UITableView

    func numberOfSections(in tableView: UITableView) -> Int { return 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return libraryItems.count }
        return playlists.isEmpty ? 1 : playlists.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        return section == 0 ? "资料库" : "歌单"
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let container = UIView()
        container.backgroundColor = Theme.sidebarBackground
        let w = tableView.bounds.width
        let label = UILabel(frame: CGRect(x: 16, y: 8, width: max(0, w - 64), height: 22))
        label.autoresizingMask = [.flexibleWidth]
        label.text = section == 0 ? "资料库" : "歌单"
        label.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        label.textColor = Theme.secondaryText
        container.addSubview(label)
        if section == 1 {
            let addBtn = UIButton(type: .custom)
            addBtn.frame = CGRect(x: w - 40, y: 2, width: 32, height: 32)
            addBtn.autoresizingMask = [.flexibleLeftMargin]
            addBtn.setImage(IconFactory.image(.plus, size: 16), for: .normal)
            addBtn.tintColor = Theme.accent
            addBtn.accessibilityLabel = "新建歌单"
            addBtn.addTarget(self, action: #selector(createPlaylistTapped), for: .touchUpInside)
            container.addSubview(addBtn)
        }
        return container
    }

    @objc private func createPlaylistTapped() {
        let alert = UIAlertController(title: "新建歌单", message: nil, preferredStyle: .alert)
        alert.addTextField { f in
            f.placeholder = "输入歌单名称"
            f.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel, handler: nil))
        alert.addAction(UIAlertAction(title: "创建", style: .default) { _ in
            let name = (alert.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            SubsonicAPI.shared.createPlaylist(name: name) { res in
                switch res {
                case .success: Toast.show("已创建歌单“\(name)”")
                case .failure: Toast.show("创建歌单失败")
                }
            }
        })
        present(alert, animated: true, completion: nil)
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        return 36
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        return section == 0 ? 8 : Theme.hairline
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! SidebarRowCell
        if indexPath.section == 0 {
            let item = libraryItems[indexPath.row]
            cell.configure(title: item.title, icon: item.icon, coverID: nil, interactive: true)
        } else if playlists.isEmpty {
            cell.configure(title: SubsonicAPI.shared.isConfigured ? "暂无歌单" : "请先在设置中连接服务器", icon: .playlist, coverID: nil, interactive: false)
        } else {
            let pl = playlists[indexPath.row]
            cell.configure(title: pl.name, icon: .playlist, coverID: pl.coverArt, interactive: true)
        }
        return cell
    }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        if indexPath.section == 1 && playlists.isEmpty { return nil }
        return indexPath
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        searchBar.text = ""
        searchBar.resignFirstResponder()
        searchWorkItem?.cancel()
        onSearch?("")

        let sel: SidebarSelection
        if indexPath.section == 0 {
            sel = libraryItems[indexPath.row].sel
        } else if !playlists.isEmpty {
            sel = .playlist(playlists[indexPath.row])
        } else {
            return
        }
        currentSelection = sel
        select(sel, notify: true)
    }

    @objc private func settingsTapped() {
        searchBar.resignFirstResponder()
        onSelect?(.settings)
    }

    // MARK: UISearchBar（300ms DispatchWorkItem 防抖，取消前序任务）

    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        searchWorkItem?.cancel()
        let trimmed = searchText.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            tableView.indexPathsForSelectedRows?.forEach { tableView.deselectRow(at: $0, animated: false) }
            onSearch?("")
            return
        }
        scheduleSearch()
    }

    func focusSearch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.searchBar.becomeFirstResponder() }
    }

    private func scheduleSearch() {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.searchBar.mmIsComposing { self.scheduleSearch(); return }
            let q = self.searchBar.text ?? ""
            self.tableView.indexPathsForSelectedRows?.forEach { self.tableView.deselectRow(at: $0, animated: false) }
            self.onSearch?(q)
        }
        searchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        searchWorkItem?.cancel()
        searchBar.resignFirstResponder()
        RecentSearchStore.add(searchBar.text ?? "")
        onSearch?(searchBar.text ?? "")
    }

    func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
        searchWorkItem?.cancel()
        searchBar.text = ""
        searchBar.resignFirstResponder()
        onSearch?("")
        select(currentSelection, notify: false)
    }
}

// MARK: - 边栏行单元格（手算 frame，选中态浅红底 + 红字）

private final class SidebarRowCell: UITableViewCell {
    private let pillBg = UIView()
    private let iconView = UIImageView()
    private let thumbView = CoverImageView()
    private let titleLabel = UILabel()
    private var hasThumb = false
    private var isInteractiveRow = true

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        pillBg.layer.cornerRadius = 8
        pillBg.backgroundColor = .clear
        contentView.addSubview(pillBg)

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = Theme.accent
        contentView.addSubview(iconView)

        thumbView.isHidden = true
        contentView.addSubview(thumbView)

        titleLabel.font = UIFont.systemFont(ofSize: 16)
        titleLabel.textColor = Theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(title: String, icon: IconFactory.Kind, coverID: String?, interactive: Bool = true) {
        titleLabel.text = title
        isInteractiveRow = interactive
        hasThumb = (coverID != nil)
        if let cid = coverID {
            iconView.isHidden = true
            thumbView.isHidden = false
            // 列表缩略图：88px 下采样 + 4pt 预绘圆角（规范 3.4）
            thumbView.setCover(coverArtID: cid, pixelSize: 88, radius: Theme.thumbRadius, serverSize: 150)
        } else {
            thumbView.cancelLoad()
            thumbView.isHidden = true
            iconView.isHidden = false
            iconView.image = IconFactory.image(icon, size: 22)
            iconView.tintColor = interactive ? Theme.accent : Theme.iconSecondary
        }
        updateAppearance(isHighlighted: isHighlighted)
        setNeedsLayout()
    }

    override func setSelected(_ selected: Bool, animated: Bool) {
        super.setSelected(selected, animated: animated)
        updateAppearance(isHighlighted: isHighlighted)
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        updateAppearance(isHighlighted: highlighted)
    }

    private func updateAppearance(isHighlighted: Bool) {
        if !isInteractiveRow {
            pillBg.backgroundColor = .clear
            titleLabel.textColor = Theme.secondaryText
            titleLabel.font = UIFont.systemFont(ofSize: 16)
            return
        }
        if isSelected {
            pillBg.backgroundColor = Theme.accentSoft
            titleLabel.textColor = Theme.accent
            titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)
        } else if isHighlighted {
            pillBg.backgroundColor = UIColor(white: 0.90, alpha: 1.0)
            titleLabel.textColor = Theme.primaryText
            titleLabel.font = UIFont.systemFont(ofSize: 16)
        } else {
            pillBg.backgroundColor = .clear
            titleLabel.textColor = Theme.primaryText
            titleLabel.font = UIFont.systemFont(ofSize: 16)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height, w = bounds.width
        pillBg.frame = CGRect(x: 10, y: 2, width: max(0, w - 20), height: max(0, h - 4))
        if hasThumb {
            thumbView.frame = CGRect(x: 18, y: (h - 28) / 2, width: 28, height: 28)
        } else {
            iconView.frame = CGRect(x: 21, y: (h - 22) / 2, width: 22, height: 22)
        }
        titleLabel.frame = CGRect(x: 56, y: 0, width: max(0, w - 56 - 18), height: h)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbView.cancelLoad()
        hasThumb = false
    }
}

// MARK: - 边栏底部常驻“设置”按钮条

private final class SidebarSettingsBar: UIControl {
    private let iconView = UIImageView()
    private let label = UILabel()
    private let chevron = UIImageView()
    private let topLine = Theme.makeHairlineView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        iconView.image = IconFactory.image(.settings, size: 22)
        iconView.tintColor = Theme.accent
        iconView.contentMode = .scaleAspectFit
        label.text = "设置"
        label.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        chevron.image = IconFactory.image(.chevron, size: 14)
        chevron.tintColor = Theme.chevronGray
        chevron.contentMode = .scaleAspectFit

        addSubview(topLine)
        addSubview(iconView)
        addSubview(label)
        addSubview(chevron)
        backgroundColor = Theme.sidebarBackground
    }

    convenience init() {
        self.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? UIColor(white: 0.92, alpha: 1) : Theme.sidebarBackground }
    }

    override var isSelected: Bool {
        didSet {
            label.textColor = isSelected ? Theme.accent : Theme.primaryText
            backgroundColor = isSelected ? UIColor(red: 0xFA / 255.0, green: 0x2D / 255.0, blue: 0x48 / 255.0, alpha: 0.10) : Theme.sidebarBackground
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height, w = bounds.width
        topLine.frame = CGRect(x: 0, y: 0, width: w, height: Theme.hairline)
        iconView.frame = CGRect(x: 16, y: (h - 22) / 2, width: 22, height: 22)
        label.frame = CGRect(x: 50, y: 0, width: w - 50 - 36, height: h)
        chevron.frame = CGRect(x: w - 26, y: (h - 14) / 2, width: 14, height: 14)
    }
}
