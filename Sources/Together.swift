import UIKit

// «شاهد مع صديقك» — the engine. Same service, same endpoints and same protocol as the Android app
// (CigramTogetherApi / CigramTogetherWs / CigramTogetherSession), so an iPhone and an Android phone can sit in one room.
//
//  - every network call runs off the main thread and answers on it; nothing here ever throws to the caller;
//  - the account token goes ONLY in the Authorization header (never in a link), and a 401 is never treated as «sign the viewer out»;
//  - the reference playback state is decided by the server alone: this file never edits it locally.

// MARK: - small JSON helpers

extension Dictionary where Key == String {
    func str(_ k: String, _ def: String = "") -> String {
        if let s = self[k] as? String { return s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return def
    }

    func int(_ k: String, _ def: Int = 0) -> Int {
        if let n = self[k] as? NSNumber { return n.intValue }
        if let s = self[k] as? String, let v = Int(s) { return v }
        return def
    }

    func i64(_ k: String, _ def: Int64 = 0) -> Int64 {
        if let n = self[k] as? NSNumber { return n.int64Value }
        if let s = self[k] as? String, let v = Int64(s) { return v }
        return def
    }

    func flag(_ k: String, _ def: Bool = false) -> Bool {
        if let n = self[k] as? NSNumber { return n.boolValue }
        if let s = self[k] as? String { return s == "true" || s == "1" }
        return def
    }

    func obj(_ k: String) -> [String: Any]? { return self[k] as? [String: Any] }

    func list(_ k: String) -> [[String: Any]] { return (self[k] as? [[String: Any]]) ?? [] }
}

// MARK: - REST

enum TogetherAPI {
    /// The rooms service (cigram-together-api). Empty = the feature is off.
    static let base = "https://cigram-together-api.wwq-mixtv.workers.dev"
    static var enabled: Bool { return base.hasPrefix("https://") }

    struct Result {
        var ok = false
        var code = 0
        var json: [String: Any] = [:]
        var error = ""
        var message = ""
        var offline = false
        /// The server refuses the token for real (the only case that means «sign in again»).
        var authRejected: Bool { return code == 401 && (error == "invalid_token" || error == "login_required") }

