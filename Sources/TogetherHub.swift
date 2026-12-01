import UIKit

// «شاهد مع صديقك» — the way in. The Android flow, screen for screen:
//   «شاهد الآن» → [شلون تحب تشاهد؟] → مع صديقك → (sign in) → (pick the episode of a series) → hub → create a room or join with a code
//   owner: invitation code + share + the friend's request + «ابدأ المشاهدة»      guest: code → waiting for approval → waiting for the start
// When the owner starts, both phones open the player in together mode (TogetherController).

// MARK: - toast

enum TogetherToast {
    /// A short dark pill that fades away. `atTop` puts it under the top bar (the player), otherwise above the bottom edge.
    static func show(_ text: String, in host: UIView, atTop: Bool = false) {
        let label = UILabel()
        label.text = text
        label.font = Theme.font(14, .semibold)
        label.textColor = .white
        label.numberOfLines = 3
        label.textAlignment = .center
        let maxW = min(host.bounds.width - 48, 460)
        let size = label.sizeThatFits(CGSize(width: maxW - 32, height: 200))
        let w = min(maxW, size.width + 32), h = size.height + 20
        let box = UIView(frame: CGRect(x: (host.bounds.width - w) / 2, y: 0, width: w, height: h))
        let inset = host.safeAreaInsets
        box.frame.origin.y = atTop ? max(inset.top, 8) + 56 : host.bounds.height - max(inset.bottom, 10) - h - 70
        box.backgroundColor = UIColor(white: 0.07, alpha: 0.94)
        box.layer.cornerRadius = min(20, h / 2)
        box.layer.borderWidth = 1
        box.layer.borderColor = UIColor(white: 1, alpha: 0.14).cgColor
        box.isUserInteractionEnabled = false
        label.frame = CGRect(x: 16, y: 10, width: w - 32, height: size.height)
        box.addSubview(label)
        box.alpha = 0
        host.addSubview(box)
        UIView.animate(withDuration: 0.2, animations: { box.alpha = 1 }, completion: { _ in
            UIView.animate(withDuration: 0.3, delay: 2.2, options: [], animations: { box.alpha = 0 }, completion: { _ in box.removeFromSuperview() })
        })
    }
}

// MARK: - the entry

enum TogetherFlow {
    /// «شاهد الآن»: the chooser (or the solo player at once when the rooms service is off).
    static func onWatchNow(show: Show, from vc: UIViewController, solo: @escaping () -> Void) {
        guard TogetherAPI.enabled else { solo(); return }
        TogetherChooser.present(from: vc, together: { [weak vc] in
            guard let vc = vc else { return }
            startTogether(show: show, from: vc)
        }, solo: solo)
    }

    /// «شاهد مع صديقك»: sign in first (the session is never wiped), pick the episode of a series, then the hub.
    static func startTogether(show: Show, from vc: UIViewController) {
        guard Account.shared.isLoggedIn else {
            let host: UIView = vc.view.window ?? vc.view
            CigramDialog.show(in: host, icon: "person.crop.circle.fill", tint: TG.teal, title: "سجّل الدخول أولاً",
                              message: "غرف المشاهدة مرتبطة بحسابك حتى يعرف صديقك من أنت. سجّل الدخول ثم ارجع واضغط «شاهد الآن» مرة ثانية.",
                              actions: [CigramDialog.Action("تسجيل الدخول", .primary, color: TG.teal) { [weak vc] in
                                            guard let vc = vc else { return }
                                            presentLogin(from: vc) { startTogether(show: show, from: vc) }
                                        },
                                        CigramDialog.Action("إلغاء", .secondary)])
            return
        }
        if show.isSeries {
            pickEpisode(show: show, from: vc) { ep in
                openHub(content: TogetherContent.content(for: show, episode: ep), from: vc)
            }
        } else {
            openHub(content: TogetherContent.content(for: show, episode: nil), from: vc)
        }
    }

    static func openHub(content: [String: Any], from vc: UIViewController) {
        let hub = TogetherHubViewController(content: content)
        hub.modalPresentationStyle = .fullScreen
        vc.present(hub, animated: true)
    }

