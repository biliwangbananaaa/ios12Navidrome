import Foundation
import CommonCrypto
import Security

// MARK: - 全局通知名（纯 Foundation，无 UIKit 依赖）

extension Notification.Name {
    static let mmPlaybackChanged = Notification.Name("MiniMusic.PlaybackChanged")
    static let mmProgressTick = Notification.Name("MiniMusic.ProgressTick")
    static let mmServerConfigChanged = Notification.Name("MiniMusic.ServerConfigChanged")
    static let mmProfileChanged = Notification.Name("MiniMusic.ProfileChanged")
    static let mmFavoritesChanged = Notification.Name("MiniMusic.FavoritesChanged")
    static let mmPlaylistsChanged = Notification.Name("MiniMusic.PlaylistsChanged")
    static let mmPlaybackFailed = Notification.Name("MiniMusic.PlaybackFailed")
}

/// 秒数格式化（支持 1 小时以上音频）
func mmFormatTime(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds)
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

// MARK: - 音质枚举与 UserDefaults 持久化键

enum AudioQuality: String, CaseIterable {
    case original
    case mp3_320
    case mp3_192

    var title: String {
        switch self {
        case .original: return "原始音质（无损直传）"
        case .mp3_320: return "MP3 · 320 kbps"
        case .mp3_192: return "MP3 · 192 kbps"
        }
    }

    var detail: String {
        switch self {
        case .original: return "保留服务端原始编码，不转码"
        case .mp3_320: return "服务端实时转码 320 kbps MP3"
        case .mp3_192: return "省流省内存，适合蜂窝网络"
        }
    }
}

private enum StoreKey {
    static let server = "mm_serverURL"
    static let user = "mm_username"
    static let password = "mm_password"
    static let quality = "mm_quality"
    static let salt = "mm_salt"
}

/// 服务器密码存入钥匙串（首次解锁后可读，保证锁屏后台续播可用）
private enum KeychainStore {
    private static var baseQuery: [String: Any] {
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "MiniMusic.server",
                kSecAttrAccount as String: "password"]
    }

    static func read() -> String? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String) -> Bool {
        let data = Data(value.utf8)
        let attrs: [String: Any] = [kSecValueData as String: data,
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(baseQuery as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var q = baseQuery
            for (k, v) in attrs { q[k] = v }
            status = SecItemAdd(q as CFDictionary, nil)
        }
        return status == errSecSuccess && read() == value
    }

    /// 写入钥匙串并清除旧的明文；仅当钥匙串不可用（如缺少签名权限的安装方式）时保留旧存储
    static func savePassword(_ value: String) {
        if write(value) {
            UserDefaults.standard.removeObject(forKey: StoreKey.password)
        } else {
            SecItemDelete(baseQuery as CFDictionary)
            UserDefaults.standard.set(value, forKey: StoreKey.password)
        }
    }

    static func loadPassword() -> String {
        if let legacy = UserDefaults.standard.string(forKey: StoreKey.password), !legacy.isEmpty {
            savePassword(legacy)
            return legacy
        }
        return read() ?? ""
    }
}

// MARK: - 极致精简数据模型（规范 3.1：丢弃非必要字段，单 Song 仅 6 字段约 96 字节，万条 < 1.5MB）
// 保留 flexString/flexInt 容错解码以兼容部分返回 Int 型 id 的 Subsonic 服务端。

struct Song: Codable, Equatable {
    let id: String
    let title: String
    let artist: String?
    let album: String?
    let coverArt: String?
    let duration: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, album, coverArt, duration
    }
}

extension Song {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexString(.id) ?? ""
        title = c.flexString(.title) ?? "未知曲目"
        artist = c.flexString(.artist)
        album = c.flexString(.album)
        coverArt = c.flexString(.coverArt)
        duration = c.flexInt(.duration)
    }
}

struct Album: Codable, Equatable {
    let id: String
    let name: String
    let artist: String?
    let coverArt: String?
    let songCount: Int?
    let year: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, artist, coverArt, songCount, year
    }
}

extension Album {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexString(.id) ?? ""
        name = c.flexString(.name) ?? "未知专辑"
        artist = c.flexString(.artist)
        coverArt = c.flexString(.coverArt)
        songCount = c.flexInt(.songCount)
        year = c.flexInt(.year)
    }
}

struct Artist: Codable, Equatable {
    let id: String
    let name: String
    let albumCount: Int?
    let coverArt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, albumCount, coverArt
    }
}

extension Artist {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexString(.id) ?? ""
        name = c.flexString(.name) ?? "未知艺人"
        albumCount = c.flexInt(.albumCount)
        coverArt = c.flexString(.coverArt)
    }
}

struct ArtistIndex: Decodable {
    let name: String
    let artists: [Artist]