        static func failure(_ message: String) -> Result {
            var r = Result()
            r.message = message
            return r
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    static func get(_ path: String, _ done: @escaping (Result) -> Void) { run("GET", path, nil, nil, done) }

    static func post(_ path: String, _ body: [String: Any] = [:], idempotency: String? = nil, _ done: ((Result) -> Void)? = nil) {
        run("POST", path, body, idempotency, done ?? { _ in })
    }

    private static func run(_ method: String, _ path: String, _ body: [String: Any]?, _ idem: String?,
                            _ done: @escaping (Result) -> Void) {
        request(method, path, body, idem, token: Account.shared.token) { first in
            // a 401 that the account can heal silently (the kept sign-in) is retried once with the fresh token
            if first.authRejected && Account.shared.canRenew {
                Account.shared.renew { fresh in
                    guard let t = fresh else { DispatchQueue.main.async { done(first) }; return }
                    request(method, path, body, idem, token: t) { second in DispatchQueue.main.async { done(second) } }
                }
                return
            }
            DispatchQueue.main.async { done(first) }
        }
    }

    private static func request(_ method: String, _ path: String, _ body: [String: Any]?, _ idem: String?, token: String?,
                                _ done: @escaping (Result) -> Void) {
        var r = Result()
        guard enabled, let url = URL(string: base + path) else {
            r.offline = true
            r.message = "ميزة المشاهدة مع صديق غير مفعّلة حالياً."
            done(r)
            return
        }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Cigram-iOS/" + AppInfo.version, forHTTPHeaderField: "X-Cigram-Client")
        if let t = token, !t.isEmpty { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        if let i = idem, !i.isEmpty { req.setValue(i, forHTTPHeaderField: "Idempotency-Key") }
        if let b = body {
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: b)
        }
        session.dataTask(with: req) { data, resp, err in
            if let http = resp as? HTTPURLResponse {
                r.code = http.statusCode
                if let d = data, d.count <= 256 * 1024,
                   let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { r.json = j }
                r.ok = http.statusCode >= 200 && http.statusCode < 300 && r.json.flag("ok", true)
                r.error = r.json.str("error")
                r.message = r.json.str("message")
                if !r.ok && r.message.isEmpty { r.message = friendly(http.statusCode, r.error) }
            } else {
                r.offline = true
                let code = (err as NSError?)?.code ?? 0
                if code == NSURLErrorTimedOut { r.message = "انتهت مهلة الاتصال. حاول مرة أخرى." }
                else if code == NSURLErrorNotConnectedToInternet || code == NSURLErrorCannotFindHost { r.message = "لا يوجد اتصال بالإنترنت." }
                else { r.message = "تعذر الاتصال بخدمة المشاهدة المشتركة." }
            }
            done(r)
        }.resume()
    }

    static func friendly(_ code: Int, _ error: String) -> String {
        switch error {
        case "room_full": return "الغرفة مكتملة."
        case "banned": return "لا يمكنك الانضمام لهذه الغرفة."
        case "code_expired", "bad_code": return "رمز الدعوة غير صحيح أو منتهٍ."
        case "room_closed": return "أُغلقت الغرفة."
        default: break
        }
        if code == 401 { return "انتهت الجلسة. سجّل الدخول من جديد." }
        if code == 429 { return "محاولات كثيرة. انتظر قليلاً." }
        if code == 503 { return "الخدمة غير متاحة حالياً. حاول بعد قليل." }
        if code >= 500 { return "الخادم مشغول. حاول بعد قليل." }
        return "تعذر إكمال الطلب."
    }
}

// MARK: - WebSocket

/// The live channel of a room. The token travels in the handshake header; a heartbeat every 25 s; reconnects with a growing delay.
final class TogetherSocket: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onMessage: (([String: Any]) -> Void)?
    var onClosed: ((Bool) -> Void)?
    private(set) var isOpen = false

    private let roomId: String
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var attempt = 0
    private var active = false
    private var generation = 0
    private var reconnectPending = false

    init(roomId: String) {
        self.roomId = roomId
        super.init()
    }

    func start() {
        guard !active else { return }
        active = true
        connect()
    }

    func stop() {
        active = false
        generation += 1
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        isOpen = false
    }

    @discardableResult
    func send(_ o: [String: Any]) -> Bool {
        guard isOpen, let t = task, let d = try? JSONSerialization.data(withJSONObject: o),
              let s = String(data: d, encoding: .utf8) else { return false }
        t.send(.string(s)) { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.dropped(authFailed: false) } }
        }
        return true
    }

    private func connect() {
        reconnectPending = false
        guard active else { return }
        guard let token = Account.shared.token, !token.isEmpty else {
            onClosed?(true)
            return
        }
        let host = TogetherAPI.base.replacingOccurrences(of: "https://", with: "")
        guard let url = URL(string: "wss://" + host + "/rooms/" + roomId + "/ws") else { return }
        generation += 1
        let gen = generation
        if session == nil { session = URLSession(configuration: .default, delegate: self, delegateQueue: OperationQueue.main) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.setValue("CigramTogether/1 iOS", forHTTPHeaderField: "User-Agent")
        guard let t = session?.webSocketTask(with: req) else { return }
        task = t
        t.resume()
        receive(t, gen)
    }

    private func receive(_ t: URLSessionWebSocketTask, _ gen: Int) {
        t.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, gen == self.generation else { return }
                switch result {
                case .success(let message):
                    var text: String?
                    switch message {
                    case .string(let s): text = s
                    case .data(let d): text = String(data: d, encoding: .utf8)
                    @unknown default: text = nil
                    }
                    if let s = text, s.hasPrefix("{"), let d = s.data(using: .utf8),
                       let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
                        self.onMessage?(o)
                    }
                    self.receive(t, gen)
                case .failure:
                    self.dropped(authFailed: false)
                }
            }
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol proto: String?) {
        guard webSocketTask === task else { return }
        isOpen = true
        attempt = 0
        startPing()
        onOpen?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === task else { return }
        dropped(authFailed: false)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.task, error != nil else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        dropped(authFailed: status == 401 || status == 403)
    }

    private func startPing() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            self?.task?.send(.string("ping")) { _ in }
        }
    }

    private func dropped(authFailed: Bool) {
        let wasOpen = isOpen
        isOpen = false
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        if wasOpen || authFailed { onClosed?(authFailed) }
        guard active, !reconnectPending else { return }
        reconnectPending = true
        attempt += 1
        let delay: TimeInterval = authFailed ? 60 : min(30, Double(1 << min(attempt, 5))) + Double.random(in: 0..<0.7)
        generation += 1
        let gen = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self = self, self.active, gen == self.generation else { return }
            self.connect()
        }
    }
}

