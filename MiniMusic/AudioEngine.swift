import Foundation
import AVFoundation
import MediaPlayer
import UIKit

// MARK: - 全局唯一音频引擎（按需懒加载，单 AVPlayer 实例复用）

final class AudioEngine: NSObject {
    static let shared = AudioEngine()

    enum RepeatMode: Int {
        case off = 0
        case all = 1
        case one = 2
    }

    enum ProgressFrequency: TimeInterval {
        case normal = 1.0  // 仅 MiniPlayer
        case sheet = 0.5   // 播放卡片封面页
        case lyrics = 0.2  // 动态歌词页（每秒 5 次低频精准同步）
    }

    private let player = AVPlayer()
    private var timeControlObservation: NSKeyValueObservation?
    private var itemStatusObservation: NSKeyValueObservation?
    private var periodicObserver: Any?
    private var progressObserverInterval: TimeInterval?
    private var progressFrequency: ProgressFrequency = .normal
    private var isSessionActive: Bool = false
    private var lastNowPlayingFingerprint: (songID: String, isPlaying: Bool, hasArtwork: Bool, elapsedBucket: Int)?

    private(set) var queue: [Song] = []
    private var originalQueue: [Song] = []
    private(set) var currentIndex: Int = -1
    private(set) var isPlaying: Bool = false
    private(set) var isBuffering: Bool = false
    private(set) var isShuffle: Bool = false
    private(set) var repeatMode: RepeatMode = .off

    private var pendingResumeTime: TimeInterval = 0
    private var wasPlayingBeforeInterruption: Bool = false
    private var scrobbledSongID: String?
    private var sleepTimerWork: DispatchWorkItem?
    private(set) var sleepTimerEndDate: Date?
    private(set) var sleepAfterCurrentTrack: Bool = false
    private let sessionStoreKey = "mm_last_session"

    private struct SavedSession: Codable {
        let songs: [Song]
        let currentIndex: Int
        let currentTime: TimeInterval
        let isShuffle: Bool
        let repeatRaw: Int
    }

    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var artworkSongID: String?
    private var prewarmedNextSongID: String?
    private let sessionSaveQueue = DispatchQueue(label: "com.minimusic.session.save", qos: .utility)

    var currentSong: Song? {
        guard currentIndex >= 0 && currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    var currentTime: TimeInterval {
        if player.currentItem == nil, pendingResumeTime > 0 {
            return pendingResumeTime
        }
        let t = player.currentTime().seconds
        return t.isFinite ? max(0, t) : 0
    }

    var duration: TimeInterval {
        if let item = player.currentItem {
            let d = item.duration.seconds
            if d.isFinite, d > 0 { return d }
        }
        return Double(currentSong?.duration ?? 0)
    }

    private override init() {
        super.init()
        player.automaticallyWaitsToMinimizeStalling = true

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(itemDidPlayToEnd(_:)),
                       name: .AVPlayerItemDidPlayToEndTime, object: nil)
        nc.addObserver(self, selector: #selector(itemFailedToEnd(_:)),
                       name: .AVPlayerItemFailedToPlayToEndTime, object: nil)
        nc.addObserver(self, selector: #selector(audioSessionInterrupted(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(routeChanged(_:)),
                       name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(appDidEnterBackground),
                       name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(serverConfigChanged),
                       name: .mmServerConfigChanged, object: nil)

        // KVO 监听播放与缓冲状态，精准同步 MiniPlayer / 锁屏播放键 / 弱网缓冲指示器
        timeControlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            guard let self = self else { return }
            let playing = (p.currentItem != nil) && (p.timeControlStatus != .paused)
            let buffering = (p.currentItem != nil) && (p.timeControlStatus == .waitingToPlayAtSpecifiedRate)
            if self.isPlaying != playing || self.isBuffering != buffering {
                self.isPlaying = playing
                self.isBuffering = buffering
                self.syncNowPlayingInfo()
                NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
            }
        }

