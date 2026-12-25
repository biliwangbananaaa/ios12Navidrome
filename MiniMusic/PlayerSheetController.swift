import UIKit
import MediaPlayer

// MARK: - 阅后即焚式播放卡片（按需创建、dismiss 即销毁）
// iPhone：底部滑出圆角卡片 + 下拉手势关闭；iPad：由外部以 .formSheet 居中弹出（540×620pt）

final class PlayerSheetController: UIViewController, UIGestureRecognizerDelegate {
    private let grabberView = UIView()
    private let grabberHitButton = UIButton(type: .custom)
    private let closeButton = UIButton(type: .custom)
    private let coverView = CoverImageView()
    private let titleLabel = UILabel()
    private let artistLabel = UILabel()
    private let slider = UISlider()
    private let currentTimeLabel = UILabel()
    private let remainingTimeLabel = UILabel()

    private let prevButton = UIButton(type: .custom)
    private let playPauseButton = UIButton(type: .custom)
    private let nextButton = UIButton(type: .custom)
    private let shuffleButton = UIButton(type: .custom)
    private let repeatButton = UIButton(type: .custom)
    private let volumeView = MPVolumeView()

    private var isScrubbing = false
    private var lastSongID: String?
    private var lastRenderedPlaying: Bool?
    private var lastShuffleState: Bool?
    private var lastRepeatMode: AudioEngine.RepeatMode?

    private lazy var panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    private var isPadFormSheet: Bool {
        return modalPresentationStyle == .formSheet || UIDevice.current.userInterfaceIdiom == .pad
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .default }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background

        // iPhone 卡片顶部圆角（仅弹窗这一个容器视图圆角，不在列表 Cell 使用）
        if modalPresentationStyle == .custom {
            view.layer.cornerRadius = 14
            view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            view.layer.masksToBounds = true
        }

        grabberView.backgroundColor = UIColor(red: 0xD1 / 255.0, green: 0xD1 / 255.0, blue: 0xD6 / 255.0, alpha: 1.0)
        grabberView.layer.cornerRadius = 2.5
        grabberView.layer.masksToBounds = false
        grabberView.isUserInteractionEnabled = false
        grabberHitButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        closeButton.setImage(IconFactory.image(.chevronDown, size: 24), for: .normal)
        closeButton.tintColor = Theme.secondaryText
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

        coverView.contentMode = .scaleAspectFill
        // 静态 shadowPath，随 coverView.transform 同步缩放，不触发离屏模糊计算
        coverView.layer.shadowColor = UIColor.black.cgColor
        coverView.layer.shadowOpacity = 0.16
        coverView.layer.shadowRadius = 10
        coverView.layer.shadowOffset = CGSize(width: 0, height: 6)

        titleLabel.font = UIFont.boldSystemFont(ofSize: 20)
        titleLabel.textColor = Theme.primaryText
        titleLabel.textAlignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail

        artistLabel.font = UIFont.systemFont(ofSize: 16)
        artistLabel.textColor = Theme.secondaryText
        artistLabel.textAlignment = .center
        artistLabel.lineBreakMode = .byTruncatingTail