// MARK: - the session

/// What a screen listens to. All callbacks come on the main thread.
protocol TogetherListener: AnyObject {
    /// A new snapshot / state of the room (`cause` = why it changed: play, seek, episode.changed … or "").
    func togetherRoom(_ room: [String: Any], cause: String)
    func togetherChat(_ message: [String: Any])
    /// Anything else: join.request, ctl.request, wait.request, reaction, moment, kicked, room.closed, presence, ready …
    func togetherEvent(_ type: String, _ event: [String: Any])
    func togetherConnection(_ connected: Bool)
}

/// The room this app is in right now (one at a time). Screens come and go, the session stays.
final class TogetherSession {
    static let shared = TogetherSession()

    typealias Ack = (_ ok: Bool, _ error: String, _ message: String, _ raw: [String: Any]) -> Void

    private final class Weak {
        weak var value: TogetherListener?
        init(_ v: TogetherListener) { value = v }
    }

    private var listeners: [Weak] = []
    private var acks: [String: Ack] = [:]
    private var socket: TogetherSocket?
    private var timeTimer: Timer?
    private var offsetMs: Double = 0              // serverNow ≈ now + offsetMs
    private var bestRtt: Double = .greatestFiniteMagnitude

    private(set) var roomId = ""
    private(set) var room: [String: Any]?
    private(set) var connected = false
    private(set) var chat: [[String: Any]] = []

    // MARK: state

    var active: Bool { return !roomId.isEmpty && room != nil }
    var role: String { return room?.str("role") ?? "" }
    var isOwner: Bool { return role == "owner" }
    var epoch: Int { return room?.int("epoch") ?? 0 }
    var content: [String: Any]? { return room?.obj("content") }
    var sharedControl: Bool { return room?.flag("shared_control") ?? false }
    var canControl: Bool { return isOwner || sharedControl }
    var other: [String: Any]? {
        guard let r = room else { return nil }
        return isOwner ? r.obj("guest") : r.obj("owner")
    }
    var me: [String: Any]? {
        guard let r = room else { return nil }
        return isOwner ? r.obj("owner") : r.obj("guest")
    }
    var myUid: String { return me?.str("uid") ?? "" }

    var serverNowMs: Double { return Date().timeIntervalSince1970 * 1000 + offsetMs }

    /// The reference position now (ms), from the server's state and the clock offset.
    var referencePositionMs: Double {
        guard let pb = room?.obj("playback") else { return 0 }
        var pos = Double(pb.i64("position_ms"))
        if pb.str("status") == "playing" { pos += max(0, serverNowMs - Double(pb.i64("ref_ms"))) }
        return max(0, pos)
    }

    /// ms until the synchronized start (0 = started, or none scheduled).
    var msUntilStart: Double {
        guard let pb = room?.obj("playback") else { return 0 }
        let at = Double(pb.i64("start_at"))
        return at <= 0 ? 0 : max(0, at - serverNowMs)
    }

    // MARK: listeners

    func register(_ l: TogetherListener) {
        listeners.removeAll { $0.value == nil }
        if !listeners.contains(where: { $0.value === l }) { listeners.append(Weak(l)) }
    }

