import UIKit

// MARK: - 根容器控制器：iPhone 4-Tab + 58pt 通栏播放条；iPad SplitView + 60pt 全宽播放条

final class MainContainerController: UIViewController, UISplitViewControllerDelegate, UINavigationControllerDelegate {
    private let isPad = UIDevice.current.userInterfaceIdiom == .pad
    private var miniPlayerHeight: CGFloat { return isPad ? 60 : 58 }

    private lazy var miniPlayer = MiniPlayerView(style: isPad ? .pad : .phone)
    private lazy var sheetTransitioner = SheetTransitionDelegate()

    // iPhone 容器
    private var embeddedTabBarController: UITabBarController?
    private var tabNavControllers: [UINavigationController] = []
    private let tabBarTopLine = Theme.makeHairlineView()

    // iPad 容器
    private var splitVC: UISplitViewController?
    private weak var sidebar: iPadSidebarController?
    private weak var detailNav: UINavigationController?
    private let sidebarEdgeLine = Theme.makeHairlineView()
    private var currentSidebarSelection: SidebarSelection = .recentlyAdded
    private var appliedCollapsedState: Bool?
    private var didCheckInitialConfig = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        miniPlayer.isHidden = (AudioEngine.shared.currentSong == nil)
        miniPlayer.onTap = { [weak self] in self?.presentPlayerSheet() }

        if isPad {
            setupPad()
        } else {
            setupPhone()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(playbackDidChange),
                                               name: .mmPlaybackChanged, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !didCheckInitialConfig {
            didCheckInitialConfig = true
            if !SubsonicAPI.shared.isConfigured {
                presentSettings()
            }
        }
    }

    // MARK: iPhone：3 个标签（资料库 / 歌单 / 搜索）+ 紧贴 UITabBar 上方的 58pt 通栏 MiniPlayer

    private func setupPhone() {
        let libraryVC = LibraryViewController(mode: .home)
        libraryVC.title = "资料库"
        libraryVC.navigationItem.largeTitleDisplayMode = .never
        libraryVC.onOpenSettings = { [weak self] in self?.presentSettings() }

        let playlistsVC = PlaylistsViewController()
        playlistsVC.title = "歌单"
        playlistsVC.navigationItem.largeTitleDisplayMode = .always

        let searchVC = SearchViewController(embedsSearchBar: true)
        searchVC.title = "搜索"
        searchVC.navigationItem.largeTitleDisplayMode = .always

        let tabBarIcons: [(normal: IconFactory.Kind, selected: IconFactory.Kind)] = [
            (.library, .libraryActive),
            (.playlist, .playlistActive),
            (.search, .searchActive)
        ]
        let titles = ["资料库", "歌单", "搜索"]
        let roots: [UIViewController] = [libraryVC, playlistsVC, searchVC]

        tabNavControllers = roots.enumerated().map { index, vc in
            let nav = UINavigationController(rootViewController: vc)
            Theme.configureNavigationBar(nav.navigationBar)
            nav.navigationBar.prefersLargeTitles = true
            let item = UITabBarItem(
                title: titles[index],
                image: IconFactory.image(tabBarIcons[index].normal, size: 24),
                selectedImage: IconFactory.image(tabBarIcons[index].selected, size: 24)
            )
            item.tag = index
            nav.tabBarItem = item
            // 子控制器自身设置 bottom 安全区（iOS 12 上设在 UINavigationController 不会稳定下传），并在 push 新页时同步
            nav.delegate = self
            vc.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: miniPlayer.isHidden ? 0 : miniPlayerHeight, right: 0)
            return nav
        }

        let tbc = UITabBarController()
        tbc.viewControllers = tabNavControllers
        let tb = tbc.tabBar
        tb.isTranslucent = false
        tb.barTintColor = Theme.barBackground
        tb.backgroundColor = Theme.background
        tb.shadowImage = UIImage() // 用自绘 0.5pt 细线替代默认阴影，零模糊开销
        tb.tintColor = Theme.accent
        tb.unselectedItemTintColor = Theme.secondaryText
        tbc.selectedIndex = 0

