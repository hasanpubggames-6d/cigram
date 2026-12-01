import UIKit

// The pieces of «شاهد مع صديقك» that every screen shares: the palette (the Android CigramUI values), a closure button, the round
// avatar, the dark dialog card (the Android CigramUI.sheet) and the orange «شلون تحب تشاهد؟» chooser.

enum TG {
    static let bg = UIColor(argb: 0xFF1B1B1F)
    static let bgSoft = UIColor(argb: 0xFF26262B)
    static let stroke = UIColor(argb: 0xFF34343A)
    static let page = UIColor(argb: 0xFF0E0E10)
    static let red = UIColor(argb: 0xFFE21B14)
    static let teal = UIColor(argb: 0xFF26A5B5)
    static let green = UIColor(argb: 0xFF3DDC97)
    static let amber = UIColor(argb: 0xFFE9A23B)
    static let muted = UIColor(argb: 0xFF8E8E94)
    static let orange = UIColor(argb: 0xFFFF8A1F)
    static let neutral = UIColor(argb: 0xFF34343A)

    /// A stable colour for a name / uid (the same person keeps the same colour between launches).
    static func avatarColor(_ key: String) -> UIColor {
        let palette: [UInt32] = [0xFF26A5B5, 0xFFE9A23B, 0xFF7C6CF0, 0xFF3DDC97, 0xFFE2546B, 0xFF4A90D9]
        var h: UInt32 = 5381
        for b in key.utf8 { h = (h &* 33) &+ UInt32(b) }
        return UIColor(argb: palette[Int(h % UInt32(palette.count))])
    }

    /// RTL text drawn by hand: the first strong letter decides the direction (Arabic → right, Latin → left, emoji alone → right).
    static func isRTL(_ s: String) -> Bool {
        for u in s.unicodeScalars {
            let v = u.value
            if (v >= 0x0590 && v <= 0x08FF) || (v >= 0xFB1D && v <= 0xFDFF) || (v >= 0xFE70 && v <= 0xFEFF) { return true }
            if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) || (v >= 0xC0 && v <= 0x24F) { return false }
        }
        return true
    }
}

// MARK: - a button that runs a closure

final class TogetherButton: UIButton {
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addTarget(self, action: #selector(fire), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func fire() { onTap?() }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }

    /// A filled pill (corners = 50 % of the height).
    static func pill(_ title: String, fill: UIColor, ink: UIColor = .white, height: CGFloat = 52, size: CGFloat = 16,
                     tap: @escaping () -> Void) -> TogetherButton {
        let b = TogetherButton(frame: .zero)
        b.setTitle(title, for: .normal)
        b.setTitleColor(ink, for: .normal)
        b.titleLabel?.font = Theme.font(size, .bold)
        b.backgroundColor = fill
        b.layer.cornerRadius = height / 2
        b.onTap = tap
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: height).isActive = true
        return b
    }
}

// MARK: - avatar

/// The member's round picture (avatar_url from the server), or a coloured circle with the first letter of the name.
final class TogetherAvatar: UIView {
    private let letter = UILabel()
    private let photo = UIImageView()
    private var shown: URL?

    init(size: CGFloat) {
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        layer.cornerRadius = size / 2
        clipsToBounds = true
        letter.font = Theme.font(size * 0.42, .bold)
        letter.textColor = .white
        letter.textAlignment = .center
        photo.contentMode = .scaleAspectFill
        photo.clipsToBounds = true
        addSubview(letter)
        addSubview(photo)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        letter.frame = bounds
        photo.frame = bounds
    }

    func configure(_ user: [String: Any]?) {
        let name = user?.str("name") ?? ""
        letter.text = name.isEmpty ? "؟" : String(name.prefix(1))
        backgroundColor = TG.avatarColor(user?.str("uid", name) ?? name)
        photo.image = nil
        shown = nil
        let s = user?.str("avatar_url") ?? ""
        guard s.hasPrefix("https://"), let u = URL(string: s) else { return }
        shown = u
        ImageLoader.shared.load(u, maxPixel: 160) { [weak self] img in
            guard let self = self, self.shown == u else { return }
            self.photo.image = img
        }
    }

    static func make(_ user: [String: Any]?, size: CGFloat) -> TogetherAvatar {
        let a = TogetherAvatar(size: size)
        a.configure(user)
        return a
    }
}

// MARK: - the dialog card

/// A dark centred card over a dim: an icon, a title, a message, an optional view, and buttons stacked under it
/// (the Android CigramUI.sheet: primary · danger · secondary). Tapping the dim closes it.
final class CigramDialog: UIView {
    enum Style { case primary, danger, secondary }