    enum CodingKeys: String, CodingKey {
        case name, artist
    }
}

extension ArtistIndex {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = c.flexString(.name) ?? "#"
        artists = (try? c.decodeIfPresent([Artist].self, forKey: .artist)) ?? []
    }
}

struct Playlist: Codable, Equatable {
    let id: String
    let name: String
    let songCount: Int?
    let coverArt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, songCount, coverArt
    }
}

extension Playlist {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.flexString(.id) ?? ""
        name = c.flexString(.name) ?? "未命名歌单"
        songCount = c.flexInt(.songCount)
        coverArt = c.flexString(.coverArt)
    }
}

struct SearchResult {
    var artists: [Artist] = []
    var albums: [Album] = []
    var songs: [Song] = []
}

// MARK: - 动态歌词模型（OpenSubsonic /rest/getLyricsBySongId + LRC 降级）

struct LyricLine: Equatable {
    let time: TimeInterval?
    let text: String
}

struct LyricsData {
    let lines: [LyricLine]
    let isSynced: Bool
}

extension SearchResult: Decodable {
    enum CodingKeys: String, CodingKey { case artist, album, song }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        artists = (try? c.decodeIfPresent([Artist].self, forKey: .artist)) ?? []
        albums = (try? c.decodeIfPresent([Album].self, forKey: .album)) ?? []
        songs = (try? c.decodeIfPresent([Song].self, forKey: .song)) ?? []
    }
}

extension KeyedDecodingContainer {
    func flexString(_ key: K) -> String? {
        guard contains(key) else { return nil }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return s }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return String(i) }
        if let i = try? decodeIfPresent(Int64.self, forKey: key) { return String(i) }
        return nil
    }

    func flexInt(_ key: K) -> Int? {
        guard contains(key) else { return nil }
        if let i = try? decodeIfPresent(Int.self, forKey: key) { return i }
        if let s = try? decodeIfPresent(String.self, forKey: key) { return Int(s) }
        if let d = try? decodeIfPresent(Double.self, forKey: key) { return Int(d) }
        return nil
    }
}

private struct SubsonicErrorBody: Decodable {
    let code: Int?
    let message: String?

    enum CodingKeys: String, CodingKey { case code, message }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = c.flexInt(.code)
        message = c.flexString(.message)
    }
}

/// 泛型按需响应信封：仅在 status == "ok" 时解码对应接口的精简 Body，避免盲猜探测 11 个顶层键
private struct SubsonicEnvelope<Body: Decodable>: Decodable {
    let status: String
    let version: String?
    let errorCode: Int?
    let errorMessage: String?
    let body: Body?

    enum CodingKeys: String, CodingKey { case status, version, error }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.flexString(.status) ?? "failed"
        version = c.flexString(.version)
        let err = try? c.decodeIfPresent(SubsonicErrorBody.self, forKey: .error)
        errorCode = err?.code
        errorMessage = err?.message
        body = (status == "ok") ? (try? Body(from: decoder)) : nil
    }
}

private struct RootEnvelope<Body: Decodable>: Decodable {
    let subsonicResponse: SubsonicEnvelope<Body>

    enum CodingKeys: String, CodingKey {
        case subsonicResponse = "subsonic-response"
    }
}

private struct EmptyBody: Decodable {}

private struct AlbumListBody: Decodable {
    let albums: [Album]
    enum RootKeys: String, CodingKey { case albumList2 }
    enum ListKeys: String, CodingKey { case album }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let list = try? root.nestedContainer(keyedBy: ListKeys.self, forKey: .albumList2) {
            albums = (try? list.decodeIfPresent([Album].self, forKey: .album)) ?? []
        } else {
            albums = []
        }
    }
}

private struct AlbumDetailBody: Decodable {
    let album: Album?
    let songs: [Song]
    enum RootKeys: String, CodingKey { case album }
    enum DetailKeys: String, CodingKey { case song }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        album = (try? root.decodeIfPresent(Album.self, forKey: .album)) ?? nil
        if let detail = try? root.nestedContainer(keyedBy: DetailKeys.self, forKey: .album) {
            songs = (try? detail.decodeIfPresent([Song].self, forKey: .song)) ?? []
        } else {
            songs = []
        }
    }
}

private struct ArtistsBody: Decodable {
    let artistIndexes: [ArtistIndex]
    enum RootKeys: String, CodingKey { case artists }
    enum ArtistsKeys: String, CodingKey { case index }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        // 注意：artists 下还有 ignoredArticles 字符串，必须用 nestedContainer 只取 index
        if let sub = try? root.nestedContainer(keyedBy: ArtistsKeys.self, forKey: .artists) {
            artistIndexes = (try? sub.decodeIfPresent([ArtistIndex].self, forKey: .index)) ?? []
        } else {
            artistIndexes = []
        }
    }
}

