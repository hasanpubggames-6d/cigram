import UIKit
import AVFoundation

// «شاهد مع صديقك» inside THE player. The room does not get a second player: it runs inside PlayerViewController, so every
// button of the original player (play, ±10 s, the seek bar, lock, rotate, Picture in Picture, AirPlay, the quality / subtitle chips)
// is the same one, and the Android together screen is added on top of it:
//   - the white chat glyph at the LEFT edge and the chat panel,
//   - the «|» handle at the RIGHT edge and the smart panel (watch settings that are yours alone, episodes, room tools),
//   - one reference clock: the SERVER decides play / pause / position; this phone only follows it (and corrects its drift with
//     0.95x / 1.05x for a small gap, one seek for a gap over 2 s). Only the owner of the room controls play, pause and seeking.
// Quality, subtitles, subtitle size, screen dimensions and the floating messages are per viewer and stay on this iPhone.

private final class DialogBox { weak var dialog: CigramDialog? }

final class TogetherController: NSObject, TogetherListener {
    weak var player: PlayerViewController?
    private let session = TogetherSession.shared

    // the reference clock
    private var loadedEpoch = -1
    private var readySentEpoch = -1
    private var readyAcked = false
    private var lastReadyAttempt = Date.distantPast
    private var waitStarted: Date? = Date()
    private(set) var prepared = false
    private var ended = false
    private var localBuffering = false
    private var blocking = false
    private var leaving = false
    private var attached = false
    private var tick: Timer?
    private var startWork: DispatchWorkItem?
    private var shownRequests = Set<String>()
    private var historyLoaded = Set<Int>()

    // what is on screen
    private var unread = 0
    private(set) var chatOpen = false
    private(set) var panelOpen = false
    private var focusMode = false
    private var floatingOn = true
    private let floatKey = "cg.tg.floating"

    private let chatIcon = UIControl()
    private let glyph = TogetherChatGlyph()
    private let badge = UILabel()
    private let handle = UIControl()
    private let handleBar = UIView()
    private let floatBox = UIView()
    private var floatRows: [UIView] = []
    private let overlay = UIView()
    private let overlayLabel = UILabel()
    private let chatPanel = TogetherChatPanel()
    private let smartPanel = TogetherSmartPanel()

    private let reactions = ["like", "laugh", "wow", "clap", "sad"]
    private let reactionEmoji = ["👍", "😂", "😮", "👏", "😢"]

    init(player: PlayerViewController) {
        self.player = player
        super.init()
    }