    func unregister(_ l: TogetherListener) {
        listeners.removeAll { $0.value == nil || $0.value === l }
    }

    private func each(_ f: (TogetherListener) -> Void) {
        for w in listeners { if let l = w.value { f(l) } }
    }

    // MARK: lifecycle

    func adopt(_ newRoom: [String: Any]?) {
        guard let r = newRoom else { return }
        let id = r.str("id")
        if id != roomId {
            chat.removeAll()
            roomId = id
        }
        room = r
    }

    func connect() {
        guard !roomId.isEmpty, socket == nil else { return }
        let s = TogetherSocket(roomId: roomId)
        s.onOpen = { [weak self] in
            guard let self = self else { return }
            self.connected = true
            self.bestRtt = .greatestFiniteMagnitude
            self.sendTimeProbe()
            self.timeTimer?.invalidate()
            self.timeTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.sendTimeProbe() }
            self.each { $0.togetherConnection(true) }
        }
        s.onMessage = { [weak self] m in self?.handle(m) }
        s.onClosed = { [weak self] _ in
            guard let self = self else { return }
            self.connected = false
            self.timeTimer?.invalidate()
            self.each { $0.togetherConnection(false) }
        }
        socket = s
        s.start()
    }

    /// Leaves the room locally (call the leave / close endpoint first when the server must know).
    func reset() {
        timeTimer?.invalidate()
        timeTimer = nil
        socket?.stop()
        socket = nil
        connected = false
        roomId = ""
        room = nil
        chat.removeAll()
        acks.removeAll()
        bestRtt = .greatestFiniteMagnitude
    }

    // MARK: commands

    /// Sends a command over the socket; the ack comes from the server (or after 8 s as a timeout).
    func cmd(_ type: String, _ fields: [String: Any] = [:], _ ack: Ack? = nil) {
        var msg = fields
        msg["t"] = type
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        msg["id"] = id
        guard let s = socket, s.isOpen else {
            ack?(false, "offline", "غير متصل بالغرفة حالياً.", [:])
            return
        }
        if let a = ack {
            acks[id] = a
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                if let late = self?.acks.removeValue(forKey: id) { late(false, "timeout", "لم يصل رد من الخادم.", [:]) }
            }
        }
        if !s.send(msg), let a = acks.removeValue(forKey: id) { a(false, "offline", "غير متصل بالغرفة حالياً.", [:]) }
    }

    func sync() {
        cmd("sync")
        sendTimeProbe()
    }

    private func sendTimeProbe() {
        _ = socket?.send(["t": "time", "client_ms": Int64(ProcessInfo.processInfo.systemUptime * 1000)])
    }

    // MARK: incoming

    private func handle(_ m: [String: Any]) {
        let t = m.str("t")
        switch t {
        case "ack":
            if let a = acks.removeValue(forKey: m.str("id")) { a(m.flag("ok"), m.str("error"), m.str("message"), m) }
            return
        case "time":
            let rtt = ProcessInfo.processInfo.systemUptime * 1000 - Double(m.i64("client_ms"))
            if rtt >= 0 && rtt < bestRtt + 40 {
                if rtt < bestRtt { bestRtt = rtt }
                offsetMs = Double(m.i64("server_ms")) + rtt / 2 - Date().timeIntervalSince1970 * 1000
            }
            return
        case "snapshot", "state":
            if let r = m.obj("room") {
                room = r
                if t == "snapshot" && m.i64("server_ms") > 0 && bestRtt == .greatestFiniteMagnitude {
                    offsetMs = Double(m.i64("server_ms")) - Date().timeIntervalSince1970 * 1000
                }
                let cause = m.str("cause")
                each { $0.togetherRoom(r, cause: cause) }
            }
            return
        case "chat":
            if let msg = m.obj("message") {
                chat.append(msg)
                if chat.count > 300 { chat.removeFirst() }
                each { $0.togetherChat(msg) }
            }
            return
        case "ready":
            if let ready = m.obj("ready") { room?["ready"] = ready }
        case "presence":
            if let presence = m.obj("presence") { room?["presence"] = presence }
        case "room.closed", "kicked":
            socket?.stop()
            socket = nil
            connected = false
        default:
            break
        }
        each { $0.togetherEvent(t, m) }
    }

    // MARK: helpers

    static func clock(_ ms: Double) -> String {
        let s = Int(max(0, ms / 1000))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}