private struct ArtistAlbumsBody: Decodable {
    let albums: [Album]
    let artist: Artist?
    enum RootKeys: String, CodingKey { case artist }
    enum ArtistKeys: String, CodingKey { case album }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        artist = try? root.decode(Artist.self, forKey: .artist)
        if let sub = try? root.nestedContainer(keyedBy: ArtistKeys.self, forKey: .artist) {
            albums = (try? sub.decodeIfPresent([Album].self, forKey: .album)) ?? []
        } else {
            albums = []
        }
    }
}

private struct PlaylistsBody: Decodable {
    let playlists: [Playlist]
    enum RootKeys: String, CodingKey { case playlists }
    enum PlaylistsKeys: String, CodingKey { case playlist }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let sub = try? root.nestedContainer(keyedBy: PlaylistsKeys.self, forKey: .playlists) {
            playlists = (try? sub.decodeIfPresent([Playlist].self, forKey: .playlist)) ?? []
        } else {
            playlists = []
        }
    }
}

private struct PlaylistDetailBody: Decodable {
    let playlist: Playlist?
    let songs: [Song]
    enum RootKeys: String, CodingKey { case playlist }
    enum DetailKeys: String, CodingKey { case entry }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        playlist = (try? root.decodeIfPresent(Playlist.self, forKey: .playlist)) ?? nil
        if let sub = try? root.nestedContainer(keyedBy: DetailKeys.self, forKey: .playlist) {
            songs = (try? sub.decodeIfPresent([Song].self, forKey: .entry)) ?? []
        } else {
            songs = []
        }
    }
}

private struct RandomSongsBody: Decodable {
    let songs: [Song]
    enum RootKeys: String, CodingKey { case randomSongs }
    enum SongsKeys: String, CodingKey { case song }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let sub = try? root.nestedContainer(keyedBy: SongsKeys.self, forKey: .randomSongs) {
            songs = (try? sub.decodeIfPresent([Song].self, forKey: .song)) ?? []
        } else {
            songs = []
        }
    }
}

private struct SearchBody: Decodable {
    let search: SearchResult
    enum RootKeys: String, CodingKey { case searchResult3 }

    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        search = (try? root.decodeIfPresent(SearchResult.self, forKey: .searchResult3)) ?? SearchResult()
    }
}

private struct StructuredLyricLineDTO: Decodable {
    let start: Int?
    let value: String?
    enum CodingKeys: String, CodingKey { case start, value }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = c.flexInt(.start)
        value = c.flexString(.value)
    }
}

private struct StructuredLyricsDTO: Decodable {
    let synced: Bool
    let lines: [StructuredLyricLineDTO]
    enum CodingKeys: String, CodingKey { case synced, line }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        synced = (try? c.decodeIfPresent(Bool.self, forKey: .synced)) ?? false
        lines = (try? c.decodeIfPresent([StructuredLyricLineDTO].self, forKey: .line)) ?? []
    }
}

private struct LyricsBySongIDBody: Decodable {
    let structured: [StructuredLyricsDTO]
    enum RootKeys: String, CodingKey { case lyricsList }
    enum ListKeys: String, CodingKey { case structuredLyrics }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let sub = try? root.nestedContainer(keyedBy: ListKeys.self, forKey: .lyricsList) {
            structured = (try? sub.decodeIfPresent([StructuredLyricsDTO].self, forKey: .structuredLyrics)) ?? []
        } else {
            structured = []
        }
    }
}

private struct PlainLyricsBody: Decodable {
    let text: String?
    enum RootKeys: String, CodingKey { case lyrics }
    enum LyricsKeys: String, CodingKey { case value }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let sub = try? root.nestedContainer(keyedBy: LyricsKeys.self, forKey: .lyrics) {
            text = sub.flexString(.value)
        } else {
            text = nil
        }
    }
}

private struct Starred2Body: Decodable {
    let songs: [Song]
    enum RootKeys: String, CodingKey { case starred2 }
    enum StarredKeys: String, CodingKey { case song }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let sub = try? root.nestedContainer(keyedBy: StarredKeys.self, forKey: .starred2) {
            songs = (try? sub.decodeIfPresent([Song].self, forKey: .song)) ?? []
        } else {
            songs = []
        }
    }
}

private struct TopSongsBody: Decodable {
    let songs: [Song]
    enum RootKeys: String, CodingKey { case topSongs }
    enum SongsKeys: String, CodingKey { case song }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        if let sub = try? root.nestedContainer(keyedBy: SongsKeys.self, forKey: .topSongs) {
            songs = (try? sub.decodeIfPresent([Song].self, forKey: .song)) ?? []
        } else {
            songs = []
        }
    }
}