    struct Action {
        let title: String
        let style: Style
        let color: UIColor
        let keepOpen: Bool
        let handler: (() -> Void)?
        init(_ title: String, _ style: Style = .primary, color: UIColor = TG.red, keepOpen: Bool = false, _ handler: (() -> Void)? = nil) {
            self.title = title
            self.style = style
            self.color = color
            self.keepOpen = keepOpen
            self.handler = handler
        }
    }

    private let dim = UIControl()
    private let card = UIScrollView()
    private let stack = UIStackView()
    var onDismiss: (() -> Void)?
    private var closed = false

    @discardableResult
    static func show(in host: UIView, icon: String? = nil, tint: UIColor = TG.teal, title: String, message: String? = nil,
                     content: UIView? = nil, actions: [Action]) -> CigramDialog {
        let d = CigramDialog(frame: host.bounds)
        d.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        d.build(icon: icon, tint: tint, title: title, message: message, content: content, actions: actions)
        host.addSubview(d)
        d.alpha = 0
        d.card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut], animations: {
            d.alpha = 1
            d.card.transform = .identity
        }, completion: nil)
        return d
    }

    private func build(icon: String?, tint: UIColor, title: String, message: String?, content: UIView?, actions: [Action]) {
        semanticContentAttribute = .forceRightToLeft
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        dim.frame = bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.addTarget(self, action: #selector(dimTapped), for: .touchUpInside)
        addSubview(dim)

        card.backgroundColor = TG.bgSoft
        card.layer.cornerRadius = 24
        card.layer.borderWidth = 1
        card.layer.borderColor = UIColor(white: 1, alpha: 0.08).cgColor
        card.clipsToBounds = true
        card.showsVerticalScrollIndicator = false
        card.alwaysBounceVertical = false
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        if let name = icon, let img = PlayerIcon.image([name], size: 24, weight: .semibold) {
            let holder = UIView()
            holder.translatesAutoresizingMaskIntoConstraints = false
            let disc = UIView()
            disc.backgroundColor = tint.withAlphaComponent(0.2)
            disc.layer.cornerRadius = 28
            disc.translatesAutoresizingMaskIntoConstraints = false
            let iv = UIImageView(image: img)
            iv.tintColor = tint
            iv.contentMode = .center
            iv.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(disc)
            disc.addSubview(iv)
            NSLayoutConstraint.activate([
                disc.widthAnchor.constraint(equalToConstant: 56), disc.heightAnchor.constraint(equalToConstant: 56),
                disc.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                disc.topAnchor.constraint(equalTo: holder.topAnchor), disc.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                iv.centerXAnchor.constraint(equalTo: disc.centerXAnchor), iv.centerYAnchor.constraint(equalTo: disc.centerYAnchor),
            ])
            stack.addArrangedSubview(holder)
        }

        let t = UILabel()
        t.text = title
        t.font = Theme.font(18, .bold)
        t.textColor = .white
        t.textAlignment = .center
        t.numberOfLines = 0
        stack.addArrangedSubview(t)

        if let m = message, !m.isEmpty {
            let l = UILabel()
            l.text = m
            l.font = Theme.font(14.5)
            l.textColor = Theme.text2
            l.textAlignment = .center
            l.numberOfLines = 0
            stack.addArrangedSubview(l)
        }
        if let c = content { stack.addArrangedSubview(c) }

        for a in actions {
            let b: TogetherButton
            switch a.style {
            case .primary: b = TogetherButton.pill(a.title, fill: a.color, height: 50) { }
            case .danger: b = TogetherButton.pill(a.title, fill: TG.red, height: 50) { }
            case .secondary:
                b = TogetherButton.pill(a.title, fill: UIColor(white: 1, alpha: 0.08), ink: UIColor(white: 1, alpha: 0.85), height: 46, size: 15) { }
            }
            let handler = a.handler
            let keep = a.keepOpen
            b.onTap = { [weak self] in
                if !keep { self?.close() }
                handler?()
            }
            stack.addArrangedSubview(b)
        }

        let g = safeAreaLayoutGuide
        let width = card.widthAnchor.constraint(equalToConstant: 360)
        width.priority = UILayoutPriority(900)
        let fit = card.heightAnchor.constraint(equalTo: stack.heightAnchor, constant: 44)
        fit.priority = UILayoutPriority(800)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            width,
            card.leadingAnchor.constraint(greaterThanOrEqualTo: g.leadingAnchor, constant: 20),
            card.trailingAnchor.constraint(lessThanOrEqualTo: g.trailingAnchor, constant: -20),
            card.heightAnchor.constraint(lessThanOrEqualTo: g.heightAnchor, constant: -16),
            fit,
            stack.topAnchor.constraint(equalTo: card.contentLayoutGuide.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: card.contentLayoutGuide.bottomAnchor, constant: -22),
            stack.leadingAnchor.constraint(equalTo: card.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: card.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: card.frameLayoutGuide.widthAnchor, constant: -40),
        ])
    }

    @objc private func dimTapped() { close() }

    func close() {
        if closed { return }
        closed = true
        UIView.animate(withDuration: 0.15, animations: { self.alpha = 0 }, completion: { _ in
            self.removeFromSuperview()
            self.onDismiss?()
        })
    }
}