        addChild(tbc)
        view.addSubview(tbc.view)
        tbc.didMove(toParent: self)
        embeddedTabBarController = tbc

        view.addSubview(tabBarTopLine)
        view.addSubview(miniPlayer)
    }

    func presentSettings() {
        guard presentedViewController == nil else { return }
        let settingsVC = SettingsViewController()
        settingsVC.title = "账号与设置"
        settingsVC.showsDoneButton = true
        let nav = UINavigationController(rootViewController: settingsVC)
        Theme.configureNavigationBar(nav.navigationBar)
        if isPad {
            nav.modalPresentationStyle = .formSheet
            nav.preferredContentSize = CGSize(width: 540, height: 640)
        }
        settingsVC.onSaved = { [weak self, weak nav] in
            nav?.dismiss(animated: true, completion: nil)
            if self?.isPad == false {
                self?.embeddedTabBarController?.selectedIndex = 0
            }
        }
        present(nav, animated: true, completion: nil)
    }

    // MARK: iPad：UISplitViewController（320pt 固定边栏）+ 贯穿全屏的 60pt MiniPlayer

    private func setupPad() {
        let sb = iPadSidebarController()
        let split = UISplitViewController()
        split.delegate = self
        split.preferredDisplayMode = .allVisible
        split.minimumPrimaryColumnWidth = 320
        split.maximumPrimaryColumnWidth = 320
        split.preferredPrimaryColumnWidthFraction = 320.0 / 1024.0
        split.presentsWithGesture = true

        let initialSelection: SidebarSelection = .recentlyAdded
        currentSidebarSelection = initialSelection
        let rootVC = makeDetailRoot(for: initialSelection)

        let detailNav = UINavigationController(rootViewController: rootVC)
        Theme.configureNavigationBar(detailNav.navigationBar)
        detailNav.navigationBar.prefersLargeTitles = true

        split.viewControllers = [sb, detailNav]
        addChild(split)
        view.addSubview(split.view)
        split.didMove(toParent: self)

        sidebar = sb
        self.splitVC = split
        self.detailNav = detailNav

        sb.onSelect = { [weak self] sel in
            if sel == .settings {
                self?.presentSettings()
            } else {
                self?.handleSidebarSelection(sel)
            }
        }
        sb.onSearch = { [weak self] query in
            self?.handleSidebarSearch(query)
        }
        sb.select(initialSelection, notify: false)

        view.addSubview(sidebarEdgeLine)
        view.addSubview(miniPlayer)
    }

    private func makeDetailRoot(for sel: SidebarSelection) -> UIViewController {
        let vc: UIViewController
        switch sel {
        case .recentlyAdded:
            let v = LibraryViewController(mode: .recentlyAdded)
            v.title = "最近添加"
            v.navigationItem.largeTitleDisplayMode = .always
            vc = v
        case .favorites:
            let v = SongListViewController(starredTitle: "我喜欢")
            v.title = "我喜欢"
            v.navigationItem.largeTitleDisplayMode = .never
            vc = v
        case .artists:
            let v = LibraryViewController(mode: .artists)
            v.title = "艺人"
            v.navigationItem.largeTitleDisplayMode = .always
            vc = v
        case .albums:
            let v = LibraryViewController(mode: .albums)
            v.title = "专辑"
            v.navigationItem.largeTitleDisplayMode = .always
            vc = v
        case .songs:
            let v = SongListViewController(randomSongsTitle: "歌曲")
            v.title = "歌曲"
            v.navigationItem.largeTitleDisplayMode = .always
            vc = v
        case .playlist(let p):
            let v = SongListViewController(playlist: p)
            v.title = p.name
            v.navigationItem.largeTitleDisplayMode = .never
            vc = v
        case .settings:
            let v = SettingsViewController()
            v.title = "设置"
            v.navigationItem.largeTitleDisplayMode = .never
            v.onSaved = { [weak self] in self?.switchSidebarToRecentlyAdded() }
            vc = v
        }
        return vc
    }

    private func handleSidebarSelection(_ sel: SidebarSelection) {
        currentSidebarSelection = sel
        sidebar?.select(sel, notify: false)
        guard let nav = detailNav else { return }
        nav.setViewControllers([makeDetailRoot(for: sel)], animated: false)
        appliedCollapsedState = nil // 强制刷新根页面的抽屉按钮
        if let split = splitVC, split.isCollapsed {
            split.preferredDisplayMode = .primaryHidden
        }
        view.setNeedsLayout()
    }

    private func handleSidebarSearch(_ rawQuery: String) {
        guard let nav = detailNav else { return }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            if nav.topViewController is SearchViewController {
                nav.setViewControllers([makeDetailRoot(for: currentSidebarSelection)], animated: false)
                appliedCollapsedState = nil
            }
            sidebar?.select(currentSidebarSelection, notify: false)
            return
        }
        // 已在搜索页则原地更新关键词，避免反复 push 堆积视图控制器
        if let existing = nav.viewControllers.compactMap({ $0 as? SearchViewController }).first {
            if nav.topViewController !== existing {
                _ = nav.popToViewController(existing, animated: false)
            }
            existing.updateQuery(query)
            return
        }
        let vc = SearchViewController(embedsSearchBar: false, initialQuery: query)
        vc.title = "搜索"
        vc.navigationItem.largeTitleDisplayMode = .never
        nav.setViewControllers([vc], animated: false)
        appliedCollapsedState = nil
        if let split = splitVC, split.isCollapsed {
            split.preferredDisplayMode = .primaryHidden
        }
    }

    private func switchSidebarToRecentlyAdded() {
        sidebar?.select(.recentlyAdded, notify: true)
    }

    // MARK: 生命周期布局（全部手算 frame）

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width, h = view.bounds.height

        if isPad {
            let splitH = h - (miniPlayer.isHidden ? 0 : miniPlayerHeight)
            if let split = splitVC {
                split.view.frame = CGRect(x: 0, y: 0, width: w, height: splitH)
                let masterVisible = !split.isCollapsed && split.displayMode != .primaryHidden
                sidebarEdgeLine.isHidden = !masterVisible
                sidebarEdgeLine.frame = CGRect(x: split.primaryColumnWidth - Theme.hairline, y: 0,
                                               width: Theme.hairline, height: splitH)
            }
            miniPlayer.frame = CGRect(x: 0, y: h - miniPlayerHeight, width: w, height: miniPlayerHeight)

            // 窄屏 Split View 折叠为抽屉模式时，在右侧根页面导航栏提供原生菜单按钮
            if let split = splitVC, split.isCollapsed != appliedCollapsedState {
                appliedCollapsedState = split.isCollapsed
                detailNav?.viewControllers.first?.navigationItem.leftBarButtonItem =
                    split.isCollapsed ? split.displayModeButtonItem : nil
            }
        } else {
            if let tbc = embeddedTabBarController {
                if tbc.view.frame != view.bounds {
                    tbc.view.frame = view.bounds
                }
                tbc.view.layoutIfNeeded()
                let tabMinY = tbc.tabBar.frame.minY
                tabBarTopLine.frame = CGRect(x: 0, y: tabMinY - Theme.hairline, width: w, height: Theme.hairline)
                miniPlayer.frame = CGRect(x: 0, y: tabMinY - miniPlayerHeight, width: w, height: miniPlayerHeight)
            }
        }
        view.bringSubviewToFront(miniPlayer)
    }

    override func viewWillTransition(to size: CGSize, with transitionCoordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: transitionCoordinator)
        _ = transitionCoordinator.animate(alongsideTransition: { [weak self] _ in
            self?.view.setNeedsLayout()
            self?.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            self?.appliedCollapsedState = nil
            self?.view.setNeedsLayout()
        })
    }

    // MARK: 状态同步与播放卡片弹出

    @objc private func playbackDidChange() {
        let shouldShowMini = (AudioEngine.shared.currentSong != nil)
        if miniPlayer.isHidden == shouldShowMini {
            miniPlayer.isHidden = !shouldShowMini
            if !isPad {
                let inset = shouldShowMini ? miniPlayerHeight : 0
                for nav in tabNavControllers {
                    for child in nav.viewControllers {
                        child.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: inset, right: 0)
                    }
                }
            }
            view.setNeedsLayout()
        }
        miniPlayer.refresh()
    }

    func navigationController(_ navigationController: UINavigationController,
                              willShow viewController: UIViewController, animated: Bool) {
        if !isPad {
            let inset = miniPlayer.isHidden ? 0 : miniPlayerHeight
            viewController.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 0, bottom: inset, right: 0)
        }
    }

    func splitViewController(_ splitViewController: UISplitViewController,
                             collapseSecondary secondaryViewController: UIViewController,
                             onto primaryViewController: UIViewController) -> Bool {
        // 折叠时保留右侧详情区在屏幕内，左侧边栏收起为抽屉菜单（规范 3.3.1）
        return false
    }

    private func presentPlayerSheet() {
        guard AudioEngine.shared.currentSong != nil, presentedViewController == nil else { return }
        let player = PlayerSheetController()
        if isPad {
            // iPad 原生居中卡片 .formSheet（约 540×620pt），直接复用 260pt 封面与 520px 图
            player.modalPresentationStyle = .formSheet
            player.preferredContentSize = CGSize(width: 540, height: 620)
        } else {
            player.modalPresentationStyle = .custom
            player.transitioningDelegate = sheetTransitioner
        }
        present(player, animated: true, completion: nil)
    }
}