/// 歌曲所属专辑与艺人的 ID，仅在跳转时按需获取，不进入精简 Song 模型
struct SongLinks {
    let albumID: String?
    let artistID: String?
}

private struct SongLinksBody: Decodable {
    let links: SongLinks
    enum RootKeys: String, CodingKey { case song }
    enum LinkKeys: String, CodingKey { case albumId, artistId }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: RootKeys.self)
        let sub = try root.nestedContainer(keyedBy: LinkKeys.self, forKey: .song)
        links = SongLinks(albumID: sub.flexString(.albumId), artistID: sub.flexString(.artistId))
    }
}

// MARK: - API 错误类型

enum SubsonicError: LocalizedError {
    case invalidURL
    case notConfigured
    case badResponse
    case http(Int)
    case server(Int?, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务器地址无效，示例：http://192.168.1.100:4533"
        case .notConfigured: return "请先在“设置”中填写并验证服务器"
        case .badResponse: return "服务器返回数据格式异常"
        case .http(let code): return "HTTP 请求失败（状态码 \(code)）"
        case .server(let code, let message):
            if let code = code { return "\(message)（错误码 \(code)）" }
            return message
        }
    }
}

// MARK: - Subsonic / OpenSubsonic 客户端

final class SubsonicAPI {
    static let shared = SubsonicAPI()

    /// 全局共享会话：挂载 2MB 内存 + 30MB 磁盘 URLCache，供接口与封面下载共用
    let session: URLSession
    private let decoder = JSONDecoder()

    private(set) var serverURL: String = ""
    private(set) var username: String = ""
    private(set) var quality: AudioQuality = .original
    private(set) var password: String = ""
    private var salt: String = ""
    private var token: String = ""

    private init() {
        let cache = URLCache(memoryCapacity: 2 * 1024 * 1024,
                             diskCapacity: 30 * 1024 * 1024,
                             diskPath: "subsonic_cache")
        let config = URLSessionConfiguration.default
        config.urlCache = cache
        config.requestCachePolicy = .useProtocolCachePolicy
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        config.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: config)