// MARK: - the content of a room (metadata only: every phone finds the stream in its own catalogue)

enum TogetherContent {
    /// {type, content_id, title, poster, [series_id, series_title, season, episode]} — the same shape the Android app sends.
    static func content(for show: Show, episode: CatalogItem?) -> [String: Any] {
        var c: [String: Any] = [:]
        c["type"] = episode == nil ? "movie" : "episode"
        c["content_id"] = show.contentId.isEmpty ? show.title : show.contentId
        c["title"] = show.title
        c["poster"] = show.posterURL?.absoluteString ?? ""
        if let e = episode {
            c["series_id"] = show.contentId.isEmpty ? show.title : show.contentId
            c["series_title"] = show.title
            c["season"] = e.season <= 0 ? 1 : e.season
            c["episode"] = e.episode
        }
        return c
    }

    /// Finds the title this room plays in the catalogue of THIS phone (by id first, then by name).
    static func find(_ content: [String: Any]) -> (show: Show, episode: CatalogItem?)? {
        let isEpisode = content.str("type") == "episode"
        let shows = CatalogStore.shared.shows
        if !isEpisode {
            let id = content.str("content_id"), title = content.str("title")
            let hit = shows.first(where: { !$0.isSeries && !id.isEmpty && $0.head.id == id })
                ?? shows.first(where: { !$0.isSeries && !title.isEmpty && CatalogueParser.normalize($0.title) == CatalogueParser.normalize(title) })
            guard let s = hit, !s.head.video.isEmpty else { return nil }
            return (s, nil)
        }
        let sid = content.str("series_id"), stitle = content.str("series_title").isEmpty ? content.str("title") : content.str("series_title")
        let series = shows.first(where: { $0.isSeries && !sid.isEmpty && ($0.key == sid || $0.head.id == sid || $0.head.seriesId == sid) })
            ?? shows.first(where: { $0.isSeries && !stitle.isEmpty && CatalogueParser.normalize($0.title) == CatalogueParser.normalize(stitle) })
        guard let s = series else { return nil }
        let season = max(1, content.int("season", 1)), num = content.int("episode")
        guard let ep = s.episodes.first(where: { max(1, $0.season) == season && $0.episode == num }), !ep.video.isEmpty else { return nil }
        return (s, ep)
    }

    /// The real next episode after the room's one (it may belong to the next season); nil = none is available.
    static func next(after content: [String: Any]) -> [String: Any]? {
        guard content.str("type") == "episode", let found = find(content), let ep = found.episode else { return nil }
        let eps = found.show.episodes
        guard let i = eps.firstIndex(where: { $0.season == ep.season && $0.episode == ep.episode }) else { return nil }
        var j = i + 1
        while j < eps.count {
            if !eps[j].video.isEmpty { return TogetherContent.content(for: found.show, episode: eps[j]) }
            j += 1
        }
        return nil
    }

    static func episodes(of content: [String: Any]) -> [[String: Any]] {
        guard let found = find(content) else { return [] }
        return found.show.episodes.map { TogetherContent.content(for: found.show, episode: $0) }
    }

    static func label(_ c: [String: Any]?) -> String {
        guard let c = c else { return "" }
        if c.str("type") == "episode" {
            let t = c.str("series_title").isEmpty ? c.str("title") : c.str("series_title")
            return t + " — الموسم " + String(max(1, c.int("season", 1))) + " الحلقة " + String(c.int("episode"))
        }
        return c.str("title")
    }

    /// «تعال نشاهد سوه على سيكرام!» — the invitation text (the code and the cigram:// link).
    static func shareText(code: String) -> String {
        return "تعال نشاهد سوه على سيكرام!\nرمز الغرفة: " + code + "\nافتح الرابط للانضمام: cigram://together?code=" + code
    }
}