// MARK: - 通栏迷你播放条（97% 纯色背景 + 0.5pt 顶部分割线，零毛玻璃）

final class MiniPlayerView: UIView, UIGestureRecognizerDelegate {
    enum Style { case phone, pad }

    var onTap: (() -> Void)?

    private let styleType: Style
    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let playButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)
    private let prevButton = UIButton(type: .custom)
    private let topLine = Theme.makeHairlineView()
    private let progressTrack = UIView()
    private let progressFill = UIView()
    private var lastSongID: String?
    private var lastProgressWidth: CGFloat = -1

    init(style: Style) {
        self.styleType = style
        super.init(frame: .zero)
        backgroundColor = Theme.barBackground
        isOpaque = true

        addSubview(topLine)
        addSubview(coverView)
        addSubview(titleLabel)
        addSubview(playButton)
        addSubview(nextButton)

        if style == .pad {
            addSubview(artistLabel)
            addSubview(prevButton)
            prevButton.setImage(IconFactory.image(.prevDouble, size: 26), for: .normal)
            prevButton.tintColor = .black
            prevButton.addTarget(self, action: #selector(prevTapped), for: .touchUpInside)
            artistLabel.font = UIFont.systemFont(ofSize: 13)
            artistLabel.textColor = Theme.secondaryText
            titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        } else {
            titleLabel.font = UIFont.systemFont(ofSize: 15, weight: .medium)
        }
        prevButton.isHidden = (style != .pad)
        artistLabel.isHidden = (style != .pad)

        titleLabel.textColor = Theme.primaryText
        titleLabel.lineBreakMode = .byTruncatingTail

        playButton.tintColor = .black // 规范：纯黑播放控制图标
        nextButton.tintColor = .black
        playButton.setImage(IconFactory.image(.play, size: 28), for: .normal)
        nextButton.setImage(IconFactory.image(.nextDouble, size: 26), for: .normal)
        playButton.addTarget(self, action: #selector(playTapped), for: .touchUpInside)
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)

        progressTrack.backgroundColor = Theme.separator
        progressFill.backgroundColor = Theme.accent
        addSubview(progressTrack)
        addSubview(progressFill)

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(self, selector: #selector(handleTick),
                                               name: .mmProgressTick, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !(touch.view is UIControl)
    }

    @objc private func tapped() { onTap?() }
    @objc private func playTapped() { Haptic.light(); AudioEngine.shared.togglePlayPause() }
    @objc private func nextTapped() { Haptic.light(); AudioEngine.shared.next(userInitiated: true) }
    @objc private func prevTapped() { Haptic.light(); AudioEngine.shared.previous() }
    @objc private func handleTick() { updateProgress() }

    func refresh() {
        let engine = AudioEngine.shared
        let song = engine.currentSong
        titleLabel.text = song?.title ?? "未在播放"
        if styleType == .pad {
            artistLabel.text = song?.artist ?? ""
        }
        if song?.id != lastSongID {
            lastSongID = song?.id
            if let s = song {
                coverView.setCover(coverArtID: s.coverArt, pixelSize: 88, radius: 4, serverSize: 150)
            } else {
                coverView.cancelLoad()
                coverView.image = ImageDownsampler.shared.placeholder(radius: 4, side: 46)
            }
        }
        playButton.setImage(IconFactory.image(engine.isPlaying ? .pause : .play, size: 28), for: .normal)
        updateProgress()
    }

    private func updateProgress() {
        let w = bounds.width, h = bounds.height
        guard w > 0 else { return }
        let dur = AudioEngine.shared.duration
        let ratio = dur > 0 ? CGFloat(AudioEngine.shared.currentTime / dur) : 0
        let newW = max(0, min(w, w * ratio))
        if abs(newW - lastProgressWidth) >= 0.5 {
            lastProgressWidth = newW
            let barH: CGFloat = 2
            progressFill.frame = CGRect(x: 0, y: h - barH, width: newW, height: barH)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        let barH: CGFloat = 2
        topLine.frame = CGRect(x: 0, y: 0, width: w, height: Theme.hairline)
        progressTrack.frame = CGRect(x: 0, y: h - barH, width: w, height: barH)

        let nextX = w - 8 - 44
        nextButton.frame = CGRect(x: nextX, y: (h - 44) / 2, width: 44, height: 44)
        playButton.frame = CGRect(x: nextX - 4 - 44, y: (h - 44) / 2, width: 44, height: 44)

        if styleType == .pad {
            prevButton.frame = CGRect(x: playButton.frame.minX - 8 - 44, y: (h - 44) / 2, width: 44, height: 44)
            coverView.frame = CGRect(x: 16, y: (h - 46) / 2, width: 46, height: 46)
            let textX: CGFloat = 74
            let textW = max(0, prevButton.frame.minX - 12 - textX)
            titleLabel.frame = CGRect(x: textX, y: 11, width: textW, height: 22)
            artistLabel.frame = CGRect(x: textX, y: 32, width: textW, height: 18)
        } else {
            coverView.frame = CGRect(x: 12, y: (h - 44) / 2, width: 44, height: 44)
            let textX: CGFloat = 66
            let textW = max(0, playButton.frame.minX - 8 - textX)
            titleLabel.frame = CGRect(x: textX, y: 0, width: textW, height: h - 2)
        }
        lastProgressWidth = -1
        updateProgress()
    }
}

// MARK: - 账号与设置页（自定义名字与头像、服务器配置、ping 连通测试、流音质切换、缓存清理）

final class SettingsViewController: UITableViewController, UITextFieldDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    var onSaved: (() -> Void)?
    var showsDoneButton: Bool = false

    private let profileNameField = UITextField()
    private let serverField = UITextField()
    private let userField = UITextField()
    private let passField = UITextField()
    private let avatarPreview = ProfileAvatarButton(diameter: 56)

    private var isTesting = false
    private var statusText = SubsonicAPI.shared.isConfigured ? "已配置服务器（可点击测试验证）" : "尚未配置服务器"
    private var statusColor: UIColor = Theme.secondaryText

    init() {
        super.init(style: .grouped)
        title = "账号与设置"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background
        tableView.backgroundColor = Theme.sidebarBackground
        tableView.rowHeight = 50
        tableView.estimatedRowHeight = 0
        tableView.estimatedSectionHeaderHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.keyboardDismissMode = .onDrag
        tableView.tableFooterView = UIView(frame: .zero)

        if let bar = navigationController?.navigationBar {
            Theme.configureNavigationBar(bar)
        }
        if showsDoneButton {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: "完成", style: .done,
                                                                target: self, action: #selector(doneTapped))
        }

        profileNameField.text = UserProfileStore.shared.displayName
        profileNameField.placeholder = "自定义名字"
        profileNameField.font = UIFont.systemFont(ofSize: 16, weight: .medium)
        profileNameField.textColor = Theme.primaryText
        profileNameField.backgroundColor = Theme.buttonBackground
        profileNameField.layer.cornerRadius = 8
        profileNameField.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 10, height: 1))
        profileNameField.leftViewMode = .always
        profileNameField.returnKeyType = .done
        profileNameField.delegate = self
        profileNameField.tag = 0
        profileNameField.addTarget(self, action: #selector(profileNameChanged), for: .editingChanged)

        avatarPreview.addTarget(self, action: #selector(pickAvatarPhoto), for: .touchUpInside)

        serverField.text = SubsonicAPI.shared.serverURL
        userField.text = SubsonicAPI.shared.username
        passField.text = SubsonicAPI.shared.password

        configureField(serverField, tag: 1, placeholder: "http://192.168.1.100:4533", secure: false)
        configureField(userField, tag: 2, placeholder: "用户名", secure: false)
        configureField(passField, tag: 3, placeholder: "密码", secure: true)
    }

    @objc private func doneTapped() {
        view.endEditing(true)
        dismiss(animated: true, completion: nil)
    }

    @objc private func profileNameChanged() {
        UserProfileStore.shared.displayName = profileNameField.text ?? ""
    }

    @objc private func swatchTapped(_ sender: UIButton) {
        UserProfileStore.shared.clearAvatarImage()
        UserProfileStore.shared.colorIndex = sender.tag
        tableView.reloadRows(at: [IndexPath(row: 0, section: 0)], with: .none)
    }

    @objc private func pickAvatarPhoto() {
        guard UIImagePickerController.isSourceTypeAvailable(.photoLibrary) else { return }
        let picker = UIImagePickerController()
        picker.sourceType = .photoLibrary
        picker.allowsEditing = true
        picker.delegate = self
        present(picker, animated: true, completion: nil)
    }

    func imagePickerController(_ picker: UIImagePickerController,
                               didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true, completion: nil)
        if let img = (info[.editedImage] ?? info[.originalImage]) as? UIImage {
            UserProfileStore.shared.saveAvatarImage(img)
            avatarPreview.refresh()
        }
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true, completion: nil)
    }

    private func configureField(_ field: UITextField, tag: Int, placeholder: String, secure: Bool) {
        field.tag = tag
        field.placeholder = placeholder
        field.isSecureTextEntry = secure
        field.delegate = self
        field.font = UIFont.systemFont(ofSize: 15)
        field.textAlignment = .right
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.keyboardType = tag == 1 ? .URL : .default
        field.returnKeyType = tag == 3 ? .done : .next
    }

    private func inputCell(_ field: UITextField, label: String) -> UITableViewCell {
        let cell = SettingsInputCell(label: label, field: field)
        return cell
    }

    private func makeProfileCell() -> UITableViewCell {
        let cell = SettingsProfileCell(
            avatarView: avatarPreview,
            nameField: profileNameField,
            selectedIndex: UserProfileStore.shared.colorIndex,
            hasPhoto: UserProfileStore.shared.avatarImage() != nil,
            target: self,
            swatchAction: #selector(swatchTapped(_:)),
            photoAction: #selector(pickAvatarPhoto)
        )
        return cell
    }

    override func numberOfSections(in tableView: UITableView) -> Int { return 5 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0: return 1
        case 1: return 3
        case 2: return 2
        case 3: return AudioQuality.allCases.count
        default: return 1
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return "个人资料（显示在资料库右上角）"
        case 1: return "Navidrome 服务器"
        case 3: return "流媒体音质"
        case 4: return "存储"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 1: return "支持局域网 http:// 与公网 https://，可直接填 IP:端口，自动补全 http://。"
        case 3: return "音质切换将在下一次播放歌曲时生效，由 Navidrome 服务端实时转码。"
        case 4: return "内存图片缓存上限 8MB / 100 张；磁盘缩略图缓存超过 50MB 时自动清理至 30MB 以下。"
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell: UITableViewCell
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            return makeProfileCell()
        case (1, 0):
            return inputCell(serverField, label: "服务器")
        case (1, 1):
            return inputCell(userField, label: "用户名")
        case (1, 2):
            return inputCell(passField, label: "密码")
        case (2, 0):
            cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.textLabel?.text = isTesting ? "正在验证连接..." : "测试并保存连接"
            cell.textLabel?.textColor = isTesting ? Theme.secondaryText : Theme.accent
            cell.textLabel?.textAlignment = .center
            cell.textLabel?.font = UIFont.systemFont(ofSize: 16, weight: .medium)
            if isTesting {
                let spinner = UIActivityIndicatorView(style: .gray)
                spinner.startAnimating()
                cell.accessoryView = spinner
            } else {
                cell.accessoryView = nil
            }
        case (2, 1):
            cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
            cell.textLabel?.text = "连接状态"
            cell.textLabel?.font = UIFont.systemFont(ofSize: 15)
            cell.detailTextLabel?.text = statusText
            cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 13)
            cell.detailTextLabel?.textColor = statusColor
            cell.detailTextLabel?.numberOfLines = 2
            cell.detailTextLabel?.lineBreakMode = .byWordWrapping
            cell.selectionStyle = .none
            cell.accessoryView = nil
            cell.textLabel?.setContentCompressionResistancePriority(.required, for: .horizontal)
        case (3, _):
            let q = AudioQuality.allCases[indexPath.row]
            cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.textLabel?.text = q.title
            cell.textLabel?.font = UIFont.systemFont(ofSize: 16)
            cell.detailTextLabel?.text = q.detail
            cell.detailTextLabel?.font = UIFont.systemFont(ofSize: 12)
            cell.detailTextLabel?.textColor = Theme.secondaryText
            cell.tintColor = Theme.accent
            cell.accessoryType = SubsonicAPI.shared.quality == q ? .checkmark : .none
        default:
            cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.textLabel?.text = "清除封面与接口缓存"
            cell.textLabel?.font = UIFont.systemFont(ofSize: 16)
            cell.textLabel?.textColor = Theme.primaryText
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if indexPath.section == 0 { return 132 }
        if indexPath.section == 3 { return 56 }
        if indexPath.section == 2 && indexPath.row == 1 { return 64 }
        return 50
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.section {
        case 2 where indexPath.row == 0:
            runConnectionTest()
        case 3:
            SubsonicAPI.shared.setQuality(AudioQuality.allCases[indexPath.row])
            tableView.reloadSections(IndexSet(integer: 3), with: .fade)
        case 4:
            ImageDownsampler.shared.clearAllCaches()
            SubsonicAPI.shared.session.configuration.urlCache?.removeAllCachedResponses()
            statusText = "缓存已清理"
            statusColor = Theme.secondaryText
            tableView.reloadRows(at: [IndexPath(row: 1, section: 2)], with: .none)
        default:
            break
        }
    }

    private func runConnectionTest() {
        guard !isTesting else { return }
        view.endEditing(true)
        isTesting = true
        statusText = "正在发送 /rest/ping 请求..."
        statusColor = Theme.secondaryText
        tableView.reloadRows(at: [IndexPath(row: 0, section: 2), IndexPath(row: 1, section: 2)], with: .none)

        SubsonicAPI.shared.testAndSave(server: serverField.text ?? "",
                                       username: userField.text ?? "",
                                       password: passField.text ?? "") { [weak self] result in
            guard let self = self else { return }
            self.isTesting = false
            switch result {
            case .success(let version):
                self.statusText = "连接成功 · 协议 v\(version)"
                self.statusColor = UIColor(red: 0.18, green: 0.72, blue: 0.30, alpha: 1.0)
                self.tableView.reloadRows(at: [IndexPath(row: 0, section: 2), IndexPath(row: 1, section: 2)], with: .none)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.onSaved?()
                }
            case .failure(let error):
                self.statusText = error.localizedDescription
                self.statusColor = Theme.accent
                self.tableView.reloadRows(at: [IndexPath(row: 0, section: 2), IndexPath(row: 1, section: 2)], with: .none)
            }
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField.tag == 0 {
            textField.resignFirstResponder()
        } else if textField.tag == 1 {
            userField.becomeFirstResponder()
        } else if textField.tag == 2 {
            passField.becomeFirstResponder()
        } else {
            textField.resignFirstResponder()
            runConnectionTest()
        }
        return true
    }
}