    deinit {
        tick?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - attaching to the player

    /// Called by the player once its own controls exist and before it starts loading.
    func attach() {
        guard let p = player, !attached else { return }
        attached = true
        loadedEpoch = session.epoch
        waitStarted = Date()
        floatingOn = (UserDefaults.standard.object(forKey: floatKey) as? Bool) ?? true

        chatIcon.frame = CGRect(x: 0, y: 0, width: 48, height: 48)
        glyph.frame = CGRect(x: 9, y: 9, width: 30, height: 30)
        chatIcon.addSubview(glyph)
        badge.font = Theme.font(10, .bold)
        badge.textColor = .white
        badge.textAlignment = .center
        badge.backgroundColor = TG.red
        badge.layer.cornerRadius = 9
        badge.clipsToBounds = true
        badge.isHidden = true
        chatIcon.addSubview(badge)
        chatIcon.accessibilityLabel = "المحادثة"
        chatIcon.addTarget(self, action: #selector(chatIconTapped), for: .touchUpInside)

        handle.frame = CGRect(x: 0, y: 0, width: 36, height: 72)
        handleBar.backgroundColor = .white
        handleBar.layer.cornerRadius = 2.5
        handleBar.layer.shadowColor = UIColor.black.cgColor
        handleBar.layer.shadowOpacity = 0.5
        handleBar.layer.shadowRadius = 3
        handleBar.layer.shadowOffset = CGSize(width: 0, height: 1)
        handleBar.frame = CGRect(x: 15.5, y: 15, width: 5, height: 42)
        handleBar.isUserInteractionEnabled = false
        handle.addSubview(handleBar)
        handle.accessibilityLabel = "إعدادات المشاهدة"
        handle.addTarget(self, action: #selector(handleTapped), for: .touchUpInside)

        floatBox.isUserInteractionEnabled = false
        floatBox.clipsToBounds = false

        overlay.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        overlay.isUserInteractionEnabled = false
        overlay.isHidden = true
        overlayLabel.font = Theme.font(16, .bold)
        overlayLabel.textColor = .white
        overlayLabel.textAlignment = .center
        overlayLabel.numberOfLines = 0
        overlay.addSubview(overlayLabel)

        chatPanel.isHidden = true
        chatPanel.onClose = { [weak self] in self?.toggleChat(false) }
        chatPanel.onSend = { [weak self] t in self?.sendChat(t) }
        smartPanel.isHidden = true

        // the overlay sits under the player's own controls (the close button stays reachable); the glyph, the handle and the panels
        // sit under the spinner, the status line and the error panel, which must stay on top
        p.view.insertSubview(overlay, belowSubview: p.controls)
        for v in [chatIcon, handle, floatBox, chatPanel, smartPanel] as [UIView] { p.view.insertSubview(v, belowSubview: p.spinner) }

        p.speedChip.isHidden = true                    // the speed belongs to the room clock
        p.settingsButton.isHidden = true               // the «|» handle is the settings gear of the room
        refreshRoleUI()

        session.register(self)
        session.connect()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.onTick() }
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        loadHistory()
        chatPanel.addSystemLine("— " + TogetherContent.label(session.content) + " —")
        p.view.setNeedsLayout()
    }

    /// The player is closing (any way): the room is left, the timers stop.
    func detach() {
        guard attached else { return }
        attached = false
        tick?.invalidate()
        tick = nil
        startWork?.cancel()
        NotificationCenter.default.removeObserver(self)
        session.unregister(self)
        if !leaving {
            leaving = true
            let id = session.roomId
            if !id.isEmpty { TogetherAPI.post("/rooms/" + id + (session.isOwner ? "/close" : "/leave")) }
            session.reset()
        }
        chatIcon.removeFromSuperview()
        handle.removeFromSuperview()
        floatBox.removeFromSuperview()
        chatPanel.removeFromSuperview()
        smartPanel.removeFromSuperview()
        overlay.removeFromSuperview()
    }

    // MARK: - layout

    func layout() {
        guard let p = player, attached else { return }
        let b = p.view.bounds
        let s = p.view.safeAreaInsets
        let left = max(10, s.left + 4)
        let right = b.width - max(6, s.right + 2)
        chatIcon.frame = CGRect(x: left, y: (b.height - 48) / 2, width: 48, height: 48)
        handle.frame = CGRect(x: right - 36, y: (b.height - 72) / 2, width: 36, height: 72)
        let topY = max(s.top, 8)
        floatBox.frame = CGRect(x: left + 56, y: topY + 56, width: min(300, max(120, b.width - left - 90)), height: 170)
        layoutFloatRows()
        let cw = min(330, b.width * 0.9)
        chatPanel.frame = CGRect(x: 0, y: 0, width: cw, height: b.height)
        let sw = min(340, b.width * 0.9)
        smartPanel.frame = CGRect(x: b.width - sw, y: 0, width: sw, height: b.height)
        overlay.frame = b
        overlayLabel.frame = CGRect(x: 30, y: b.height / 2 - 70, width: b.width - 60, height: 140)
        layoutBadge()
    }

    private func layoutBadge() {
        let t = badge.text ?? ""
        let w = max(18, (t as NSString).size(withAttributes: [.font: badge.font as Any]).width + 10)
        badge.frame = CGRect(x: 48 - w, y: 0, width: w, height: 18)
    }

    /// Touches on the glyph, the handle and the panels belong to them, never to the player's tap / drag gestures.
    func blocks(_ touch: UITouch) -> Bool {
        var v: UIView? = touch.view
        while let x = v {
            if x === chatPanel || x === smartPanel || x === chatIcon || x === handle { return true }
            v = x.superview
        }
        return false
    }

    /// A tap on the video while the smart panel is open closes the panel (and does nothing else).
    func consumeTap() -> Bool {
        if panelOpen {
            togglePanel(false)
            return true
        }
        return false
    }

    // MARK: - the role of this phone

    var iControl: Bool { return session.isOwner }

    /// The guest only watches (and writes): the buttons that move the film are hidden and the bar is for display.
    func refreshRoleUI() {
        guard let p = player, attached else { return }
        if !iControl {
            for v in [p.playButton, p.backButton, p.forwardButton] as [UIView] { v.isHidden = true }
        }
        p.seekBar.isUserInteractionEnabled = iControl
        p.prevButton.isHidden = true
        p.nextButton.isHidden = true
        p.episodesButton.isHidden = true
        p.settingsButton.isHidden = true
        refreshEdge()
        p.view.setNeedsLayout()
    }

    /// The glyph and the handle disappear only when the screen is locked.
    func refreshEdge() {
        guard attached, let p = player else { return }
        let locked = p.controlsLocked
        chatIcon.isHidden = locked || chatOpen
        handle.isHidden = locked || panelOpen
        badge.isHidden = unread == 0 || focusMode
        badge.text = unread > 99 ? "99+" : String(unread)
        layoutBadge()
        if locked {
            if chatOpen { toggleChat(false) }
            if panelOpen { togglePanel(false) }
        }
    }

    // MARK: - the player tells us

    /// A stream is ready to play on this phone: tell the room, then follow the room.
    func becameReady() {
        prepared = true
        if readySentEpoch != loadedEpoch {
            readySentEpoch = loadedEpoch
            sendReady()
        }
        if playbackStatus == "loading" { showOverlay(waitingText()) } else { hideOverlay() }
        applyRoom(session.room, cause: "ready")
    }

    /// The player went into / out of buffering: the friend is told (once per stall).
    func playerStateChanged() {
        guard let p = player, prepared else { return }
        let waiting = p.player.timeControlStatus == .waitingToPlayAtSpecifiedRate && p.wantsPlay
        if waiting && !localBuffering {
            localBuffering = true
            sendBuffering(true)
        } else if !waiting && localBuffering {
            localBuffering = false
            sendBuffering(false)
        }
    }

    /// The film reached its end on this phone.
    func onEnded() {
        guard let p = player, !ended else { return }
        ended = true
        p.wantsPlay = false
        p.userPaused = true
        p.refreshPlayButton()
        p.saveProgress()
        guard !leaving else { return }
        if session.room?.obj("pending_change") != nil { return }
        if let next = TogetherContent.next(after: session.content ?? [:]) {
            proposeEpisode(next, fromEnd: true)
            return
        }
        let isMovie = session.content?.str("type") == "movie"
        dialog(icon: "checkmark.circle.fill", tint: TG.green, title: isMovie ? "انتهى الفيلم" : "انتهت الحلقات المتوفرة",
               message: "شكراً على المشاهدة سوه!",
               actions: [CigramDialog.Action("مغادرة الغرفة", .primary, color: TG.green) { [weak self] in self?.leaveNow(alreadyClosed: false) },
                         CigramDialog.Action("ابقَ في الغرفة", .secondary)])
    }

    /// The app is back in front: a fresh snapshot, never an old command.
    func resync() {
        guard attached, !leaving else { return }
        session.sync()
        applyRoom(session.room, cause: "resume")
    }

    // MARK: - applying the authoritative state

    private var playbackStatus: String { return session.room?.obj("playback")?.str("status") ?? "" }

    private func applyRoom(_ roomOpt: [String: Any]?, cause: String) {
        guard let p = player, attached, !leaving, let room = roomOpt else { return }
        let ep = room.int("epoch")
        if ep != loadedEpoch {
            if ep > 0 {
                let change = loadedEpoch >= 0
                loadEpoch(room)
                chatPanel.addSystemLine((change ? "— بدأت الحلقة التالية: " : "— ") + TogetherContent.label(room.obj("content")) + " —")
            }
            return
        }
        refreshRoleUI()
        guard let pb = room.obj("playback") else { return }
        let status = pb.str("status")
        p.refreshPlayButton()
        handleRequests(room)
        if panelOpen && cause != "tick" { rebuildSmartPanel() }
        guard p.isReady, prepared, !blocking else { return }

        startWork?.cancel()
        if status == "loading" {
            p.player.pause()
            p.wantsPlay = false
            p.refreshPlayButton()
            showOverlay(waitingText())
            return
        }
        hideOverlay()
        let target = session.referencePositionMs / 1000
        let cur = p.currentSeconds()
        if status == "paused" {
            p.wantsPlay = false
            p.player.pause()
            setRate(1)
            if abs(cur - target) > 0.3 { p.seek(to: target) }
            p.refreshPlayButton()
            return
        }
        let wait = session.msUntilStart
        if wait > 0 {                                            // a synchronized start: both phones begin at the same instant
            p.wantsPlay = false
            p.player.pause()
            p.seek(to: Double(pb.i64("position_ms")) / 1000)
            let work = DispatchWorkItem { [weak self] in self?.applyRoom(self?.session.room, cause: "start") }
            startWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wait / 1000, execute: work)
            return
        }
        if abs(cur - target) > 0.6 { p.seek(to: target) }
        setRate(1)
        if !ended {
            p.wantsPlay = true
            p.userPaused = false
            p.startPlay()
            p.refreshPlayButton()
        }
    }

    private func setRate(_ r: Float) {
        guard let p = player, abs(p.speed - r) > 0.001 else { return }
        p.speed = r
        p.applySpeed()
    }

    /// The room moved to another episode (or the first one is being loaded): the same player starts it.
    private func loadEpoch(_ room: [String: Any]) {
        guard let p = player else { return }
        loadedEpoch = room.int("epoch")
        p.saveProgress()
        ended = false
        prepared = false
        blocking = false
        readyAcked = false
        lastReadyAttempt = Date.distantPast
        waitStarted = Date()
        localBuffering = false
        hideOverlay()
        loadHistory()
        guard let c = room.obj("content"), let found = TogetherContent.find(c), found.show.key == p.show.key else {
            p.player.pause()
            p.wantsPlay = false
            showBlockingError("هذا المحتوى غير متوفر على جهازك الآن.\nحدّث التطبيق أو تأكد من الاتصال بالإنترنت.")
            return
        }
        p.episode = found.episode
        Library.shared.record(found.show, episode: found.episode)
        p.sheet?.close(animated: false)
        p.start()
    }

    private func onTick() {
        guard let p = player, attached, !leaving else { return }
        watchdog()
        guard prepared, !blocking, !ended else { return }
        if playbackStatus == "playing" && session.msUntilStart == 0 && p.player.timeControlStatus == .playing {
            let ref = session.referencePositionMs / 1000
            let drift = p.currentSeconds() - ref
            if abs(drift) > 2 {
                p.seek(to: ref)
                setRate(1)
            } else if abs(drift) > 0.35 {
                setRate(drift > 0 ? 0.95 : 1.05)
            } else {
                setRate(1)
            }
        }
    }

    /// Waiting limits: «ready» is sent again until the server records it, and a clear line replaces a dark screen forever.
    private func watchdog() {
        guard let p = player, !leaving, !blocking, !p.closing else { return }
        let now = Date()
        if !prepared {
            if let w = waitStarted, now.timeIntervalSince(w) > 60 {
                waitStarted = nil
                p.showStatus("تجهيز " + ContentNoun.name + " يأخذ وقتاً أطول من المعتاد. تأكد من الإنترنت.", autoHide: 6)
            }
            return
        }
        if playbackStatus != "loading" {
            waitStarted = nil
            return
        }
        if waitStarted == nil { waitStarted = now }
        let waited = now.timeIntervalSince(waitStarted ?? now)
        if session.connected && (!readyAcked || !serverHasMyReady()) && now.timeIntervalSince(lastReadyAttempt) > 3 { sendReady() }
        showOverlay(waitingText() + (waited > 30 ? "\n(اضغط ✕ للمغادرة)" : ""))
        if !p.controlsVisible && !p.controlsLocked { p.showControls(autoHide: false) }
        if waited > 30 && now.timeIntervalSince(lastReadyAttempt) > 10 {
            session.sync()
            sendReady()
        }
    }

    private func sendReady() {
        lastReadyAttempt = Date()
        let ep = loadedEpoch
        session.cmd("ready", ["epoch": ep]) { [weak self] ok, error, _, _ in
            guard let self = self else { return }
            if ep == self.loadedEpoch && (ok || error == "stale_epoch") { self.readyAcked = true }
            if error == "stale_epoch" { self.session.sync() }
        }
    }

    private func sendBuffering(_ on: Bool) { session.cmd("buffering", ["on": on]) }

    private func serverHasMyReady() -> Bool {
        return session.room?.obj("ready")?.flag(session.myUid) ?? false
    }

    private func waitingText() -> String {
        let other = session.other
        let name = (other?.str("name") ?? "").isEmpty ? "صديقك" : (other?.str("name") ?? "صديقك")
        let presence = session.room?.obj("presence")
        if !session.connected { return "جاري الاتصال بالغرفة…" }
        if other == nil { return "بانتظار انضمام صديقك…" }
        if let pr = presence, !pr.flag(other?.str("uid") ?? "", true) { return name + " غير متصل الآن…\nسنبدأ تلقائياً عند رجوعه." }
        return "بانتظار جاهزية " + name + "…"
    }

    private func showOverlay(_ text: String) {
        overlayLabel.text = text
        overlay.isHidden = false
    }

    private func hideOverlay() { overlay.isHidden = true }

    private func showBlockingError(_ text: String) {
        blocking = true
        showOverlay(text + "\n\n(اضغط ✕ للمغادرة)")
        player?.showControls(autoHide: false)
    }

    // MARK: - owner commands (everything goes through the server)

    private var curPosMs: Double { return (player?.currentSeconds() ?? 0) * 1000 }

    func userToggle() {
        guard let p = player else { return }
        if !iControl { toast("التحكم بالتشغيل لصاحب الغرفة فقط."); return }
        guard prepared else { return }
        sendControl(playbackStatus == "playing" ? "pause" : "play", posMs: p.currentSeconds() * 1000)
    }

    func userSet(playing: Bool) {
        guard let p = player else { return }
        if !iControl { toast("التحكم بالتشغيل لصاحب الغرفة فقط."); return }
        guard prepared else { return }
        sendControl(playing ? "play" : "pause", posMs: p.currentSeconds() * 1000)
    }

    func userSkip(_ delta: Double) {
        guard let p = player else { return }
        if !iControl { toast("التحكم بالتشغيل لصاحب الغرفة فقط."); return }
        guard prepared else { return }
        var t = session.referencePositionMs / 1000 + delta
        t = max(0, t)
        if p.duration > 0 { t = min(t, max(0, p.duration - 0.5)) }
        sendControl("seek", posMs: t * 1000)
        p.flashSeek(forward: delta > 0, seconds: Int(abs(delta)))
    }

    func userSeek(_ seconds: Double) {
        guard let p = player else { return }
        if !iControl { toast("التحكم بالتشغيل لصاحب الغرفة فقط."); return }
        guard prepared else { return }
        var t = max(0, seconds)
        if p.duration > 0 { t = min(t, max(0, p.duration - 0.5)) }
        sendControl("seek", posMs: t * 1000)
    }

    private func sendControl(_ type: String, posMs: Double) {
        guard iControl else { toast("التحكم بالتشغيل لصاحب الغرفة فقط."); return }
        session.cmd(type, ["epoch": session.epoch, "position_ms": Int64(max(0, posMs))]) { [weak self] ok, error, message, _ in
            if !ok && error != "stale_epoch" && error != "loading" { self?.toast(message.isEmpty ? "تعذر تنفيذ الأمر." : message) }
        }
    }

    private func forceSync() {
        session.sync()
        if let p = player, prepared { p.seek(to: session.referencePositionMs / 1000) }
        toast("تمت المزامنة")
    }

    private func waitMe() {
        if session.isOwner { toast("أنت صاحب الغرفة: أوقف التشغيل متى شئت."); return }
        let wr = session.room?.obj("wait_request")
        if let w = wr, w.str("from") == session.myUid {
            session.cmd("wait.back") { [weak self] ok, _, _, _ in if !ok { self?.toast("تعذر الإرسال.") } }
            return
        }
        session.cmd("wait.request") { [weak self] ok, _, message, _ in
            self?.toast(ok ? "أرسلنا طلب الانتظار لصاحب الغرفة." : (message.isEmpty ? "تعذر الإرسال." : message))
        }
    }

    // MARK: - the two edge controls

    @objc private func chatIconTapped() { toggleChat(!chatOpen) }
    @objc private func handleTapped() { togglePanel(!panelOpen) }

    func toggleChat(_ open: Bool) {
        guard let p = player else { return }
        if focusMode && open { focusMode = false; floatBox.isHidden = false }
        if open && panelOpen { togglePanel(false) }
        chatOpen = open
        floatBox.isHidden = open || focusMode
        if open {
            unread = 0
            chatPanel.isHidden = false
            chatPanel.alpha = 0
            UIView.animate(withDuration: 0.2) { self.chatPanel.alpha = 1 }
            p.hideTimer?.invalidate()
            chatPanel.scrollToEnd()
        } else {
            chatPanel.dismissKeyboard()
            chatPanel.keyboardInset = 0
            UIView.animate(withDuration: 0.15, animations: { self.chatPanel.alpha = 0 }, completion: { _ in
                if !self.chatOpen { self.chatPanel.isHidden = true }
            })
            p.scheduleHide()
        }
        refreshEdge()
    }

    func togglePanel(_ open: Bool) {
        guard let p = player else { return }
        if open && chatOpen { toggleChat(false) }
        panelOpen = open
        if open {
            rebuildSmartPanel()
            p.hideTimer?.invalidate()
            smartPanel.isHidden = false
            smartPanel.alpha = 0
            UIView.animate(withDuration: 0.2) { self.smartPanel.alpha = 1 }
        } else {
            UIView.animate(withDuration: 0.15, animations: { self.smartPanel.alpha = 0 }, completion: { _ in
                if !self.panelOpen { self.smartPanel.isHidden = true }
            })
            p.scheduleHide()
        }
        refreshEdge()
    }

    @objc private func keyboardChanged(_ n: Notification) {
        guard let p = player, chatOpen,
              let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = max(0, p.view.bounds.maxY - p.view.convert(end, from: nil).minY)
        chatPanel.keyboardInset = overlap
        chatPanel.layoutIfNeeded()
        chatPanel.scrollToEnd()
    }

    // MARK: - the smart panel («|»)

    private func connectionText(_ room: [String: Any]?) -> String {
        let other = session.other
        let presence = room?.obj("presence")
        if !session.connected { return "جاري الاتصال بالغرفة…" }
        guard let o = other else { return "الصديق غادر الغرفة" }
        if let pr = presence, !pr.flag(o.str("uid"), true) { return o.str("name") + " غير متصل — نحاول نرجعه" }
        return "متصل مع " + o.str("name") + (session.isOwner ? " • أنت تتحكم بالتشغيل" : " • التحكم لصاحب الغرفة")
    }

    private func networkLabel() -> String {
        let n = NetworkMonitor.shared
        if !n.isOnline { return "غير متصل" }
        return (n.isExpensive ? "بيانات الهاتف • محدودة" : "Wi‑Fi • غير محدودة") + (n.isConstrained ? " • توفير البيانات" : "")
    }

    private func currentResolution() -> String {
        guard let it = player?.item else { return "—" }
        let h = Int(it.presentationSize.height)
        return h > 0 ? String(h) + "p" : "—"
    }

    private func rebuildSmartPanel() {
        guard let p = player else { return }
        let offset = smartPanel.scrollOffset
        smartPanel.reset()
        let room = session.room
        let c = session.content
        smartPanel.addTitle(TogetherContent.label(c))
        var users: [([String: Any], Bool)] = []
        let presence = room?.obj("presence")
        for key in ["owner", "guest"] {
            if let u = room?.obj(key) { users.append((u, presence?.flag(u.str("uid"), true) ?? true)) }
        }
        smartPanel.addWho(users: users, status: connectionText(room)) { [weak self] in self?.showParticipants() }

        // watch settings: yours alone
        smartPanel.addSection("إعدادات المشاهدة — لك فقط")
        smartPanel.addInfo("الشبكة: " + networkLabel() + "\nالدقة الحالية: " + currentResolution())
        let ph = PlayerPrefs.preferredHeight
        let qSel = ph == 0 ? 0 : (ph >= 2160 ? 1 : (ph <= 720 ? 2 : -1))
        smartPanel.addChoice("الجودة", options: ["تلقائي حسب الشبكة", "أعلى دقة", "توفير البيانات"], selected: qSel) { [weak self] i in
            self?.setQuality(i)
        }
        smartPanel.addChoice("الترجمة", options: ["تعمل", "متوقفة"], selected: p.subSelected >= 0 ? 0 : 1) { [weak self] i in
            self?.setSubtitles(on: i == 0)
        }
        smartPanel.addChoice("حجم الترجمة", options: p.sizeNames(), selected: PlayerPrefs.subtitleSize) { [weak self] i in
            guard let self = self, let p = self.player else { return }
            PlayerPrefs.subtitleSize = i
            p.lastSubText = "\u{0}"
            p.updateSubtitle(at: p.lastPos)
            self.rebuildSmartPanel()
        }
        smartPanel.addChoice("أبعاد الشاشة", options: ["متناسق", "ملء الشاشة", "تمديد"], selected: p.resizeMode) { [weak self] i in
            self?.player?.setResize(i)
            self?.rebuildSmartPanel()
        }
        smartPanel.addChoice("الرسائل فوق الفيديو", options: ["تظهر", "مخفية"], selected: floatingOn ? 0 : 1) { [weak self] i in
            guard let self = self else { return }
            self.floatingOn = i == 0
            UserDefaults.standard.set(self.floatingOn, forKey: self.floatKey)
            self.rebuildSmartPanel()
        }
        smartPanel.addRow("⚙️  كل إعدادات المشغّل") { [weak self] in
            guard let self = self, let p = self.player else { return }
            self.togglePanel(false)
            p.openSheet(p.mainPage())
        }

        // the episodes of a series
        if let c = c, c.str("type") == "episode" {
            smartPanel.addSection("الحلقات")
            var lastSeason = Int.min
            for ep in TogetherContent.episodes(of: c) {
                let s = ep.int("season", 1)
                if s != lastSeason {
                    lastSeason = s
                    smartPanel.addHeader("الموسم " + String(s), color: TG.amber)
                }
                let current = s == c.int("season", 1) && ep.int("episode") == c.int("episode")
                smartPanel.addRow((current ? "▶  " : "") + "الحلقة " + String(ep.int("episode")), highlighted: current) { [weak self] in
                    self?.togglePanel(false)
                    self?.proposeEpisode(ep, fromEnd: false)
                }
            }
        }

        // the room
        smartPanel.addSection("الغرفة")
        smartPanel.addRow("😊  تفاعل") { [weak self] in self?.togglePanel(false); self?.showReactions() }
        smartPanel.addRow("⭐  لحظاتنا") { [weak self] in self?.togglePanel(false); self?.showMoments() }
        if !session.isOwner { smartPanel.addRow("✋  انتظرني") { [weak self] in self?.waitMe() } }
        smartPanel.addRow("🔄  مزامنة الآن") { [weak self] in self?.forceSync() }
        smartPanel.addRow("🎯  وضع التركيز" + (focusMode ? " (يعمل)" : "")) { [weak self] in
            self?.toggleFocus()
            self?.rebuildSmartPanel()
        }
        smartPanel.addRow("🔒  قفل الشاشة") { [weak self] in
            self?.togglePanel(false)
            self?.player?.lockTapped()
        }
        smartPanel.addRow("👥  المشاركون") { [weak self] in self?.showParticipants() }
        if session.isOwner && room?.obj("guest") != nil {
            smartPanel.addRow("إزالة الصديق من الغرفة") { [weak self] in self?.kick(ban: false) }
            smartPanel.addRow("إزالة الصديق وحظره") { [weak self] in self?.kick(ban: true) }
        }
        smartPanel.addRow("إبلاغ عن إساءة") { [weak self] in self?.report() }
        smartPanel.addRow("⎋  مغادرة") { [weak self] in
            self?.togglePanel(false)
            self?.confirmLeave()
        }
        DispatchQueue.main.async { [weak self] in
            self?.smartPanel.layoutIfNeeded()
            self?.smartPanel.scrollOffset = offset
        }
    }

    private func setQuality(_ i: Int) {
        guard let p = player else { return }
        PlayerPrefs.preferredHeight = [0, 2160, 720][min(2, max(0, i))]
        if p.manualHeight > 0 { p.chooseQuality(0) }
        if let it = p.item { p.applyQualityLimits(to: it) }
        p.refreshChips()
        rebuildSmartPanel()
    }

    private func setSubtitles(on: Bool) {
        guard let p = player else { return }
        if on {
            if p.subChoices.isEmpty {
                toast("لا توجد ترجمة لهذا العنوان. أضف ملفاً من «كل إعدادات المشغّل».")
            } else {
                p.selectSubtitle(p.subSelected >= 0 ? p.subSelected : 0)
            }
        } else {
            p.disableSubtitles()
        }
        rebuildSmartPanel()
    }

    private func toggleFocus() {
        focusMode.toggle()
        floatBox.isHidden = focusMode
        if focusMode && chatOpen { toggleChat(false) }
        refreshEdge()
        toast(focusMode ? "وضع التركيز: الرسائل العائمة مخفية والمزامنة مستمرة." : "أُوقف وضع التركيز.")
    }

    // MARK: - chat

    private func sendChat(_ text: String) {
        doSendChat(mid: UUID().uuidString, text: text, posMs: curPosMs, existing: nil)
    }

    private func makeBubble(user: [String: Any]?, text: String, posMs: Double, mine: Bool) -> TogetherChatBubble {
        let b = chatPanel.addBubble(user: user, text: text, posMs: posMs, mine: mine, canSeek: iControl)
        b.onTimeTap = { [weak self] in self?.askGoTo(posMs) }
        return b
    }

    private func doSendChat(mid: String, text: String, posMs: Double, existing: TogetherChatBubble?) {
        let bubble = existing ?? makeBubble(user: session.me, text: text, posMs: posMs, mine: true)
        bubble.alpha = 0.55
        bubble.onTap = nil
        session.cmd("chat", ["message_id": mid, "text": text, "position_ms": Int64(posMs), "epoch": session.epoch]) { [weak self, weak bubble] ok, _, _, _ in
            guard let b = bubble else { return }
            b.alpha = 1
            if ok {
                b.onTap = nil
            } else {
                self?.toast("فشل إرسال الرسالة — اضغط عليها لإعادة المحاولة")
                // the same message_id: the server never shows it twice
                b.onTap = { [weak self, weak b] in self?.doSendChat(mid: mid, text: text, posMs: posMs, existing: b) }
            }
        }
    }

    private func loadHistory() {
        let ep = loadedEpoch
        if historyLoaded.contains(ep) { return }
        historyLoaded.insert(ep)
        chatPanel.clear()
        let eid = session.content?.str("episode_id") ?? ""
        let q = eid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        TogetherAPI.get("/rooms/" + session.roomId + "/messages?episode_id=" + q) { [weak self] r in
            guard let self = self, r.ok, ep == self.loadedEpoch else { return }
            for m in r.json.list("messages") where !m.flag("system") {
                _ = self.makeBubble(user: m, text: m.str("text"), posMs: Double(m.i64("position_ms")), mine: self.session.myUid == m.str("uid"))
            }
        }
    }

    /// A short floating line next to the glyph: the picture and the text, no name.
    private func floatComment(_ m: [String: Any]) {
        guard floatingOn, !focusMode, !chatOpen, let p = player, !p.controlsLocked else { return }
        let text = m.str("text")
        let rtl = TG.isRTL(text)
        let label = UILabel()
        label.text = text
        label.font = Theme.font(13)
        label.textColor = .white
        label.numberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.textAlignment = rtl ? .right : .left
        let maxW = min(240, floatBox.bounds.width - 40)
        let size = label.sizeThatFits(CGSize(width: maxW, height: 60))
        let tw = min(maxW, ceil(size.width))
        let th = ceil(size.height)
        let h = max(30, th + 8)
        let row = UIView(frame: CGRect(x: 0, y: 0, width: 5 + 22 + 8 + tw + 12, height: h))
        row.backgroundColor = UIColor(argb: 0x80000000)
        row.layer.cornerRadius = 16
        row.layer.borderWidth = 1
        row.layer.borderColor = TGInk.bubbleStroke.cgColor
        let av = TogetherAvatar.make(m, size: 22)
        av.translatesAutoresizingMaskIntoConstraints = true
        av.frame = CGRect(x: 5, y: (h - 22) / 2, width: 22, height: 22)
        row.addSubview(av)
        label.frame = CGRect(x: 35, y: (h - th) / 2, width: tw, height: th)
        row.addSubview(label)
        row.alpha = 0
        floatBox.addSubview(row)
        floatRows.insert(row, at: 0)
        while floatRows.count > 3 {
            floatRows.removeLast().removeFromSuperview()
        }
        layoutFloatRows()
        UIView.animate(withDuration: 0.2) { row.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak row] in
            guard let self = self, let r = row else { return }
            self.floatRows.removeAll { $0 === r }
            UIView.animate(withDuration: 0.25, animations: { r.alpha = 0 }, completion: { _ in r.removeFromSuperview() })
            self.layoutFloatRows()
        }
    }