    /// An invitation link / code: cigram://together?code=XXXXXXXX opens the join screen with the code filled in.
    static func openJoin(code: String) {
        guard TogetherAPI.enabled, let top = topViewController() else { return }
        if top is TogetherHubViewController { return }
        let hub = TogetherHubViewController(content: nil, joinCode: code)
        hub.modalPresentationStyle = .fullScreen
        top.present(hub, animated: true)
    }

    static func topViewController() -> UIViewController? {
        var vc = (UIApplication.shared.delegate as? AppDelegate)?.window?.rootViewController
        while let p = vc?.presentedViewController, !p.isBeingDismissed { vc = p }
        return vc
    }

    /// The sign-in page on top of `vc`; `then` runs after a successful sign-in.
    static func presentLogin(from vc: UIViewController, then: @escaping () -> Void) {
        let login = LoginViewController(register: false)
        let nav = TogetherLoginNav(rootViewController: login)
        nav.modalPresentationStyle = .fullScreen
        login.navigationItem.leftBarButtonItem = UIBarButtonItem(title: "إغلاق", style: .plain, target: nav,
                                                                 action: #selector(TogetherLoginNav.closeTapped))
        login.onSuccess = { [weak nav] in
            nav?.dismiss(animated: true) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: then) }
        }
        vc.present(nav, animated: true)
    }

    // MARK: choosing the episode of a series

    private final class DialogRef { weak var dialog: CigramDialog? }

    /// The seasons and episodes of the real catalogue (no names or counts in the code).
    static func pickEpisode(show: Show, from vc: UIViewController, picked: @escaping (CatalogItem) -> Void) {
        let eps = show.episodes
        let host: UIView = vc.view.window ?? vc.view
        guard !eps.isEmpty else {
            TogetherToast.show("لا توجد حلقات متاحة لهذا المسلسل.", in: host)
            return
        }
        let ref = DialogRef()
        let last = Library.shared.lastEpisode(of: show)
        let list = UIStackView()
        list.axis = .vertical
        list.spacing = 6
        list.translatesAutoresizingMaskIntoConstraints = false
        var lastSeason = Int.min
        for e in eps {
            if e.season != lastSeason {
                lastSeason = e.season
                let h = UILabel()
                h.text = "الموسم " + String(e.season <= 0 ? 1 : e.season)
                h.font = Theme.font(14, .bold)
                h.textColor = TG.amber
                h.textAlignment = .right
                list.addArrangedSubview(h)
            }
            let name = e.title.contains("الحلقة") ? "" : e.title
            let b = TogetherButton(frame: .zero)
            let current = last?.season == e.season && last?.episode == e.episode
            b.setTitle("الحلقة " + String(e.episode) + (name.isEmpty ? "" : " — " + name), for: .normal)
            b.setTitleColor(current ? TG.red : .white, for: .normal)
            b.titleLabel?.font = Theme.font(14.5, current ? .bold : .regular)
            b.titleLabel?.lineBreakMode = .byTruncatingTail
            b.contentHorizontalAlignment = .right
            b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
            b.backgroundColor = TG.bg
            b.layer.cornerRadius = 10
            b.translatesAutoresizingMaskIntoConstraints = false
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            b.onTap = { [weak ref] in
                ref?.dialog?.close()
                picked(e)
            }
            list.addArrangedSubview(b)
        }
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.addSubview(list)
        let maxH = max(140, min(320, host.bounds.height * 0.42))
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: maxH),
        ])
        ref.dialog = CigramDialog.show(in: host, icon: "flag.fill", tint: TG.red, title: "اختر الحلقة", content: scroll,
                                       actions: [CigramDialog.Action("إلغاء", .secondary)])
    }
}

/// The sign-in page shown over a screen: a navigation controller with a close button.
final class TogetherLoginNav: UINavigationController {
    @objc func closeTapped() { dismiss(animated: true) }
}

// MARK: - the hub / waiting room