        slider.minimumTrackTintColor = Theme.accent
        slider.maximumTrackTintColor = Theme.separator
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.addTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderTouchDown), for: .touchDown)
        slider.addTarget(self, action: #selector(sliderTouchUpInside), for: .touchUpInside)
        slider.addTarget(self, action: #selector(sliderTouchUpOutside), for: .touchUpOutside)

        currentTimeLabel.font = UIFont.systemFont(ofSize: 12)
        currentTimeLabel.textColor = Theme.secondaryText
        currentTimeLabel.text = "0:00"

        remainingTimeLabel.font = UIFont.systemFont(ofSize: 12)
        remainingTimeLabel.textColor = Theme.secondaryText
        remainingTimeLabel.textAlignment = .right
        remainingTimeLabel.text = "-0:00"

        for btn in [prevButton, playPauseButton, nextButton] {
            btn.tintColor = Theme.primaryText // 纯黑主控键
            btn.addTarget(self, action: #selector(transportTapped(_:)), for: .touchUpInside)
        }
        prevButton.tag = 1
        playPauseButton.tag = 2
        nextButton.tag = 3
        prevButton.setImage(IconFactory.image(.prev, size: 42), for: .normal)
        nextButton.setImage(IconFactory.image(.next, size: 42), for: .normal)

        shuffleButton.tintColor = Theme.secondaryText
        shuffleButton.addTarget(self, action: #selector(shuffleTapped), for: .touchUpInside)
        repeatButton.tintColor = Theme.secondaryText
        repeatButton.addTarget(self, action: #selector(repeatTapped), for: .touchUpInside)

        volumeView.showsVolumeSlider = true
        volumeView.showsRouteButton = true
        volumeView.tintColor = Theme.accent

        view.addSubview(grabberView)
        view.addSubview(grabberHitButton)
        view.addSubview(closeButton)
        view.addSubview(coverView)
        view.addSubview(titleLabel)
        view.addSubview(artistLabel)
        view.addSubview(slider)
        view.addSubview(currentTimeLabel)
        view.addSubview(remainingTimeLabel)
        view.addSubview(prevButton)
        view.addSubview(playPauseButton)
        view.addSubview(nextButton)
        view.addSubview(shuffleButton)
        view.addSubview(repeatButton)
        view.addSubview(volumeView)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(playbackChanged), name: .mmPlaybackChanged, object: nil)
        nc.addObserver(self, selector: #selector(progressTick), name: .mmProgressTick, object: nil)

        refreshAll(animateScale: false)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        AudioEngine.shared.setHighFrequencyProgress(true)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !isPadFormSheet, panGesture.view == nil {
            panGesture.delegate = self
            panGesture.maximumNumberOfTouches = 1
            view.addGestureRecognizer(panGesture)
        }
        // 进入页面时立即校准缩放状态（无动画）
        let target: CGFloat = AudioEngine.shared.isPlaying ? 1.0 : 0.82
        coverView.transform = CGAffineTransform(scaleX: target, y: target)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        AudioEngine.shared.setHighFrequencyProgress(false)
        // 规范 2.4：关闭即释放高清封面引用，确保 ARC 完整回收本页内存
        if isBeingDismissed || navigationController?.isBeingDismissed == true {
            coverView.cancelLoad()
            coverView.image = nil
        }
    }

    // MARK: 布局（260pt 封面；竖向空间在 620pt iPad formSheet 与 667pt iPhone 6 上均精确不重叠）

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = view.bounds.width
        let topSafe = view.safeAreaInsets.top
        let bottomLimit = view.bounds.height - view.safeAreaInsets.bottom

        let volH: CGFloat = 26
        let volY = bottomLimit - 10 - volH
        let shufH: CGFloat = 44
        let shuffleY = volY - 6 - shufH
        let transH: CGFloat = 70
        let transportY = shuffleY - 8 - transH
        let timeY = transportY - 2 - 16
        let sliderH: CGFloat = 28
        let sliderY = timeY - sliderH
        let artistY = sliderY - 4 - 20
        let titleY = artistY - 24 - 2

        let headerBottom = topSafe + 44
        let coverBottom = titleY - 24
        let coverSide = min(260, max(160, coverBottom - headerBottom)) // 规范要求 260×260pt
        let coverY = coverBottom - coverSide

        grabberView.frame = CGRect(x: (w - 36) / 2, y: topSafe + 10, width: 36, height: 5)
        grabberHitButton.frame = CGRect(x: (w - 120) / 2, y: topSafe, width: 120, height: 30)
        closeButton.frame = CGRect(x: 12, y: topSafe + 2, width: 44, height: 40)

        coverView.frame = CGRect(x: (w - coverSide) / 2, y: coverY, width: coverSide, height: coverSide)
        coverView.layer.shadowPath = UIBezierPath(roundedRect: coverView.bounds, cornerRadius: 8).cgPath

        titleLabel.frame = CGRect(x: 20, y: titleY, width: max(0, w - 40), height: 24)
        artistLabel.frame = CGRect(x: 20, y: artistY, width: max(0, w - 40), height: 20)

        slider.frame = CGRect(x: 24, y: sliderY, width: max(0, w - 48), height: sliderH)
        currentTimeLabel.frame = CGRect(x: 24, y: timeY, width: 80, height: 16)
        remainingTimeLabel.frame = CGRect(x: w - 104, y: timeY, width: 80, height: 16)

        let midY = transportY + 35
        playPauseButton.frame = CGRect(x: w / 2 - 38, y: midY - 38, width: 76, height: 76)
        prevButton.frame = CGRect(x: w / 2 - 96 - 32, y: midY - 32, width: 64, height: 64)
        nextButton.frame = CGRect(x: w / 2 + 96 - 32, y: midY - 32, width: 64, height: 64)

        shuffleButton.frame = CGRect(x: w / 2 - 88 - 22, y: shuffleY, width: 44, height: 44)
        repeatButton.frame = CGRect(x: w / 2 + 88 - 22, y: shuffleY, width: 44, height: 44)

        volumeView.frame = CGRect(x: 32, y: volY, width: max(0, w - 64), height: volH)
    }

    // MARK: 状态与进度刷新

    @objc private func playbackChanged() {
        refreshAll(animateScale: true)
    }

    @objc private func progressTick() {
        updateProgressUI()
    }

    private func refreshAll(animateScale: Bool) {
        let engine = AudioEngine.shared
        let song = engine.currentSong
        titleLabel.text = song?.title ?? "未在播放"
        artistLabel.text = song?.artist ?? ""

        if song?.id != lastSongID {
            lastSongID = song?.id
            if let s = song {
                // 规范 2.2/2.4：播放卡片严格使用 520×520 px 封面
                coverView.setCover(coverArtID: s.coverArt, pixelSize: 520, radius: 8, serverSize: 520)
            } else {
                coverView.cancelLoad()
            }
        }

        let playing = engine.isPlaying
        if playing != lastRenderedPlaying {
            lastRenderedPlaying = playing
            playPauseButton.setImage(IconFactory.image(playing ? .pause : .play, size: 56), for: .normal)
            applyCoverScale(animated: animateScale)
        }

        if engine.isShuffle != lastShuffleState {
            lastShuffleState = engine.isShuffle
            shuffleButton.tintColor = engine.isShuffle ? Theme.accent : Theme.secondaryText
            shuffleButton.setImage(IconFactory.image(.shuffle, size: 24), for: .normal)
        }

        if engine.repeatMode != lastRepeatMode {
            lastRepeatMode = engine.repeatMode
            repeatButton.tintColor = engine.repeatMode == .off ? Theme.secondaryText : Theme.accent
            repeatButton.setImage(IconFactory.image(engine.repeatMode == .one ? .repeatOne : .repeatAll, size: 24), for: .normal)
        }

        updateProgressUI()
    }

    private func applyCoverScale(animated: Bool) {
        let scale: CGFloat = AudioEngine.shared.isPlaying ? 1.0 : 0.82 // 规范 3.2：暂停缩小至 0.82 倍
        let changes = { self.coverView.transform = CGAffineTransform(scaleX: scale, y: scale) }
        if animated {
            // 弹簧动画平滑缩放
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

    // MARK: 交互事件

    @objc private func closeTapped() {
        dismiss(animated: true, completion: nil)
    }

    @objc private func transportTapped(_ sender: UIButton) {
        switch sender.tag {
        case 1: AudioEngine.shared.previous()
        case 3: AudioEngine.shared.next(userInitiated: true)
        default: AudioEngine.shared.togglePlayPause()
        }
    }

    @objc private func shuffleTapped() {
        AudioEngine.shared.toggleShuffle()
    }

    @objc private func repeatTapped() {
        AudioEngine.shared.cycleRepeatMode()
    }

    @objc private func sliderTouchDown() {
        isScrubbing = true
    }

    @objc private func sliderChanged(_ sender: UISlider) {
        let val = TimeInterval(sender.value)
        let dur = AudioEngine.shared.duration
        currentTimeLabel.text = mmFormatTime(val)
        remainingTimeLabel.text = "-" + mmFormatTime(max(0, dur - val))
    }

    @objc private func sliderTouchUpInside() {
        isScrubbing = false
        AudioEngine.shared.seek(to: TimeInterval(slider.value))
        updateProgressUI()
    }

    @objc private func sliderTouchUpOutside() {
        isScrubbing = false
        updateProgressUI()
    }

    // MARK: 下拉关闭手势（仅 iPhone 非 formSheet）

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return !(touch.view is UISlider)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: view)
        return abs(v.y) > abs(v.x)
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began, .changed:
            let ty = max(0, pan.translation(in: view).y)
            view.transform = CGAffineTransform(translationX: 0, y: ty)
        case .ended, .cancelled:
            let ty = max(0, pan.translation(in: view).y)
            let vy = pan.velocity(in: view).y
            if pan.state == .ended, ty > 130 || vy > 900 {
                let targetY = max(view.bounds.height, ty + 80)
                UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
                    self.view.transform = CGAffineTransform(translationX: 0, y: targetY)
                }) { _ in
                    self.dismiss(animated: false, completion: nil)
                }
            } else {
                UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.86,
                               initialSpringVelocity: 0.4, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                    self.view.transform = .identity
                }, completion: nil)
            }
        default:
            break
        }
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
        // 顶部留出 6pt 缝隙露出压暗背景，凸显圆角卡片悬浮感
        return CGRect(x: 0, y: 6, width: b.width, height: max(0, b.height - 6))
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
        if !completed {
            dimmingView.removeFromSuperview()
        }
    }

    override func dismissalTransitionWillBegin() {
        presentedViewController.transitionCoordinator?.animate(alongsideTransition: { _ in
            self.dimmingView.alpha = 0
        }, completion: nil)
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        if completed {
            dimmingView.removeFromSuperview()
        }
    }

    override func containerViewWillLayoutSubviews() {
        if let pv = presentedView, pv.transform == .identity {
            pv.frame = frameOfPresentedViewInContainerView
        }
    }
}

private final class SheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool

    init(isPresenting: Bool) {
        self.isPresenting = isPresenting
    }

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