// MARK: - «شلون تحب تشاهد؟» (the orange chooser)

/// The card the Android app shows after «شاهد هَسه»: orange, corners = 20 % of the shorter side, white pill buttons with black text,
/// «إلغاء لاحقاً» outlined under them.
final class TogetherChooser: UIView {
    private let dim = UIControl()
    private let card = UIView()
    private var onTogether: (() -> Void)?
    private var onSolo: (() -> Void)?
    private static var showing = false

    /// Shows the chooser over `vc`. `together` = «شاهد مع صديقك», `solo` = «شاهد بمفردك».
    static func present(from vc: UIViewController, together: @escaping () -> Void, solo: @escaping () -> Void) {
        if showing { return }                                   // a quick double tap: one card only
        let host: UIView = vc.view.window ?? vc.view
        showing = true
        let c = TogetherChooser(frame: host.bounds)
        c.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        c.onTogether = together
        c.onSolo = solo
        c.build()
        host.addSubview(c)
        c.alpha = 0
        c.card.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut], animations: {
            c.alpha = 1
            c.card.transform = .identity
        }, completion: nil)
    }

    private func build() {
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        dim.frame = bounds
        dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        dim.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        addSubview(dim)

        card.backgroundColor = TG.orange
        card.layer.cornerRadius = 28
        card.translatesAutoresizingMaskIntoConstraints = false
        addSubview(card)

        let title = UILabel()
        title.text = "شلون تحب تشاهد؟"
        title.font = Theme.font(21, .heavy)
        title.textColor = .black
        title.textAlignment = .center

        let together = TogetherButton.pill("شاهد مع صديقك", fill: .white, ink: .black, height: 56, size: 17) { [weak self] in
            let h = self?.onTogether
            self?.dismiss { h?() }
        }
        let solo = TogetherButton.pill("شاهد بمفردك", fill: .white, ink: .black, height: 56, size: 17) { [weak self] in
            let h = self?.onSolo
            self?.dismiss { h?() }
        }
        let cancel = TogetherButton.pill("إلغاء لاحقاً", fill: .clear, ink: .black, height: 46, size: 15) { [weak self] in self?.dismiss(nil) }
        cancel.layer.borderWidth = 1
        cancel.layer.borderColor = UIColor.black.withAlphaComponent(0.35).cgColor

        // «إلغاء لاحقاً» is narrower than the two main buttons (36 pt in from each side, like the Android card)
        let cancelHolder = UIView()
        cancel.translatesAutoresizingMaskIntoConstraints = false
        cancelHolder.addSubview(cancel)
        NSLayoutConstraint.activate([
            cancel.topAnchor.constraint(equalTo: cancelHolder.topAnchor),
            cancel.bottomAnchor.constraint(equalTo: cancelHolder.bottomAnchor),
            cancel.leadingAnchor.constraint(equalTo: cancelHolder.leadingAnchor, constant: 36),
            cancel.trailingAnchor.constraint(equalTo: cancelHolder.trailingAnchor, constant: -36),
        ])

        let box = UIStackView(arrangedSubviews: [title, together, solo, cancelHolder])
        box.axis = .vertical
        box.spacing = 12
        box.setCustomSpacing(20, after: title)
        box.setCustomSpacing(18, after: solo)
        box.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(box)

        let width = card.widthAnchor.constraint(equalToConstant: 400)
        width.priority = UILayoutPriority(900)
        NSLayoutConstraint.activate([
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            width,
            card.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.86),
            box.topAnchor.constraint(equalTo: card.topAnchor, constant: 30),
            box.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22),
            box.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            box.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let shorter = min(card.bounds.width, card.bounds.height)
        if shorter > 0 { card.layer.cornerRadius = shorter * 0.20 }
    }

    @objc private func cancelTapped() { dismiss(nil) }

    private func dismiss(_ then: (() -> Void)?) {
        TogetherChooser.showing = false
        UIView.animate(withDuration: 0.15, animations: { self.alpha = 0 }, completion: { _ in
            self.removeFromSuperview()
            then?()
        })
    }
}