    private func layoutFloatRows() {
        var y: CGFloat = 0
        for r in floatRows {
            r.frame.origin = CGPoint(x: 0, y: y)
            y += r.frame.height + 6
        }
    }

    // MARK: - reactions / moments / participants / room tools

    private func showReactions() {
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.semanticContentAttribute = .forceRightToLeft
        let box = DialogBox()
        for (i, e) in reactionEmoji.enumerated() {
            let kind = reactions[i]
            let b = TogetherButton(frame: .zero)
            b.setTitle(e, for: .normal)
            b.titleLabel?.font = Theme.font(30)
            b.onTap = { [weak self, weak box] in
                self?.session.cmd("reaction", ["kind": kind])
                box?.dialog?.close()
            }
            b.translatesAutoresizingMaskIntoConstraints = false
            b.heightAnchor.constraint(equalToConstant: 52).isActive = true
            row.addArrangedSubview(b)
        }
        box.dialog = dialog(icon: "face.smiling", tint: TG.amber, title: "تفاعل", content: row,
                            actions: [CigramDialog.Action("إغلاق", .secondary)])
    }

    private func floatReaction(_ kind: String) {
        guard let p = player, !focusMode else { return }
        var emoji = "👍"
        for (i, k) in reactions.enumerated() where k == kind { emoji = reactionEmoji[i] }
        let l = UILabel()
        l.text = emoji
        l.font = Theme.font(34)
        l.sizeToFit()
        let b = p.view.bounds
        l.frame.origin = CGPoint(x: 80 + CGFloat.random(in: 0..<140), y: b.height - 90 - l.frame.height)
        p.view.insertSubview(l, belowSubview: p.spinner)
        UIView.animate(withDuration: 1.8, delay: 0, options: [.curveEaseOut], animations: {
            l.transform = CGAffineTransform(translationX: 0, y: -180)
            l.alpha = 0
        }, completion: { _ in l.removeFromSuperview() })
    }