        restoreSessionIfNeeded()
        setupRemoteCommands()
    }

    // MARK: 断点续播（冷启动恢复上次队列与秒数，不自动播放）

    @objc private func appDidEnterBackground() {
        saveSessionState()
    }

    func saveSessionState() {
        guard !queue.isEmpty, currentIndex >= 0, currentIndex < queue.count else { return }
        // 仅保存当前曲目前后最多 100 首，保证序列化体积极小（< 15KB）
        let windowStart = max(0, currentIndex - 10)
        let windowEnd = min(queue.count, windowStart + 100)
        let slice = Array(queue[windowStart..<windowEnd])
        let adjustedIndex = currentIndex - windowStart
        let saved = SavedSession(
            songs: slice,
            currentIndex: adjustedIndex,
            currentTime: currentTime,
            isShuffle: isShuffle,
            repeatRaw: repeatMode.rawValue
        )
        let key = sessionStoreKey
        sessionSaveQueue.async {
            if let data = try? JSONEncoder().encode(saved) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private func restoreSessionIfNeeded() {
        guard queue.isEmpty,
              let data = UserDefaults.standard.data(forKey: sessionStoreKey),
              let saved = try? JSONDecoder().decode(SavedSession.self, from: data),
              !saved.songs.isEmpty,
              saved.currentIndex >= 0 && saved.currentIndex < saved.songs.count else { return }
        queue = saved.songs
        currentIndex = saved.currentIndex
        isShuffle = saved.isShuffle
        repeatMode = RepeatMode(rawValue: saved.repeatRaw) ?? .off
        pendingResumeTime = max(0, saved.currentTime)
        isPlaying = false
        isBuffering = false
    }

    /// AppDelegate 首次激活 AVAudioSession 成功后同步状态，避免首播重复 IPC
    func noteAudioSessionActivatedExternally() {
        isSessionActive = true
    }

    /// 供 PlayerSheetController 控制进度条与歌词同步频率（normal=1.0s / sheet=0.5s / lyrics=0.2s）
    func setProgressFrequency(_ frequency: ProgressFrequency) {
        guard progressFrequency != frequency else { return }
        progressFrequency = frequency
        updateProgressObserver()
    }

    func setHighFrequencyProgress(_ enabled: Bool) {
        setProgressFrequency(enabled ? .sheet : .normal)
    }

    private func updateProgressObserver() {
        guard isPlaying, currentItemExists else {
            removeProgressObserver()
            return
        }
        let interval = progressFrequency.rawValue
        if periodicObserver != nil, progressObserverInterval == interval {
            return
        }
        removeProgressObserver()
        periodicObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: interval, preferredTimescale: 600),
            queue: DispatchQueue.main
        ) { [weak self] _ in
            guard let self = self, self.currentItemExists else { return }
            self.checkScrobbleIfNeeded()
            self.prewarmNextTrackArtworkIfNeeded()
            if UIApplication.shared.applicationState == .active {
                NotificationCenter.default.post(name: .mmProgressTick, object: nil)
            }
        }
        progressObserverInterval = interval
    }

    private func removeProgressObserver() {
        if let token = periodicObserver {
            player.removeTimeObserver(token)
            periodicObserver = nil
        }
        progressObserverInterval = nil
    }

    private var currentItemExists: Bool { return player.currentItem != nil }

    deinit {
        timeControlObservation?.invalidate()
        removeProgressObserver()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: 播放控制

    func play(songs: [Song], startIndex: Int, shuffle: Bool = false) {
        guard !songs.isEmpty else { return }
        activateSession()
        isShuffle = shuffle
        originalQueue = songs
        if shuffle {
            // 规范 3.3：懒加载队列只持有轻量 [Song]，原生 shuffled() 即 Fisher-Yates（<1ms，零 AVPlayerItem 预建）
            let idx = max(0, min(startIndex, songs.count - 1))
            let first = songs[idx]
            var rest = songs
            rest.remove(at: idx)
            queue = [first] + rest.shuffled()
            currentIndex = 0
        } else {
            queue = songs
            currentIndex = max(0, min(startIndex, songs.count - 1))
        }
        startCurrentItem()
    }

    /// 插播到当前曲目之后（待播清单最上面 / 列表左滑“下一首播放”）
    func playNextInQueue(_ song: Song) {
        playNextInQueue([song])
    }

    /// 整组插播到当前曲目之后（专辑 / 歌单 / 艺人）
    func playNextInQueue(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        guard !queue.isEmpty, currentIndex >= 0 else {
            play(songs: songs, startIndex: 0, shuffle: false)
            return
        }
        let insertAt = min(currentIndex + 1, queue.count)
        queue.insert(contentsOf: songs, at: insertAt)
        if !originalQueue.isEmpty { originalQueue.append(contentsOf: songs) }
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    /// 追加到队尾
    func addToQueueEnd(_ song: Song) {
        addToQueueEnd([song])
    }

    /// 整组追加到队尾
    func addToQueueEnd(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        guard !queue.isEmpty, currentIndex >= 0 else {
            play(songs: songs, startIndex: 0, shuffle: false)
            return
        }
        queue.append(contentsOf: songs)
        if !originalQueue.isEmpty { originalQueue.append(contentsOf: songs) }
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    /// 清空当前歌曲之后的所有待播曲目
    func clearUpNext() {
        guard currentIndex >= 0 && currentIndex + 1 < queue.count else { return }
        queue.removeSubrange((currentIndex + 1)...)
        if isShuffle { originalQueue = queue }
        saveSessionState()
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    // MARK: 睡眠定时关闭

    var sleepTimerSummary: String? {
        if sleepAfterCurrentTrack { return "播完本首后关闭" }
        guard let end = sleepTimerEndDate else { return nil }
        let remain = Int(ceil(end.timeIntervalSinceNow / 60.0))
        return remain > 0 ? "剩余 \(remain) 分钟" : nil
    }

    func setSleepTimer(minutes: Int?) {
        sleepTimerWork?.cancel()
        sleepTimerWork = nil
        sleepAfterCurrentTrack = false
        guard let m = minutes, m > 0 else {
            sleepTimerEndDate = nil
            NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
            return
        }
        sleepTimerEndDate = Date().addingTimeInterval(TimeInterval(m * 60))
        let work = DispatchWorkItem { [weak self] in
            self?.triggerSleepPause()
        }
        sleepTimerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + TimeInterval(m * 60), execute: work)
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    func setSleepAfterCurrentTrack() {
        sleepTimerWork?.cancel()
        sleepTimerWork = nil
        sleepTimerEndDate = nil
        sleepAfterCurrentTrack = true
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    private func triggerSleepPause() {
        sleepTimerWork?.cancel()
        sleepTimerWork = nil
        sleepTimerEndDate = nil
        sleepAfterCurrentTrack = false
        player.pause()
        isPlaying = false
        syncNowPlayingInfo(force: true)
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
        Toast.show("睡眠定时已结束，已暂停播放")
    }

    private func checkScrobbleIfNeeded() {
        guard let song = currentSong, scrobbledSongID != song.id else { return }
        let cur = currentTime
        let dur = duration
        let threshold = dur > 0 ? min(30.0, dur * 0.5) : 30.0
        if cur >= threshold {
            scrobbledSongID = song.id
            SubsonicAPI.shared.scrobble(songID: song.id, submission: true)
        }
    }

    @objc private func serverConfigChanged() {
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        queue = []
        originalQueue = []
        currentIndex = -1
        pendingResumeTime = 0
        isPlaying = false
        isBuffering = false
        scrobbledSongID = nil
        removeProgressObserver()
        UserDefaults.standard.removeObject(forKey: sessionStoreKey)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    /// 在当前曲目之后插入 offset 处（连续添加时保持点选顺序）
    func insertUpNext(_ song: Song, at offset: Int) {
        guard !queue.isEmpty, currentIndex >= 0 else {
            play(songs: [song], startIndex: 0, shuffle: false)
            return
        }
        queue.insert(song, at: min(currentIndex + 1 + max(0, offset), queue.count))
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    /// 立即播放单曲，保留原有队列
    func playNowKeepingQueue(_ song: Song) {
        guard let current = currentSong else {
            play(songs: [song], startIndex: 0, shuffle: false)
            return
        }
        if current.id == song.id {
            if !isPlaying { togglePlayPause() }
            return
        }
        currentIndex += 1
        queue.insert(song, at: currentIndex)
        activateSession()
        startCurrentItem()
    }

    func retryPlayback() {
        guard currentSong != nil, player.currentItem == nil else { return }
        activateSession()
        startCurrentItem(resumeAt: pendingResumeTime)
    }

    /// 待播清单（当前曲目之后的队列）
    var upNextSongs: [Song] {
        let start = currentIndex + 1
        guard start >= 0 && start < queue.count else { return [] }
        return Array(queue[start...])
    }

    /// 点击待播清单中的第 offset 首：立即转为当前播放歌曲并开始播放
    func playUpNextItem(at offset: Int) {
        let targetIdx = currentIndex + 1 + offset
        guard targetIdx >= 0 && targetIdx < queue.count else { return }
        currentIndex = targetIdx
        activateSession()
        startCurrentItem()
    }

    /// 待播清单内长按拖拽调序
    func moveUpNextItem(from sourceOffset: Int, to destinationOffset: Int) {
        let base = currentIndex + 1
        let src = base + sourceOffset
        let dst = base + destinationOffset
        guard src >= base && src < queue.count && dst >= base && dst < queue.count && src != dst else { return }
        let moved = queue.remove(at: src)
        queue.insert(moved, at: dst)
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    /// 待播清单左滑删除
    func removeUpNextItem(at offset: Int) {
        let target = currentIndex + 1 + offset
        guard target > currentIndex && target < queue.count else { return }
        queue.remove(at: target)
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    private func startCurrentItem(resumeAt: TimeInterval = 0) {
        // 规范 3.3：仅在切歌瞬间动态拼接 /rest/stream 并创建单个 AVPlayerItem
        guard let song = currentSong, let url = SubsonicAPI.shared.streamURL(songID: song.id) else { return }
        pendingResumeTime = 0
        scrobbledSongID = nil
        let item = AVPlayerItem(url: url)
        // 规范 2.5：仅预缓冲 15 秒音频，杜绝 Wi-Fi 下整首无损撑爆 1GB 内存
        item.preferredForwardBufferDuration = 15
        itemStatusObservation?.invalidate()
        var didSeekResume = false
        player.replaceCurrentItem(with: item)
        itemStatusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] observed, _ in
            if observed.status == .readyToPlay, resumeAt > 1.0, !didSeekResume {
                didSeekResume = true
                DispatchQueue.main.async {
                    guard let self = self, self.player.currentItem === observed else { return }
                    self.player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 600)) { _ in
                        DispatchQueue.main.async { self.syncNowPlayingInfo(force: true) }
                    }
                }
            } else if observed.status == .failed {
                DispatchQueue.main.async { self?.handlePlaybackFailure(observed, resumeAt: resumeAt) }
            }
        }
        player.play()
        isPlaying = true
        isBuffering = true
        nowPlayingArtwork = nil
        artworkSongID = nil
        SubsonicAPI.shared.scrobble(songID: song.id, submission: false)
        loadArtwork(for: song)
        syncNowPlayingInfo()
        saveSessionState()
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    func togglePlayPause() {
        if player.currentItem == nil {
            guard !queue.isEmpty else { return }
            if currentIndex < 0 { currentIndex = 0 }
            activateSession()
            startCurrentItem(resumeAt: pendingResumeTime)
            return
        }
        if player.timeControlStatus == .paused {
            activateSession()
            player.play()
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
        syncNowPlayingInfo()
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    func next(userInitiated: Bool = true) {
        guard !queue.isEmpty else { return }
        if currentIndex + 1 < queue.count {
            currentIndex += 1
            activateSession()
            startCurrentItem()
        } else if repeatMode == .all || (isShuffle && userInitiated) {
            currentIndex = 0
            activateSession()
            startCurrentItem()
        } else if !userInitiated {
            // 列表自然播完：停在第一首之前并暂停，释放播放状态
            player.pause()
            isPlaying = false
            player.seek(to: .zero) { [weak self] _ in
                DispatchQueue.main.async { self?.syncNowPlayingInfo(force: true) }
            }
            NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
        } else {
            // 手动在最后一首点下一首：回到队首重播
            currentIndex = 0
            activateSession()
            startCurrentItem()
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
            activateSession()
            startCurrentItem()
        } else if repeatMode == .all {
            currentIndex = queue.count - 1
            activateSession()
            startCurrentItem()
        } else {
            seek(to: 0)
        }
    }

    func seek(to seconds: TimeInterval) {
        let target = max(0, min(seconds, duration > 0 ? duration : seconds))
        guard player.currentItem != nil else {
            guard currentSong != nil else { return }
            pendingResumeTime = target
            saveSessionState()
            NotificationCenter.default.post(name: .mmProgressTick, object: nil)
            return
        }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            DispatchQueue.main.async { self?.syncNowPlayingInfo(force: true) }
        }
        syncNowPlayingInfo(force: true)
    }

    func toggleShuffle() {
        isShuffle.toggle()
        if isShuffle, let cur = currentSong {
            if originalQueue.isEmpty { originalQueue = queue }
            // 保留当前正在播放的歌曲位置不中断，打乱剩余队列
            var rest = queue
            rest.remove(at: currentIndex)
            queue = [cur] + rest.shuffled()
            currentIndex = 0
        } else if !isShuffle, !originalQueue.isEmpty, let cur = currentSong {
            // 关闭随机时还原原始队列顺序并定位当前曲目
            queue = originalQueue
            if let idx = queue.firstIndex(where: { $0.id == cur.id }) {
                currentIndex = idx
            } else {
                queue.insert(cur, at: 0)
                currentIndex = 0
            }
        }
        saveSessionState()
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
    }

    // MARK: 自动连播与系统音频事件

    @objc private func itemFailedToEnd(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem else { return }
        DispatchQueue.main.async { [weak self] in self?.handlePlaybackFailure(item, resumeAt: 0) }
    }

    /// 释放失败的 item 并记住进度，再次点播放或“重试”会重新加载
    private func handlePlaybackFailure(_ item: AVPlayerItem, resumeAt: TimeInterval) {
        guard item === player.currentItem else { return }
        let position = max(currentTime, resumeAt)
        itemStatusObservation?.invalidate()
        itemStatusObservation = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        pendingResumeTime = position
        isPlaying = false
        isBuffering = false
        removeProgressObserver()
        syncNowPlayingInfo(force: true)
        NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
        NotificationCenter.default.post(name: .mmPlaybackFailed, object: nil)
    }

    @objc private func itemDidPlayToEnd(_ note: Notification) {
        guard let ended = note.object as? AVPlayerItem, ended === player.currentItem else { return }
        if sleepAfterCurrentTrack {
            triggerSleepPause()
            return
        }
        if repeatMode == .one {
            scrobbledSongID = nil
            player.seek(to: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.player.play()
                    self.isPlaying = true
                    self.syncNowPlayingInfo(force: true)
                    NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
                }
            }
        } else {
            next(userInitiated: false)
        }
    }

    private func activateSession() {
        guard !isSessionActive else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            isSessionActive = true
        } catch {
            isSessionActive = false
        }
    }

    @objc private func audioSessionInterrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if type == .began {
                self.wasPlayingBeforeInterruption = self.isPlaying
                self.isSessionActive = false
                self.player.pause()
                self.isPlaying = false
                self.syncNowPlayingInfo(force: true)
                NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
            } else if type == .ended {
                let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume)
                if shouldResume && self.wasPlayingBeforeInterruption && self.currentSong != nil {
                    self.isSessionActive = false
                    self.activateSession()
                    if self.player.currentItem != nil {
                        self.player.play()
                        self.isPlaying = true
                    } else {
                        self.startCurrentItem(resumeAt: self.pendingResumeTime)
                    }
                    self.syncNowPlayingInfo(force: true)
                    NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
                }
                self.wasPlayingBeforeInterruption = false
            }
        }
    }

    @objc private func routeChanged(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        if reason == .oldDeviceUnavailable {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // 拔掉耳机/断开蓝牙立即暂停，避免外放误播
                self.player.pause()
                self.isPlaying = false
                self.syncNowPlayingInfo(force: true)
                NotificationCenter.default.post(name: .mmPlaybackChanged, object: nil)
            }
        }
    }

    // MARK: 锁屏与控制中⼼（MPNowPlayingInfoCenter + MPRemoteCommandCenter）

    private func loadArtwork(for song: Song) {
        guard let coverID = song.coverArt else { return }
        artworkSongID = song.id
        let expectedID = song.id
        ImageDownsampler.shared.load(coverArtID: coverID, serverSize: 320, pixelSize: 320, radius: 0) { [weak self] image in
            guard let self = self, let img = image, self.currentSong?.id == expectedID else { return }
            self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            self.syncNowPlayingInfo()
        }
    }

    private func syncNowPlayingInfo(force: Bool = false) {
        updateProgressObserver()
        guard let song = currentSong else {
            lastNowPlayingFingerprint = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let elapsed = currentTime
        let fp = (songID: song.id, isPlaying: isPlaying, hasArtwork: nowPlayingArtwork != nil, elapsedBucket: Int(elapsed))
        if !force, let last = lastNowPlayingFingerprint,
           last.songID == fp.songID, last.isPlaying == fp.isPlaying,
           last.hasArtwork == fp.hasArtwork, last.elapsedBucket == fp.elapsedBucket {
            return
        }
        lastNowPlayingFingerprint = fp

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artist ?? "",
            MPMediaItemPropertyAlbumTitle: song.album ?? "",
            MPMediaItemPropertyPlaybackDuration: NSNumber(value: duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: NSNumber(value: elapsed),
            MPNowPlayingInfoPropertyPlaybackRate: NSNumber(value: isPlaying ? 1.0 : 0.0)
        ]
        if let art = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = art
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// 距曲末 <= 12 秒时轻量预热下一首封面（仅图片缓存，严禁预建 AVPlayerItem）
    private func prewarmNextTrackArtworkIfNeeded() {
        guard repeatMode != .one, !sleepAfterCurrentTrack else { return }
        let dur = duration
        guard dur > 20 else { return }
        let remaining = dur - currentTime
        guard remaining > 0 && remaining <= 12 else { return }
        let nextIdx: Int
        if currentIndex + 1 < queue.count {
            nextIdx = currentIndex + 1
        } else if repeatMode == .all, !queue.isEmpty {
            nextIdx = 0
        } else {
            return
        }
        let nextSong = queue[nextIdx]
        guard nextSong.id != prewarmedNextSongID else { return }
        prewarmedNextSongID = nextSong.id
        guard let cid = nextSong.coverArt, !cid.isEmpty else { return }
        if ImageDownsampler.shared.cachedImage(coverArtID: cid, pixelSize: 320, radius: 0) == nil {
            _ = ImageDownsampler.shared.load(coverArtID: cid, serverSize: 320, pixelSize: 320, radius: 0) { _ in }
        }
    }

    private var commandTokens: [Any] = []

    private func setupRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        // 使用块回调 addTarget(handler:) 并由编译器校验返回 MPRemoteCommandHandlerStatus，
        // 避免 selector 方式因方法签名不符在运行时抛 NSInternalInconsistencyException
        cc.playCommand.isEnabled = true
        commandTokens.append(cc.playCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self else { return .commandFailed }
            if !self.isPlaying { self.togglePlayPause() }
            return .success
        })

        cc.pauseCommand.isEnabled = true
        commandTokens.append(cc.pauseCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self else { return .commandFailed }
            if self.isPlaying { self.togglePlayPause() }
            return .success
        })

        cc.togglePlayPauseCommand.isEnabled = true
        commandTokens.append(cc.togglePlayPauseCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self else { return .commandFailed }
            self.togglePlayPause()
            return .success
        })

        cc.nextTrackCommand.isEnabled = true
        commandTokens.append(cc.nextTrackCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self else { return .commandFailed }
            self.next(userInitiated: true)
            return .success
        })

        cc.previousTrackCommand.isEnabled = true
        commandTokens.append(cc.previousTrackCommand.addTarget { [weak self] _ -> MPRemoteCommandHandlerStatus in
            guard let self = self else { return .commandFailed }
            self.previous()
            return .success
        })

        cc.changePlaybackPositionCommand.isEnabled = true
        commandTokens.append(cc.changePlaybackPositionCommand.addTarget { [weak self] event -> MPRemoteCommandHandlerStatus in
            guard let self = self, let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.seek(to: e.positionTime)
            return .success
        })
    }
}