final class TogetherHubViewController: UIViewController, TogetherListener, UITextFieldDelegate {
    private let session = TogetherSession.shared
    private var roomContent: [String: Any]?
    private var presetCode: String
    private var resumeExisting: Bool
    private var stage = "hub"
    private var busy = false
    private var playerOpened = false
    private let createKey = UUID().uuidString           // the same key on a retry = no duplicate room
    private var pollTicks = 0
    private var pollTimer: Timer?
    private var joinSheetShowing = false

    private let bar = UIView()
    private let titleLabel = UILabel()
    private let backButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private let content = UIStackView()
    private var guestHolder: UIStackView?
    private var startButton: TogetherButton?
    private var codeField: UITextField?

    init(content: [String: Any]?, joinCode: String = "", resume: Bool = false) {
        roomContent = content
        presetCode = joinCode
        resumeExisting = resume
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        pollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }

    // MARK: lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TG.page
        view.semanticContentAttribute = .forceLeftToRight          // positions are written for right-to-left by hand
        buildShell()
        session.register(self)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        if resumeExisting && session.active {
            if session.isOwner { showOwnerWaiting(code: "") } else { showGuestWaitingStart() }
        } else if !presetCode.isEmpty {
            if requireLogin() { showJoin() } else { showHub() }
        } else {
            showHub()
        }
    }

    private func buildShell() {
        bar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        backButton.setImage(PlayerIcon.image(["chevron.right"], size: 20, weight: .semibold), for: .normal)
        backButton.tintColor = .white
        backButton.accessibilityLabel = "رجوع"
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(backButton)
        titleLabel.text = "مشاهدة الأصدقاء"
        titleLabel.font = Theme.font(18, .bold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .right
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(titleLabel)

        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        view.addSubview(scroll)
        content.axis = .vertical
        content.spacing = 10
        content.alignment = .fill
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)

        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: g.topAnchor),
            bar.leftAnchor.constraint(equalTo: view.leftAnchor),
            bar.rightAnchor.constraint(equalTo: view.rightAnchor),
            bar.heightAnchor.constraint(equalToConstant: 52),
            backButton.rightAnchor.constraint(equalTo: bar.rightAnchor, constant: -8),
            backButton.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.rightAnchor.constraint(equalTo: backButton.leftAnchor, constant: -4),
            titleLabel.leftAnchor.constraint(equalTo: bar.leftAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scroll.leftAnchor.constraint(equalTo: view.leftAnchor),
            scroll.rightAnchor.constraint(equalTo: view.rightAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
        ])
    }

    @objc private func keyboardChanged(_ n: Notification) {
        guard let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        let overlap = max(0, view.bounds.maxY - view.convert(end, from: nil).minY)
        scroll.contentInset.bottom = overlap
        scroll.scrollIndicatorInsets.bottom = overlap
    }

    // MARK: building blocks

    private func clear() {
        for v in content.arrangedSubviews {
            content.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        guestHolder = nil
        startButton = nil
        codeField = nil
    }

    private func button(_ text: String, _ color: UIColor, _ tap: @escaping () -> Void) -> TogetherButton {
        let b = TogetherButton.pill(text, fill: color, height: 52, size: 16, tap: tap)
        let holder = b
        content.addArrangedSubview(holder)
        content.setCustomSpacing(10, after: holder)
        return b
    }

    private func note(_ text: String, _ color: UIColor) {
        let l = UILabel()
        l.text = text
        l.font = Theme.font(13.5)
        l.textColor = color
        l.textAlignment = .center
        l.numberOfLines = 0
        let holder = UIView()
        l.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(l)
        NSLayoutConstraint.activate([
            l.topAnchor.constraint(equalTo: holder.topAnchor, constant: 6),
            l.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            l.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            l.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        content.addArrangedSubview(holder)
    }

    private func card() -> UIView {
        let v = UIView()
        v.backgroundColor = TG.bgSoft
        v.layer.cornerRadius = 16
        v.layer.borderWidth = 1
        v.layer.borderColor = TG.stroke.cgColor
        return v
    }

    /// The poster, the name, «الموسم 2 — الحلقة 5».
    private func contentHeader() {
        guard let c = roomContent ?? session.content else { return }
        let row = card()
        let poster = UIImageView()
        poster.backgroundColor = TG.bg
        poster.contentMode = .scaleAspectFill
        poster.clipsToBounds = true
        poster.layer.cornerRadius = 10
        poster.translatesAutoresizingMaskIntoConstraints = false
        if let u = URL(string: c.str("poster")), c.str("poster").hasPrefix("http") {
            ImageLoader.shared.load(u, maxPixel: 240) { poster.image = $0 }
        }
        let name = UILabel()
        name.text = c.str("type") == "episode" ? (c.str("series_title").isEmpty ? c.str("title") : c.str("series_title")) : c.str("title")
        name.font = Theme.font(17, .bold)
        name.textColor = .white
        name.textAlignment = .right
        name.numberOfLines = 3
        let texts = UIStackView(arrangedSubviews: [name])
        texts.axis = .vertical
        texts.spacing = 4
        if c.str("type") == "episode" {
            let s = UILabel()
            s.text = "الموسم " + String(max(1, c.int("season", 1))) + " — الحلقة " + String(c.int("episode"))
            s.font = Theme.font(13)
            s.textColor = TG.muted
            s.textAlignment = .right
            texts.addArrangedSubview(s)
        }
        texts.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(poster)
        row.addSubview(texts)
        NSLayoutConstraint.activate([
            poster.rightAnchor.constraint(equalTo: row.rightAnchor, constant: -12),
            poster.topAnchor.constraint(equalTo: row.topAnchor, constant: 12),
            poster.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -12),
            poster.widthAnchor.constraint(equalToConstant: 64),
            poster.heightAnchor.constraint(equalToConstant: 92),
            texts.rightAnchor.constraint(equalTo: poster.leftAnchor, constant: -12),
            texts.leftAnchor.constraint(equalTo: row.leftAnchor, constant: 12),
            texts.centerYAnchor.constraint(equalTo: row.centerYAnchor),
        ])
        content.addArrangedSubview(row)
    }

    private func toast(_ text: String) { TogetherToast.show(text, in: view) }

    // MARK: screens

    private func showHub() {
        stage = "hub"
        clear()
        contentHeader()
        note("أنشئ غرفة خاصة وادعُ صديقك، أو انضم بالرمز الذي وصلك.", TG.muted)
        if roomContent != nil {
            _ = button("إنشاء غرفة", TG.red) { [weak self] in self?.createRoom() }
        }
        _ = button("الانضمام برمز", TG.neutral) { [weak self] in
            guard let self = self else { return }
            if self.requireLogin() { self.showJoin() }
        }
    }

    /// The viewer must be signed in. Never wipes the session: it only asks.
    private func requireLogin() -> Bool {
        if Account.shared.isLoggedIn { return true }
        CigramDialog.show(in: view, icon: "person.crop.circle.fill", tint: TG.teal, title: "سجّل الدخول أولاً",
                          message: "غرف المشاهدة مرتبطة بحسابك. سجّل الدخول ثم ارجع لهذه الصفحة.",
                          actions: [CigramDialog.Action("تسجيل الدخول", .primary, color: TG.teal) { [weak self] in
                                        guard let self = self else { return }
                                        TogetherFlow.presentLogin(from: self) { [weak self] in
                                            guard let self = self else { return }
                                            if !self.presetCode.isEmpty || self.stage == "join" { self.showJoin() }
                                        }
                                    },
                                    CigramDialog.Action("إلغاء", .secondary)])
        return false
    }

    private func createRoom() {
        guard !busy, let rc = roomContent else { return }
        guard requireLogin() else { return }
        busy = true
        clear()
        contentHeader()
        note("جاري إنشاء الغرفة…", TG.muted)
        TogetherAPI.post("/rooms", ["content": rc], idempotency: createKey) { [weak self] r in
            guard let self = self else { return }
            self.busy = false
            if r.ok {
                self.session.adopt(r.json.obj("room"))
                self.session.connect()
                self.showOwnerWaiting(code: r.json.str("code"))
            } else {
                self.showError(r) { [weak self] in self?.createRoom() }
            }
        }
    }

    private func showError(_ r: TogetherAPI.Result, retry: (() -> Void)?) {
        clear()
        contentHeader()
        let msg = r.authRejected ? "انتهت صلاحية جلسة حسابك فعلاً. سجّل الدخول من جديد ثم أعد المحاولة." : r.message
        note(msg, TG.amber)
        if r.authRejected {
            _ = button("تسجيل الدخول", TG.teal) { [weak self] in
                guard let self = self else { return }
                TogetherFlow.presentLogin(from: self) { }
            }
        } else if let again = retry {
            _ = button("أعد المحاولة", TG.red) { again() }
        }
        _ = button("رجوع", TG.neutral) { [weak self] in self?.showHub() }
    }

    // MARK: the owner

    private func showOwnerWaiting(code: String) {
        stage = "owner"
        clear()
        contentHeader()
        note("رمز الدعوة", TG.muted)
        let c = code.isEmpty ? (session.room?.str("code") ?? "") : code
        let codeLabel = UILabel()
        codeLabel.attributedText = NSAttributedString(string: c, attributes: [
            .font: UIFont.monospacedSystemFont(ofSize: 34, weight: .bold), .foregroundColor: UIColor.white, .kern: 5.0,
        ])
        codeLabel.textAlignment = .center
        codeLabel.semanticContentAttribute = .forceLeftToRight
        codeLabel.adjustsFontSizeToFitWidth = true
        codeLabel.minimumScaleFactor = 0.6
        let codeBox = card()
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(codeLabel)
        NSLayoutConstraint.activate([
            codeLabel.topAnchor.constraint(equalTo: codeBox.topAnchor, constant: 14),
            codeLabel.bottomAnchor.constraint(equalTo: codeBox.bottomAnchor, constant: -14),
            codeLabel.leadingAnchor.constraint(equalTo: codeBox.leadingAnchor, constant: 8),
            codeLabel.trailingAnchor.constraint(equalTo: codeBox.trailingAnchor, constant: -8),
        ])
        content.addArrangedSubview(codeBox)

        let copy = TogetherButton.pill("نسخ الرمز", fill: TG.neutral, height: 52, size: 16) { [weak self] in
            UIPasteboard.general.string = c
            self?.toast("نُسخ الرمز")
        }
        let share = TogetherButton.pill("مشاركة الدعوة", fill: TG.teal, height: 52, size: 16) { [weak self] in
            guard let self = self else { return }
            let a = UIActivityViewController(activityItems: [TogetherContent.shareText(code: c)], applicationActivities: nil)
            a.popoverPresentationController?.sourceView = self.view
            a.popoverPresentationController?.sourceRect = CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 1, height: 1)
            self.present(a, animated: true)
        }
        let two = UIStackView(arrangedSubviews: [copy, share])          // «نسخ الرمز» at the right, «مشاركة الدعوة» at the left
        two.axis = .horizontal
        two.distribution = .fillEqually
        two.spacing = 12
        two.semanticContentAttribute = .forceRightToLeft
        content.addArrangedSubview(two)

        let holder = UIStackView()
        holder.axis = .horizontal
        holder.alignment = .center
        holder.spacing = 10
        holder.semanticContentAttribute = .forceRightToLeft
        holder.isLayoutMarginsRelativeArrangement = true
        holder.layoutMargins = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let wrap = card()
        holder.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(holder)
        NSLayoutConstraint.activate([
            holder.topAnchor.constraint(equalTo: wrap.topAnchor),
            holder.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
        ])
        content.setCustomSpacing(16, after: two)
        content.addArrangedSubview(wrap)
        guestHolder = holder
        renderGuestSlot()

        startButton = button("ابدأ المشاهدة", TG.red) { [weak self] in self?.startWatching() }
        _ = button("إلغاء الغرفة", TG.neutral) { [weak self] in self?.backTapped() }
        refreshStartButton()
    }

    private func nameLabel(_ text: String, color: UIColor = .white, size: CGFloat = 14) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = Theme.font(size, .bold)
        l.textColor = color
        l.textAlignment = .right
        l.numberOfLines = 1
        return l
    }

    /// Me (the owner) at the right, the friend at the left, or «بانتظار صديقك…».
    private func renderGuestSlot() {
        guard let holder = guestHolder else { return }
        for v in holder.arrangedSubviews {
            holder.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let room = session.room
        let me = room?.obj("owner")
        let guest = room?.obj("guest")
        holder.addArrangedSubview(TogetherAvatar.make(me, size: 44))
        let mine = nameLabel((me?.str("name") ?? "") + " (أنت)")
        mine.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        holder.addArrangedSubview(mine)
        if let g = guest {
            holder.addArrangedSubview(nameLabel(g.str("name")))
            holder.addArrangedSubview(TogetherAvatar.make(g, size: 44))
        } else {
            let wait = nameLabel("بانتظار صديقك…", color: TG.amber)
            wait.font = Theme.font(14)
            holder.addArrangedSubview(wait)
        }
    }

    private func refreshStartButton() {
        guard let b = startButton else { return }
        let room = session.room
        let hasGuest = room?.obj("guest") != nil
        let ready = hasGuest && session.connected
        b.alpha = ready ? 1 : 0.45
        b.isEnabled = ready
        b.setTitle(ready ? "ابدأ المشاهدة" : (hasGuest ? "جاري الاتصال…" : "ابدأ المشاهدة (بانتظار الصديق)"), for: .normal)
    }

    private func startWatching() {
        if busy { return }
        busy = true
        TogetherAPI.post("/rooms/" + session.roomId + "/start") { [weak self] r in
            guard let self = self else { return }
            self.busy = false
            if !r.ok { self.toast(r.message); return }
            if let room = r.json.obj("room") { self.session.adopt(room) }
            self.openPlayer()
        }
    }

    private func closeRoom() {
        let id = session.roomId
        if !id.isEmpty { TogetherAPI.post("/rooms/" + id + "/close") }
        session.reset()
        finish()
    }

    private func leaveRoom() {
        let id = session.roomId
        if !id.isEmpty { TogetherAPI.post("/rooms/" + id + "/leave") }
        session.reset()
        finish()
    }

    // MARK: the guest

    private func showJoin() {
        stage = "join"
        clear()
        note("اكتب رمز الدعوة (8 أحرف) الذي وصلك من صديقك.", TG.muted)
        let f = UITextField()
        f.font = UIFont.monospacedSystemFont(ofSize: 24, weight: .bold)
        f.textColor = .white
        f.textAlignment = .center
        f.attributedPlaceholder = NSAttributedString(string: "رمز الدعوة", attributes: [.foregroundColor: TG.muted, .font: Theme.font(18)])
        f.autocapitalizationType = .allCharacters
        f.autocorrectionType = .no
        f.spellCheckingType = .no
        f.keyboardType = .asciiCapable
        f.returnKeyType = .go
        f.semanticContentAttribute = .forceLeftToRight
        f.backgroundColor = TG.bgSoft
        f.layer.cornerRadius = 16
        f.layer.borderWidth = 1
        f.layer.borderColor = TG.stroke.cgColor
        f.text = TogetherHubViewController.clean(presetCode)
        f.delegate = self
        f.addTarget(self, action: #selector(codeChanged(_:)), for: .editingChanged)
        f.translatesAutoresizingMaskIntoConstraints = false
        f.heightAnchor.constraint(equalToConstant: 60).isActive = true
        content.addArrangedSubview(f)
        codeField = f
        _ = button("انضمام", TG.red) { [weak self] in
            guard let self = self else { return }
            self.joinWith(TogetherHubViewController.clean(self.codeField?.text ?? ""))
        }
    }

    static func clean(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.uppercased().unicodeScalars where (u.value >= 0x41 && u.value <= 0x5A) || (u.value >= 0x30 && u.value <= 0x39) {
            if out.count >= 8 { break }
            out.append(u)
        }
        return String(out)
    }

    @objc private func codeChanged(_ f: UITextField) {
        let cleaned = TogetherHubViewController.clean(f.text ?? "")
        if cleaned != (f.text ?? "") { f.text = cleaned }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        joinWith(TogetherHubViewController.clean(textField.text ?? ""))
        return true
    }

    private func joinWith(_ code: String) {
        if busy { return }
        if code.count != 8 { toast("الرمز لازم يكون 8 أحرف."); return }
        guard requireLogin() else { return }
        busy = true
        view.endEditing(true)
        clear()
        note("جاري الانضمام…", TG.muted)
        TogetherAPI.post("/rooms/join", ["code": code]) { [weak self] r in
            guard let self = self else { return }
            self.busy = false
            if !r.ok {
                self.showError(r) { [weak self] in self?.showJoin() }
                return
            }
            self.session.adopt(r.json.obj("room"))
            let st = r.json.str("status")
            if st == "member" {
                self.session.connect()
                self.showGuestWaitingStart()
            } else if st == "owner" {
                self.session.connect()
                self.showOwnerWaiting(code: "")
            } else {
                self.showPendingGuest()
            }
        }
    }

    private func showPendingGuest() {
        stage = "guest_pending"
        clear()
        roomContent = session.room?.obj("content")
        contentHeader()
        note("أُرسل طلب الانضمام.\nبانتظار موافقة صاحب الغرفة…", TG.amber)
        pollTicks = 0
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in self?.pollPending() }
    }

    /// Before the owner accepts, the guest has no socket: its state is asked lightly (every 3 s, up to 5 minutes).
    private func pollPending() {
        guard stage == "guest_pending" else { return }
        pollTicks += 1
        if pollTicks > 100 {
            showError(TogetherAPI.Result.failure("انتهت مهلة انتظار الموافقة."), retry: nil)
            return
        }
        TogetherAPI.get("/rooms/" + session.roomId) { [weak self] r in
            guard let self = self, self.stage == "guest_pending" else { return }
            if r.ok {
                let room = r.json.obj("room")
                let role = room?.str("role") ?? ""
                if role == "guest" {
                    self.session.adopt(room)
                    self.session.connect()
                    self.showGuestWaitingStart()
                    return
                }
                if role == "none" {                                      // the request was refused
                    self.session.reset()
                    self.showError(TogetherAPI.Result.failure("رفض صاحب الغرفة طلب الانضمام."), retry: nil)
                    return
                }
            } else if r.code == 410 || r.code == 404 {
                self.session.reset()
                self.showError(TogetherAPI.Result.failure(r.code == 410 ? "أُغلقت الغرفة." : "الغرفة غير موجودة."), retry: nil)
                return
            }
            self.pollTimer?.invalidate()
            self.pollTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in self?.pollPending() }
        }
    }

    private func showGuestWaitingStart() {
        stage = "guest_wait"
        pollTimer?.invalidate()
        clear()
        roomContent = session.content
        contentHeader()
        let holder = UIStackView()
        holder.axis = .horizontal
        holder.alignment = .center
        holder.spacing = 10
        holder.semanticContentAttribute = .forceRightToLeft
        holder.isLayoutMarginsRelativeArrangement = true
        holder.layoutMargins = UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        let owner = session.room?.obj("owner")
        holder.addArrangedSubview(TogetherAvatar.make(owner, size: 44))
        holder.addArrangedSubview(nameLabel((owner?.str("name") ?? "") + " (صاحب الغرفة)"))
        let wrap = card()
        holder.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(holder)
        NSLayoutConstraint.activate([
            holder.topAnchor.constraint(equalTo: wrap.topAnchor),
            holder.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            holder.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            holder.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
        ])
        content.addArrangedSubview(wrap)
        note("تمت الموافقة. بانتظار أن يبدأ صاحب الغرفة المشاهدة…", TG.green)
        _ = button("مغادرة الغرفة", TG.neutral) { [weak self] in self?.backTapped() }
        if let r = session.room { maybeOpenPlayer(r) }
    }

    // MARK: leaving

    @objc private func backTapped() {
        if stage == "owner" && session.active {
            confirm("إلغاء الغرفة؟", "إذا خرجت ستُغلق الغرفة ويُلغى رمز الدعوة.", "إلغاء الغرفة") { [weak self] in self?.closeRoom() }
            return
        }
        if (stage == "guest_wait" || stage == "guest_pending") && session.active {
            confirm("مغادرة الغرفة؟", "راح تطلع من الغرفة.", "مغادرة") { [weak self] in self?.leaveRoom() }
            return
        }
        finish()
    }

    private func finish() {
        pollTimer?.invalidate()
        session.unregister(self)
        dismiss(animated: true)
    }

    private func confirm(_ title: String, _ message: String, _ yes: String, _ onYes: @escaping () -> Void) {
        CigramDialog.show(in: view, icon: "exclamationmark.triangle.fill", tint: TG.amber, title: title, message: message,
                          actions: [CigramDialog.Action(yes, .danger) { onYes() }, CigramDialog.Action("رجوع", .secondary)])
    }

    // MARK: the player

    private func maybeOpenPlayer(_ room: [String: Any]) {
        if playerOpened { return }
        let pb = room.obj("playback")
        let started = room.str("status") == "active" && pb != nil && (pb?.str("status") != "paused" || room.int("epoch") > 0)
        if started && (session.isOwner || stage == "guest_wait") { openPlayer() }
    }

    /// Both phones open the same player, in together mode, once the owner has started the room.
    private func openPlayer() {
        if playerOpened { return }
        guard let c = session.content, let found = TogetherContent.find(c) else {
            toast("هذا المحتوى غير متوفر على جهازك الآن. حدّث التطبيق أو تأكد من الاتصال بالإنترنت.")
            return
        }
        playerOpened = true
        pollTimer?.invalidate()
        session.unregister(self)
        Library.shared.record(found.show, episode: found.episode)
        let p = PlayerViewController(show: found.show, episode: found.episode)
        p.modalPresentationStyle = .fullScreen
        p.together = TogetherController(player: p)
        // the hub leaves first, so closing the player lands back on the page the viewer came from
        let presenter = presentingViewController
        if let below = presenter {
            dismiss(animated: false) { below.present(p, animated: true) }
        } else {
            present(p, animated: true)
        }
    }

    // MARK: session events

    func togetherRoom(_ room: [String: Any], cause: String) {
        if stage == "owner" {
            renderGuestSlot()
            refreshStartButton()
        }
        maybeOpenPlayer(room)
    }

    func togetherChat(_ message: [String: Any]) { }

    func togetherEvent(_ type: String, _ e: [String: Any]) {
        switch type {
        case "join.request":
            if stage == "owner" { showJoinRequest(e.obj("user")) }
        case "room.closed":
            session.reset()
            finishWithToast("أُغلقت الغرفة.")
        case "kicked":
            session.reset()
            finishWithToast("أزالك صاحب الغرفة.")
        default:
            break
        }
    }

    func togetherConnection(_ connected: Bool) {
        if stage == "owner" { refreshStartButton() }
    }

    private func finishWithToast(_ text: String) {
        toast(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in self?.finish() }
    }

    private func showJoinRequest(_ user: [String: Any]?) {
        guard let u = user, !joinSheetShowing else { return }
        joinSheetShowing = true
        let box = UIStackView()
        box.axis = .vertical
        box.alignment = .center
        box.spacing = 8
        box.addArrangedSubview(TogetherAvatar.make(u, size: 72))
        let d = CigramDialog.show(in: view, icon: nil, tint: TG.teal, title: "طلب انضمام",
                                  message: u.str("name") + "\nيريد ينضم لغرفتك", content: box,
                                  actions: [CigramDialog.Action("قبول", .primary, color: TG.green) { [weak self] in self?.respond(true) },
                                            CigramDialog.Action("رفض", .secondary) { [weak self] in self?.respond(false) }])
        d.onDismiss = { [weak self] in self?.joinSheetShowing = false }
    }

    private func respond(_ accept: Bool) {
        TogetherAPI.post("/rooms/" + session.roomId + "/respond", ["accept": accept]) { [weak self] r in
            guard let self = self else { return }
            if r.ok, let room = r.json.obj("room") {
                self.session.adopt(room)
                self.renderGuestSlot()
                self.refreshStartButton()
            } else if !r.ok {
                self.toast(r.message)
            }
        }
    }
}