    private func showMoments() {
        let eid = session.content?.str("episode_id") ?? ""
        let q = eid.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        TogetherAPI.get("/rooms/" + session.roomId + "/moments?episode_id=" + q) { [weak self] r in
            guard let self = self else { return }
            let list = UIStackView()
            list.axis = .vertical
            list.spacing = 8
            let moments = r.json.list("moments")
            if !r.ok || moments.isEmpty {
                let l = UILabel()
                l.text = r.ok ? "لا توجد لحظات محفوظة لهذه الحلقة بعد." : r.message
                l.font = Theme.font(13)
                l.textColor = TG.muted
                l.textAlignment = .center
                l.numberOfLines = 0
                list.addArrangedSubview(l)
            }
            let box = DialogBox()
            for m in moments {
                let pos = Double(m.i64("position_ms"))
                let b = TogetherButton(frame: .zero)
                b.setTitle("[" + TogetherSession.clock(pos) + "]  " + m.str("text"), for: .normal)
                b.setTitleColor(.white, for: .normal)
                b.titleLabel?.font = Theme.font(13)
                b.titleLabel?.lineBreakMode = .byTruncatingTail
                b.contentHorizontalAlignment = .right
                b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
                b.backgroundColor = TG.bg
                b.layer.cornerRadius = 10
                b.onTap = { [weak self, weak box] in
                    box?.dialog?.close()
                    self?.askGoTo(pos)
                }
                b.translatesAutoresizingMaskIntoConstraints = false
                b.heightAnchor.constraint(equalToConstant: 40).isActive = true
                list.addArrangedSubview(b)
            }
            let scroll = UIScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            list.translatesAutoresizingMaskIntoConstraints = false
            scroll.addSubview(list)
            NSLayoutConstraint.activate([
                list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
                scroll.heightAnchor.constraint(equalToConstant: 160),
            ])
            box.dialog = self.dialog(icon: "star.fill", tint: TG.amber, title: "لحظاتنا", content: scroll,
                                     actions: [CigramDialog.Action("⭐ احفظ لحظة هنا", .primary, color: TG.amber) { [weak self] in self?.askMoment() },
                                               CigramDialog.Action("إغلاق", .secondary)])
        }
    }