// MARK: - 设置页专用自适应 Cell（在 layoutSubviews 用真实 contentView.bounds 布局，避免 320→375pt 缩放越界遮挡）

private final class SettingsInputCell: UITableViewCell {
    private let leftLabel = UILabel()
    private weak var field: UITextField?

    init(label: String, field: UITextField) {
        self.field = field
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        leftLabel.text = label
        leftLabel.font = UIFont.systemFont(ofSize: 16)
        leftLabel.textColor = Theme.primaryText
        contentView.addSubview(leftLabel)
        field.autoresizingMask = []
        contentView.addSubview(field)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        leftLabel.frame = CGRect(x: 16, y: 0, width: 72, height: h)
        let fieldX: CGFloat = 94
        field?.frame = CGRect(x: fieldX, y: (h - 32) / 2, width: max(80, w - fieldX - 16), height: 32)
    }
}

private final class SettingsProfileCell: UITableViewCell {
    private weak var avatarView: UIView?
    private weak var nameField: UITextField?
    private let hintLabel = UILabel()
    private var swatches: [UIButton] = []
    private let photoButton = UIButton(type: .system)

    init(avatarView: UIView, nameField: UITextField, selectedIndex: Int, hasPhoto: Bool,
         target: Any?, swatchAction: Selector, photoAction: Selector) {
        self.avatarView = avatarView
        self.nameField = nameField
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none

        hintLabel.text = "自定义名字"
        hintLabel.font = UIFont.systemFont(ofSize: 12)
        hintLabel.textColor = Theme.secondaryText

        nameField.autoresizingMask = []
        contentView.addSubview(avatarView)
        contentView.addSubview(hintLabel)
        contentView.addSubview(nameField)

        for (i, c) in UserProfileStore.presetColors.enumerated() {
            let btn = UIButton(type: .custom)
            btn.tag = i
            btn.backgroundColor = c
            btn.layer.cornerRadius = 13
            if !hasPhoto && i == selectedIndex {
                btn.layer.borderWidth = 2.5
                btn.layer.borderColor = Theme.primaryText.cgColor
            }
            btn.addTarget(target, action: swatchAction, for: .touchUpInside)
            swatches.append(btn)
            contentView.addSubview(btn)
        }

        photoButton.setTitle("选择照片", for: .normal)
        photoButton.setTitleColor(Theme.accent, for: .normal)
        photoButton.titleLabel?.font = UIFont.systemFont(ofSize: 14, weight: .medium)
        photoButton.contentHorizontalAlignment = .right
        photoButton.addTarget(target, action: photoAction, for: .touchUpInside)
        contentView.addSubview(photoButton)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        avatarView?.frame = CGRect(x: 20, y: 16, width: 56, height: 56)
        hintLabel.frame = CGRect(x: 90, y: 14, width: max(80, w - 110), height: 16)
        nameField?.frame = CGRect(x: 90, y: 34, width: max(80, w - 110), height: 36)

        // 颜色圆点留足左右与底部边距（左起 24pt，间距 36pt，底部留 18pt）
        for (i, btn) in swatches.enumerated() {
            btn.frame = CGRect(x: 24 + CGFloat(i) * 36, y: 88, width: 26, height: 26)
        }
        photoButton.frame = CGRect(x: w - 20 - 80, y: 84, width: 80, height: 34)
    }
}