        let defaults = UserDefaults.standard
        if let savedSalt = defaults.string(forKey: StoreKey.salt), savedSalt.count == 6 {
            salt = savedSalt
        } else {
            salt = SubsonicAPI.randomSalt()
            defaults.set(salt, forKey: StoreKey.salt)
        }
        reloadCredentials()
    }

    static func randomSalt() -> String {
        let chars = Array("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        return String((0..<6).map { _ in chars[Int(arc4random_uniform(UInt32(chars.count)))] })
    }

    static func md5Hex(_ string: String) -> String {
        let bytes = [UInt8](string.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        _ = bytes.withUnsafeBytes { raw -> UnsafeMutablePointer<UInt8>? in
            CC_MD5(raw.baseAddress, CC_LONG(bytes.count), &digest)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 规范化用户输入：自动补 http://、去掉末尾斜杠，支持反向代理子路径（如 http://host/music）
    static func normalizeBaseURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if !s.isEmpty && !lower.hasPrefix("http://") && !lower.hasPrefix("https://") {
            s = "http://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    func reloadCredentials() {
        let d = UserDefaults.standard
        serverURL = SubsonicAPI.normalizeBaseURL(d.string(forKey: StoreKey.server) ?? "")
        username = d.string(forKey: StoreKey.user) ?? ""
        password = KeychainStore.loadPassword()
        token = SubsonicAPI.md5Hex(password + salt)
        quality = AudioQuality(rawValue: d.string(forKey: StoreKey.quality) ?? "") ?? .original
    }

    var isConfigured: Bool {
        return !serverURL.isEmpty && !username.isEmpty && !password.isEmpty
    }

    func setQuality(_ q: AudioQuality) {
        quality = q
        UserDefaults.standard.set(q.rawValue, forKey: StoreKey.quality)
    }

    /// 构造带 Token 鉴权的请求 URL（固定 session salt，使 URLCache 能命中重复接口与封面请求）
    func makeURL(path: String, params: [String: String] = [:], includeFormat: Bool = true) -> URL? {
        return buildURL(path: path, params: params, includeFormat: includeFormat,
                        base: serverURL, user: username, token: token)
    }

    private func buildURL(path: String, params: [String: String], includeFormat: Bool,
                          base: String, user: String, token: String) -> URL? {
        guard !base.isEmpty, !user.isEmpty,
              let baseURL = URL(string: base), baseURL.host != nil,
              var comp = URLComponents(string: base + path) else { return nil }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "u", value: user),
            URLQueryItem(name: "s", value: salt),
            URLQueryItem(name: "t", value: token),
            URLQueryItem(name: "v", value: "1.16.1"),
            URLQueryItem(name: "c", value: "MiniMusic")
        ]
        if includeFormat { items.append(URLQueryItem(name: "f", value: "json")) }
        for key in params.keys.sorted() {
            if let value = params[key] {
                items.append(URLQueryItem(name: key, value: value))
            }
        }
        comp.queryItems = items
        return comp.url
    }

    private func perform<Body: Decodable>(_ path: String, params: [String: String] = [:],
                                          body: Body.Type,
                                          cachePolicy: NSURLRequest.CachePolicy = .useProtocolCachePolicy,
                                          completion: @escaping (Result<Body, Error>) -> Void) -> URLSessionDataTask? {
        guard isConfigured else {
            DispatchQueue.main.async { completion(.failure(SubsonicError.notConfigured)) }
            return nil
        }
        return performRaw(path: path, params: params, body: body, cachePolicy: cachePolicy,
                          base: serverURL, user: username, token: token) { result in
            switch result {
            case .success(let envelope):
                if let decoded = envelope.body {
                    completion(.success(decoded))
                } else {
                    completion(.failure(SubsonicError.badResponse))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private func performRaw<Body: Decodable>(path: String, params: [String: String],
                                             body: Body.Type,
                                             cachePolicy: NSURLRequest.CachePolicy,
                                             base: String, user: String, token: String,
                                             completion: @escaping (Result<SubsonicEnvelope<Body>, Error>) -> Void) -> URLSessionDataTask? {
        guard let url = buildURL(path: path, params: params, includeFormat: true,
                                 base: base, user: user, token: token) else {
            DispatchQueue.main.async { completion(.failure(SubsonicError.invalidURL)) }
            return nil
        }
        let req = URLRequest(url: url, cachePolicy: cachePolicy, timeoutInterval: 25)
        let task = session.dataTask(with: req) { data, response, error in
            if let err = error as NSError?, err.code == NSURLErrorCancelled { return }
            func finish(_ result: Result<SubsonicEnvelope<Body>, Error>) {
                DispatchQueue.main.async { completion(result) }
            }
            if let err = error {
                finish(.failure(err))
                return
            }
            guard let data = data else {
                finish(.failure(SubsonicError.badResponse))
                return
            }
            let httpCode = (response as? HTTPURLResponse)?.statusCode ?? 200
            let envelope = autoreleasepool { try? self.decoder.decode(RootEnvelope<Body>.self, from: data) }
            if let resp = envelope?.subsonicResponse {
                if resp.status == "ok" {
                    finish(.success(resp))
                } else {
                    finish(.failure(SubsonicError.server(resp.errorCode, resp.errorMessage ?? "鉴权或服务端错误")))
                }
            } else if !(200..<300).contains(httpCode) {
                finish(.failure(SubsonicError.http(httpCode)))
            } else {
                finish(.failure(SubsonicError.badResponse))
            }
        }
        task.resume()
        return task
    }

    // MARK: 连通性测试与持久化（4.1：通过 /rest/ping 验证后写入 UserDefaults）

    func testAndSave(server: String, username: String, password: String,
                     completion: @escaping (Result<String, Error>) -> Void) {
        let base = SubsonicAPI.normalizeBaseURL(server)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, let u = URL(string: base), u.host != nil else {
            completion(.failure(SubsonicError.invalidURL))
            return
        }
        guard !user.isEmpty, !password.isEmpty else {
            completion(.failure(SubsonicError.server(nil, "用户名与密码不能为空")))
            return
        }
        let t = SubsonicAPI.md5Hex(password + salt)
        _ = performRaw(path: "/rest/ping", params: [:], body: EmptyBody.self,
                       cachePolicy: .reloadIgnoringLocalCacheData,
                       base: base, user: user, token: t) { result in
            switch result {
            case .success(let resp):
                let d = UserDefaults.standard
                d.set(base, forKey: StoreKey.server)
                d.set(user, forKey: StoreKey.user)
                KeychainStore.savePassword(password)
                self.reloadCredentials()
                NotificationCenter.default.post(name: .mmServerConfigChanged, object: nil)
                completion(.success(resp.version ?? "1.16.1"))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // MARK: 浏览接口

    /// 分页获取专辑（规范 3.2 / 第 5 节：默认 size=40，offset=0 起分页拉取）
    func getAlbumList(type: String = "newest", size: Int = 40, offset: Int = 0,
                      completion: @escaping (Result<[Album], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getAlbumList2",
                       params: ["type": type, "size": String(size), "offset": String(offset)],
                       body: AlbumListBody.self) { result in
            switch result {
            case .success(let p): completion(.success(p.albums))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func getAlbum(id: String,
                  completion: @escaping (Result<(album: Album, songs: [Song]), Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getAlbum", params: ["id": id], body: AlbumDetailBody.self) { result in
            switch result {
            case .success(let p):
                if let a = p.album { completion(.success((a, p.songs))) }
                else { completion(.failure(SubsonicError.badResponse)) }
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func getArtists(completion: @escaping (Result<[ArtistIndex], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getArtists", body: ArtistsBody.self) { result in
            switch result {
            case .success(let p): completion(.success(p.artistIndexes))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func getArtistAlbums(id: String, completion: @escaping (Result<[Album], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getArtist", params: ["id": id], body: ArtistAlbumsBody.self) { result in
            switch result {
            case .success(let p): completion(.success(p.albums))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func getPlaylists(completion: @escaping (Result<[Playlist], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getPlaylists", body: PlaylistsBody.self, cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success(let p): completion(.success(p.playlists))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func getPlaylist(id: String,
                     completion: @escaping (Result<(playlist: Playlist, songs: [Song]), Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getPlaylist", params: ["id": id], body: PlaylistDetailBody.self,
                       cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success(let p):
                if let pl = p.playlist { completion(.success((pl, p.songs))) }
                else { completion(.failure(SubsonicError.badResponse)) }
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    /// 随机推荐歌曲（规范 3.2：“歌曲”入口仅取 size=100 随机曲目，严禁拉全库）
    func getRandomSongs(size: Int = 100,
                        completion: @escaping (Result<[Song], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getRandomSongs", params: ["size": String(size)], body: RandomSongsBody.self) { result in
            switch result {
            case .success(let p): completion(.success(p.songs))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    /// 服务端聚合搜索（规范 3.2：songCount=30，严禁传空字符串拉全库）
    func search(query: String, artistCount: Int = 5, albumCount: Int = 10, songCount: Int = 30,
                completion: @escaping (Result<SearchResult, Error>) -> Void) -> URLSessionDataTask? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            DispatchQueue.main.async { completion(.success(SearchResult())) }
            return nil
        }
        return perform("/rest/search3", params: [
            "query": trimmed,
            "artistCount": String(artistCount),
            "albumCount": String(albumCount),
            "songCount": String(songCount)
        ], body: SearchBody.self) { result in
            switch result {
            case .success(let p): completion(.success(p.search))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    /// 艺人热门歌曲：优先 getTopSongs；为空时退回搜索并按艺人名过滤；仍为空则取前几张专辑的曲目
    func getArtistTopSongs(artist: Artist, count: Int = 50,
                           completion: @escaping (Result<[Song], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getTopSongs", params: ["artist": artist.name, "count": String(count)],
                       body: TopSongsBody.self) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let body) where !body.songs.isEmpty:
                completion(.success(body.songs))
            case .failure(let e) where !(e is SubsonicError):
                completion(.failure(e))
            default:
                self.searchArtistSongs(artist: artist, count: count, completion: completion)
            }
        }
    }

    static func artistMatches(_ songArtist: String?, _ name: String) -> Bool {
        guard let a = songArtist?.lowercased().trimmingCharacters(in: .whitespaces) else { return false }
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return false }
        if a == n { return true }
        var parts = a
        for sep in [" • ", " feat. ", " feat ", " ft. ", " & ", " / ", "/", ";", ",", "、", "，"] {
            parts = parts.replacingOccurrences(of: sep, with: "\n")
        }
        return parts.components(separatedBy: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == n }
    }

    private func searchArtistSongs(artist: Artist, count: Int, completion: @escaping (Result<[Song], Error>) -> Void) {
        _ = search(query: artist.name, artistCount: 0, albumCount: 0, songCount: 100) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let e):
                completion(.failure(e))
            case .success(let r):
                let matched = r.songs.filter { SubsonicAPI.artistMatches($0.artist, artist.name) }
                if !matched.isEmpty {
                    completion(.success(Array(matched.prefix(count))))
                    return
                }
                _ = self.getArtistAlbums(id: artist.id) { [weak self] res in
                    guard let self = self else { return }
                    switch res {
                    case .failure(let e): completion(.failure(e))
                    case .success(let albums):
                        self.collectAlbumSongs(Array(albums.prefix(5)), acc: [], limit: count, completion: completion)
                    }
                }
            }
        }
    }

    private func collectAlbumSongs(_ albums: [Album], acc: [Song], limit: Int,
                                   completion: @escaping (Result<[Song], Error>) -> Void) {
        guard let first = albums.first, acc.count < limit else {
            completion(.success(Array(acc.prefix(limit))))
            return
        }
        _ = getAlbum(id: first.id) { [weak self] res in
            switch res {
            case .failure(let e): completion(acc.isEmpty ? .failure(e) : .success(acc))
            case .success(let d):
                self?.collectAlbumSongs(Array(albums.dropFirst()), acc: acc + d.songs, limit: limit, completion: completion)
            }
        }
    }

    func getArtist(id: String, completion: @escaping (Result<Artist, Error>) -> Void) {
        _ = perform("/rest/getArtist", params: ["id": id], body: ArtistAlbumsBody.self) { result in
            switch result {
            case .success(let p):
                if let a = p.artist { completion(.success(a)) } else { completion(.failure(SubsonicError.badResponse)) }
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func getSongLinks(id: String, completion: @escaping (Result<SongLinks, Error>) -> Void) {
        _ = perform("/rest/getSong", params: ["id": id], body: SongLinksBody.self) { result in
            completion(result.map { $0.links })
        }
    }

    // MARK: 媒体流与封面地址（严格区分转码参数，封面物理像素尺寸由 ImageDownsampler 指定）

    func streamURL(songID: String) -> URL? {
        var params = ["id": songID]
        switch quality {
        case .original:
            break // 原始无损：不传 maxBitRate 与 format
        case .mp3_320:
            params["maxBitRate"] = "320"
            params["format"] = "mp3"
        case .mp3_192:
            params["maxBitRate"] = "192"
            params["format"] = "mp3"
        }
        return makeURL(path: "/rest/stream", params: params, includeFormat: false)
    }

    func coverArtURL(id: String?, size: Int) -> URL? {
        guard let id = id, !id.isEmpty else { return nil }
        return makeURL(path: "/rest/getCoverArt", params: ["id": id, "size": String(size)], includeFormat: false)
    }

    // MARK: 动态歌词（OpenSubsonic getLyricsBySongId -> 回退 getLyrics LRC 解析）

    func getLyrics(song: Song, completion: @escaping (Result<LyricsData, Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getLyricsBySongId", params: ["id": song.id], body: LyricsBySongIDBody.self) { [weak self] result in
            if case .success(let body) = result {
                // 优先取带时间轴的 synced 歌词
                let chosen = body.structured.first(where: { $0.synced && !$0.lines.isEmpty }) ?? body.structured.first
                if let chosen = chosen, !chosen.lines.isEmpty {
                    let parsed = chosen.lines.compactMap { dto -> LyricLine? in
                        let txt = (dto.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !txt.isEmpty else { return nil }
                        let t: TimeInterval? = dto.start.map { TimeInterval($0) / 1000.0 }
                        return LyricLine(time: t, text: txt)
                    }
                    if !parsed.isEmpty {
                        let hasTimes = chosen.synced && parsed.contains(where: { $0.time != nil })
                        completion(.success(LyricsData(lines: parsed, isSynced: hasTimes)))
                        return
                    }
                }
            }
            // 回退旧版 /rest/getLyrics
            guard let self = self else { return }
            var p: [String: String] = ["title": song.title]
            if let ar = song.artist, !ar.isEmpty { p["artist"] = ar }
            _ = self.perform("/rest/getLyrics", params: p, body: PlainLyricsBody.self) { fallback in
                switch fallback {
                case .success(let body):
                    let raw = body.text ?? ""
                    completion(.success(SubsonicAPI.parseLRC(raw)))
                case .failure(let err):
                    completion(.failure(err))
                }
            }
        }
    }

    /// 轻量级 LRC 解析器（无重型正则，兼容 [mm:ss.xx] 与纯文本歌词）
    static func parseLRC(_ raw: String) -> LyricsData {
        let rawLines = raw.components(separatedBy: .newlines)
        var timed: [LyricLine] = []
        var plain: [LyricLine] = []

        for line in rawLines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            var cursor = trimmed.startIndex
            var timestamps: [TimeInterval] = []
            while cursor < trimmed.endIndex, trimmed[cursor] == "[",
                  let close = trimmed[cursor...].firstIndex(of: "]") {
                let tag = String(trimmed[trimmed.index(after: cursor)..<close])
                if let sec = parseLRCTimeTag(tag) {
                    timestamps.append(sec)
                }
                cursor = trimmed.index(after: close)
            }
            let text = String(trimmed[cursor...]).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            if timestamps.isEmpty {
                plain.append(LyricLine(time: nil, text: text))
            } else {
                for t in timestamps {
                    timed.append(LyricLine(time: t, text: text))
                }
            }
        }
        if !timed.isEmpty {
            timed.sort { ($0.time ?? 0) < ($1.time ?? 0) }
            return LyricsData(lines: timed, isSynced: true)
        }
        return LyricsData(lines: plain, isSynced: false)
    }

    private static func parseLRCTimeTag(_ tag: String) -> TimeInterval? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
        return m * 60.0 + s
    }

    // MARK: 我喜欢（红心收藏）& 添加到歌单

    func getStarredSongs(completion: @escaping (Result<[Song], Error>) -> Void) -> URLSessionDataTask? {
        return perform("/rest/getStarred2", body: Starred2Body.self,
                       cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success(let p):
                FavoritesStore.shared.replace(with: p.songs.map { $0.id })
                completion(.success(p.songs))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func star(songID: String, starred: Bool, completion: @escaping (Result<Void, Error>) -> Void) {
        let path = starred ? "/rest/star" : "/rest/unstar"
        _ = perform(path, params: ["id": songID], body: EmptyBody.self, cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func addSongToPlaylist(playlistID: String, songID: String, completion: @escaping (Result<Void, Error>) -> Void) {
        _ = perform("/rest/updatePlaylist",
                    params: ["playlistId": playlistID, "songIdToAdd": songID],
                    body: EmptyBody.self,
                    cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success:
                NotificationCenter.default.post(name: .mmPlaylistsChanged, object: nil)
                completion(.success(()))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func createPlaylist(name: String, songID: String? = nil, completion: @escaping (Result<Void, Error>) -> Void) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { completion(.failure(SubsonicError.badResponse)); return }
        var params = ["name": trimmed]
        if let sid = songID, !sid.isEmpty { params["songId"] = sid }
        _ = perform("/rest/createPlaylist", params: params, body: EmptyBody.self,
                    cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success:
                NotificationCenter.default.post(name: .mmPlaylistsChanged, object: nil)
                completion(.success(()))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func deletePlaylist(playlistID: String, completion: @escaping (Result<Void, Error>) -> Void) {
        _ = perform("/rest/deletePlaylist", params: ["id": playlistID], body: EmptyBody.self,
                    cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success:
                NotificationCenter.default.post(name: .mmPlaylistsChanged, object: nil)
                completion(.success(()))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    func removeSongFromPlaylist(playlistID: String, songIndex: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        _ = perform("/rest/updatePlaylist",
                    params: ["playlistId": playlistID, "songIndexToRemove": String(songIndex)],
                    body: EmptyBody.self,
                    cachePolicy: .reloadIgnoringLocalCacheData) { result in
            switch result {
            case .success:
                NotificationCenter.default.post(name: .mmPlaylistsChanged, object: nil)
                completion(.success(()))
            case .failure(let e): completion(.failure(e))
            }
        }
    }

    /// Scrobble 上报（submission=false 正在播放；submission=true 计入播放次数与最近/最常播放）
    func scrobble(songID: String, submission: Bool) {
        guard isConfigured, !songID.isEmpty else { return }
        _ = perform("/rest/scrobble",
                    params: ["id": songID, "submission": submission ? "true" : "false"],
                    body: EmptyBody.self,
                    cachePolicy: .reloadIgnoringLocalCacheData) { _ in }
    }
}

// MARK: - 收藏状态缓存（只保存歌曲 ID，Song 模型保持 6 字段）

final class FavoritesStore {
    static let shared = FavoritesStore()
    private let key = "mm_favorite_ids"
    private var ids: Set<String>
    private var pending = Set<String>()
    private(set) var isLoaded = false
    private var isLoading = false

    private init() {
        ids = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        NotificationCenter.default.addObserver(forName: .mmServerConfigChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.ids = []
            self.isLoaded = false
            self.persistAndNotify()
            self.refresh()
        }
    }

    func contains(_ id: String) -> Bool { return ids.contains(id) }
    var count: Int { return ids.count }

    func refresh(completion: ((Error?) -> Void)? = nil) {
        guard SubsonicAPI.shared.isConfigured else { return }
        if isLoading && completion == nil { return }
        isLoading = true
        _ = SubsonicAPI.shared.getStarredSongs { [weak self] result in
            self?.isLoading = false
            if case .failure(let e) = result { completion?(e) } else { completion?(nil) }
        }
    }

    func replace(with list: [String]) {
        var next = Set(list)
        for id in pending {
            if ids.contains(id) { next.insert(id) } else { next.remove(id) }
        }
        isLoaded = true
        guard next != ids else { return }
        ids = next
        persistAndNotify()
    }

    /// 乐观更新，失败时回滚
    func set(_ id: String, starred: Bool, completion: @escaping (Error?) -> Void) {
        guard !pending.contains(id) else { return }
        pending.insert(id)
        apply(id, starred)
        SubsonicAPI.shared.star(songID: id, starred: starred) { [weak self] result in
            guard let self = self else { return }
            self.pending.remove(id)
            if case .failure(let e) = result {
                self.apply(id, !starred)
                completion(e)
            } else {
                completion(nil)
            }
        }
    }

    private func apply(_ id: String, _ on: Bool) {
        if on { ids.insert(id) } else { ids.remove(id) }
        persistAndNotify()
    }

    private func persistAndNotify() {
        UserDefaults.standard.set(Array(ids), forKey: key)
        NotificationCenter.default.post(name: .mmFavoritesChanged, object: nil)
    }
}