    private func askMoment() {
        let pos = curPosMs
        let field = UITextField()
        field.attributedPlaceholder = NSAttributedString(string: "اكتب تعليقاً على هذه اللقطة", attributes: [.foregroundColor: TG.muted])
        field.textColor = .white
        field.font = Theme.font(15)
        field.backgroundColor = TG.bg
        field.layer.cornerRadius = 12
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.leftViewMode = .always
        field.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 12, height: 1))
        field.rightViewMode = .always
        field.returnKeyType = .done
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 46).isActive = true
        let box = DialogBox()
        box.dialog = dialog(icon: "star.fill", tint: TG.amber, title: "لحظة عند " + TogetherSession.clock(pos), content: field,
                            actions: [CigramDialog.Action("حفظ", .primary, color: TG.amber, keepOpen: true) { [weak self, weak field, weak box] in
                                          let text = (field?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                          if text.isEmpty { return }
                                          box?.dialog?.close()
                                          self?.session.cmd("moment", ["moment_id": UUID().uuidString, "text": text, "position_ms": Int64(pos)]) { ok, _, _, _ in
                                              self?.toast(ok ? "حُفظت اللحظة" : "تعذر الحفظ")
                                          }
                                      },
                                      CigramDialog.Action("إلغاء", .secondary)])
    }

    private func askGoTo(_ posMs: Double) {
        guard iControl else { return }
        dialog(icon: "clock.arrow.circlepath", tint: TG.amber, title: "نرجع لهذه اللقطة؟", message: "[" + TogetherSession.clock(posMs) + "]",
               actions: [CigramDialog.Action("نرجع", .primary, color: TG.amber) { [weak self] in self?.sendControl("seek", posMs: posMs) },
                         CigramDialog.Action("لا", .secondary)])
    }

    private func showParticipants() {
        guard let r = session.room else { return }
        let presence = r.obj("presence")
        let box = UIStackView()
        box.axis = .vertical
        box.spacing = 10
        for key in ["owner", "guest"] {
            guard let u = r.obj(key) else { continue }
            let online = presence?.flag(u.str("uid"), true) ?? true
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 10
            row.semanticContentAttribute = .forceRightToLeft
            row.addArrangedSubview(TogetherAvatar.make(u, size: 40))
            let t = UILabel()
            t.numberOfLines = 0
            t.textAlignment = .right
            t.font = Theme.font(13.5)
            t.textColor = .white
            t.text = u.str("name") + (u.str("uid") == session.myUid ? " (أنت)" : "") + "\n"
                + (key == "owner" ? "صاحب الغرفة — يتحكم بالتشغيل" : "ضيف — يشاهد ويكتب") + " • " + (online ? "متصل" : "غير متصل")
            row.addArrangedSubview(t)
            box.addArrangedSubview(row)
        }
        dialog(icon: "person.2.fill", tint: TG.teal, title: "المشاركون", content: box, actions: [CigramDialog.Action("إغلاق", .secondary)])
    }

    private func kick(ban: Bool) {
        TogetherAPI.post("/rooms/" + session.roomId + "/kick", ["ban": ban]) { [weak self] r in
            self?.toast(r.ok ? "أُزيل الصديق" : r.message)
        }
    }

    private func report() {
        TogetherAPI.post("/rooms/" + session.roomId + "/report", ["reason": "abuse"]) { [weak self] r in
            self?.toast(r.ok ? "وصل البلاغ، شكراً" : r.message)
        }
    }

    // MARK: - episodes and requests that need an answer

    func proposeEpisode(_ next: [String: Any], fromEnd: Bool) {
        let label = TogetherContent.label(next)
        let newSeason = session.content != nil && next.int("season") != session.content?.int("season")
        let title = fromEnd ? (newSeason ? "خلص الموسم، نبلش الموسم التالي سوه؟" : "نكمل الحلقة التالية سوه؟") : "تشغيل حلقة"
        dialog(icon: "flag.fill", tint: TG.red, title: title, message: label + "\nيحتاج موافقة صديقك قبل أن نبدأ.",
               actions: [CigramDialog.Action("نكمل", .primary, color: TG.red) { [weak self] in
                             self?.session.cmd("episode.request", ["content": next]) { ok, _, message, _ in
                                 self?.toast(ok ? "بانتظار موافقة صديقك…" : (message.isEmpty ? "تعذر إرسال الاقتراح." : message))
                             }
                         },
                         CigramDialog.Action("مو هسه", .secondary)])
    }

    /// Requests waiting for an answer from this phone: a changed episode, «انتظرني». Each shows once.
    private func handleRequests(_ room: [String: Any]) {
        if let pc = room.obj("pending_change"), pc.str("from") != session.myUid {
            let key = "pc|" + String(pc.i64("at"))
            if shownRequests.insert(key).inserted {
                dialog(icon: "flag.fill", tint: TG.red, title: "نكمل الحلقة التالية سوه؟",
                       message: pc.str("name") + " يقترح:\n" + TogetherContent.label(pc.obj("content")),
                       actions: [CigramDialog.Action("موافق", .primary, color: TG.green) { [weak self] in self?.session.cmd("episode.respond", ["accept": true]) },
                                 CigramDialog.Action("مو هسه", .secondary) { [weak self] in self?.session.cmd("episode.respond", ["accept": false]) }])
            }
        }
        if let wr = room.obj("wait_request"), session.isOwner, !wr.flag("accepted") {
            let key = "wr|" + String(wr.i64("at"))
            if shownRequests.insert(key).inserted {
                dialog(icon: "clock.arrow.circlepath", tint: TG.amber, title: "انتظرني", message: wr.str("name") + " يطلب منك الانتظار قليلاً.",
                       actions: [CigramDialog.Action("ننتظره", .primary, color: TG.amber) { [weak self] in self?.session.cmd("wait.respond", ["accept": true]) },
                                 CigramDialog.Action("نكمل", .secondary) { [weak self] in self?.session.cmd("wait.respond", ["accept": false]) }])
            }
        }
    }

    // MARK: - leaving

    func confirmLeave() {
        guard let p = player, !leaving else { return }
        _ = p
        dialog(icon: "exclamationmark.triangle.fill", tint: TG.amber, title: "تريد تطلع من الغرفة؟",
               message: session.isOwner ? "إذا خرجت ستُغلق الغرفة لك ولصديقك." : "تقدر ترجع بنفس الرمز إذا كانت الغرفة مفتوحة.",
               actions: [CigramDialog.Action(session.isOwner ? "إغلاق الغرفة والخروج" : "الخروج", .danger) { [weak self] in self?.leaveNow(alreadyClosed: false) },
                         CigramDialog.Action("إلغاء", .secondary)])
    }

    func leaveNow(alreadyClosed: Bool) {
        if leaving { return }
        leaving = true
        player?.saveProgress()
        if !alreadyClosed && !session.roomId.isEmpty {
            TogetherAPI.post("/rooms/" + session.roomId + (session.isOwner ? "/close" : "/leave"))
        }
        session.reset()
        detach()
        player?.closeNow(animated: true)
    }

    // MARK: - simulator check

    /// Used only by the simulator check that photographs the screens (`-cigramScreen togetherchat` / `togetherpanel`): a few sample
    /// messages and one of the two panels opened. Never called in the app.
    func debugShow(_ what: String) {
        guard attached else { return }
        let ahmed: [String: Any] = ["uid": "u2", "name": "أحمد"]
        _ = makeBubble(user: ahmed, text: "هلا والله، شلون الفيلم لحد هسه؟", posMs: 754_000, mine: false)
        _ = makeBubble(user: session.me, text: "ما يتوصف 🔥", posMs: 760_000, mine: true)
        _ = makeBubble(user: ahmed, text: "This scene is crazy 😂", posMs: 801_000, mine: false)
        unread = 3
        refreshEdge()
        if what == "togetherchat" { toggleChat(true) }
        if what == "togetherpanel" { togglePanel(true) }
        if what == "togetherplayer" { floatComment(["uid": "u2", "name": "أحمد", "text": "هلا والله، شلون الفيلم؟"]) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.debugDump(what) }
    }

    /// Simulator check: where every piece of the together UI really is (frames, hidden, alpha, order in the player's view).
    private func debugDump(_ tag: String) {
        guard let p = player else { return }
        func d(_ n: String, _ v: UIView) -> String {
            let order = p.view.subviews.firstIndex(of: v) ?? -1
            return n + "=" + NSCoder.string(for: v.frame) + (v.isHidden ? " HIDDEN" : "") + String(format: " a%.2f", Double(v.alpha)) + " @" + String(order)
        }
        NSLog("CIGRAM_CHECK together %@ view=%@ safe=%@ subviews=%ld", tag, NSCoder.string(for: p.view.bounds),
              NSCoder.string(for: UIEdgeInsets(top: p.view.safeAreaInsets.top, left: p.view.safeAreaInsets.left,
                                               bottom: p.view.safeAreaInsets.bottom, right: p.view.safeAreaInsets.right)), p.view.subviews.count)
        NSLog("CIGRAM_CHECK together %@ %@ | %@ | %@", tag, d("icon", chatIcon), d("handle", handle), d("float", floatBox))
        NSLog("CIGRAM_CHECK together %@ %@ | %@ | %@ | controls a%.2f", tag, d("chat", chatPanel), d("smart", smartPanel), d("overlay", overlay),
              Double(p.controls.alpha))
        NSLog("CIGRAM_CHECK together %@ glyph=%@ bar=%@ badgeHidden=%d unread=%ld errorPanelHidden=%d locked=%d", tag,
              NSCoder.string(for: glyph.frame), NSCoder.string(for: handleBar.frame), badge.isHidden ? 1 : 0, unread,
              p.errorPanel.isHidden ? 1 : 0, p.controlsLocked ? 1 : 0)
        if let i = p.view.subviews.firstIndex(of: chatIcon) {
            for v in p.view.subviews[(i + 1)...] where !v.isHidden && v.alpha > 0.01 {
                NSLog("CIGRAM_CHECK together %@ above-icon %@ %@ a%.2f", tag, String(describing: type(of: v)), NSCoder.string(for: v.frame),
                      Double(v.alpha))
            }
        }
    }

    // MARK: - helpers

    private func toast(_ text: String) {
        guard let p = player else { return }
        TogetherToast.show(text, in: p.view, atTop: true)
    }

    @discardableResult
    private func dialog(icon: String, tint: UIColor, title: String, message: String? = nil, content: UIView? = nil,
                        actions: [CigramDialog.Action]) -> CigramDialog? {
        guard let p = player else { return nil }
        return CigramDialog.show(in: p.view, icon: icon, tint: tint, title: title, message: message, content: content, actions: actions)
    }

    // MARK: - the session tells us

    func togetherRoom(_ room: [String: Any], cause: String) {
        guard attached, !leaving else { return }
        applyRoom(room, cause: cause)
    }

    func togetherChat(_ m: [String: Any]) {
        guard attached, !leaving else { return }
        let eid = session.content?.str("episode_id") ?? ""
        if m.str("episode_id") != eid { return }
        if m.str("uid") == session.myUid { return }
        _ = makeBubble(user: m, text: m.str("text"), posMs: Double(m.i64("position_ms")), mine: false)
        if !chatOpen {
            unread += 1
            refreshEdge()
        }
        floatComment(m)
    }

    func togetherEvent(_ type: String, _ e: [String: Any]) {
        guard attached, !leaving else { return }
        switch type {
        case "reaction":
            floatReaction(e.str("kind"))
        case "ready":
            if prepared { applyRoom(session.room, cause: "ready") }
        case "presence":
            if panelOpen { rebuildSmartPanel() }
        case "moment":
            if let m = e.obj("moment"), m.str("uid") != session.myUid {
                toast("⭐ حُفظت لحظة عند " + TogetherSession.clock(Double(m.i64("position_ms"))))
            }
        case "ctl.request":
            // an old client may still ask for control: the decision is the owner's
            if let req = e.obj("req"), session.isOwner {
                let action = req.str("action")
                let what = action == "play" ? "تشغيل" : (action == "pause" ? "إيقاف" : "الانتقال إلى " + TogetherSession.clock(Double(req.i64("position_ms"))))
                let id = req.str("req_id")
                dialog(icon: "clock.arrow.circlepath", tint: TG.teal, title: "طلب تحكم", message: req.str("name") + " يطلب: " + what,
                       actions: [CigramDialog.Action("موافق", .primary, color: TG.green) { [weak self] in
                                     self?.session.cmd("ctl.respond", ["req_id": id, "accept": true])
                                 },
                                 CigramDialog.Action("لا", .secondary) { [weak self] in
                                     self?.session.cmd("ctl.respond", ["req_id": id, "accept": false])
                                 }])
            }
        case "wait.back":
            toast("✅ " + e.str("name") + " رجع، نكمل!")
        case "buffering":
            if e.flag("on") { toast("صديقك يحمّل " + ContentNoun.name + "…") }
        case "room.closed":
            toast("أُغلقت الغرفة.")
            leaveNow(alreadyClosed: true)
        case "kicked":
            toast("أزالك صاحب الغرفة.")
            leaveNow(alreadyClosed: true)
        default:
            break
        }
    }

    func togetherConnection(_ connected: Bool) {
        guard attached, !leaving else { return }
        if panelOpen { rebuildSmartPanel() }
        if connected {
            session.sync()                          // after a reconnect: a fresh snapshot, never an old command
            if prepared {
                readyAcked = false
                lastReadyAttempt = Date.distantPast
            }
        }
    }
}
