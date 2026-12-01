import UIKit

// The three pieces drawn over the video in together mode, the same design as the Android CigramTogetherPlayerActivity:
//   - the white chat glyph at the LEFT edge (no background, a red badge for new messages),
//   - the chat panel that slides over the left side (bubbles with the avatar and the video time, quick emoji, the input),
//   - the «|» handle at the RIGHT edge that opens the smart panel (watch settings that are yours alone, episodes, room tools).

enum TGInk {
    static let bubble = UIColor(argb: 0x33000000)
    static let bubbleStroke = UIColor(argb: 0x40FFFFFF)
    static let divider = UIColor(argb: 0x26FFFFFF)
    static let mine = UIColor(argb: 0x40E21B14)
}

// MARK: - the chat glyph

/// A speech bubble with three dots, white, with a soft shadow so it stays visible over bright scenes.
final class TogetherChatGlyph: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.6
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        let w = bounds.width, h = bounds.height
        let s = min(w, h)
        let pad = s * 0.1
        let lineW = s * 0.085
        UIColor.white.setStroke()
        let r = CGRect(x: pad, y: pad, width: w - pad * 2, height: h * 0.74 - pad)
        let body = UIBezierPath(roundedRect: r, cornerRadius: s * 0.22)
        body.lineWidth = lineW
        body.lineJoinStyle = .round
        body.lineCapStyle = .round
        body.stroke()
        let tail = UIBezierPath()
        tail.move(to: CGPoint(x: w * 0.30, y: h * 0.74))
        tail.addLine(to: CGPoint(x: w * 0.24, y: h - pad))
        tail.addLine(to: CGPoint(x: w * 0.48, y: h * 0.74))
        tail.lineWidth = lineW
        tail.lineJoinStyle = .round
        tail.lineCapStyle = .round
        tail.stroke()
        UIColor.white.setFill()
        let cy = (r.minY + r.maxY) / 2
        let dr = s * 0.05
        for f in [0.33, 0.50, 0.67] as [CGFloat] {
            UIBezierPath(ovalIn: CGRect(x: w * f - dr, y: cy - dr, width: dr * 2, height: dr * 2)).fill()
        }
    }
}

// MARK: - one chat bubble

/// The sender's round picture (no name) and a box with rounded corners: the top of the box holds the moment of the video
/// «[HH:MM:SS]» above a thin line, then the text. Arabic text sits at the right, Latin text at the left.
final class TogetherChatBubble: UIView {
    var onTimeTap: (() -> Void)?
    var onTap: (() -> Void)?
    private let stamp = TogetherButton(frame: .zero)

    init(user: [String: Any]?, text: String, posMs: Double, mine: Bool, canSeek: Bool) {
        super.init(frame: .zero)
        let rtl = TG.isRTL(text)
        let avatar = TogetherAvatar.make(user, size: 28)

        stamp.setTitle(TogetherSession.clock(posMs), for: .normal)
        stamp.setTitleColor(UIColor(argb: 0xB3FFFFFF), for: .normal)
        stamp.titleLabel?.font = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        stamp.contentHorizontalAlignment = rtl ? .right : .left
        stamp.isUserInteractionEnabled = canSeek
        stamp.onTap = { [weak self] in self?.onTimeTap?() }
        stamp.translatesAutoresizingMaskIntoConstraints = false
        stamp.heightAnchor.constraint(equalToConstant: 14).isActive = true

        let line = UIView()
        line.backgroundColor = TGInk.divider
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true

        let body = UILabel()
        body.text = text
        body.font = Theme.font(14)
        body.textColor = .white
        body.numberOfLines = 0
        body.textAlignment = rtl ? .right : .left
        body.preferredMaxLayoutWidth = 210

        let inner = UIStackView(arrangedSubviews: [stamp, line, body])
        inner.axis = .vertical
        inner.spacing = 4
        inner.isLayoutMarginsRelativeArrangement = true
        inner.layoutMargins = UIEdgeInsets(top: 4, left: 10, bottom: 7, right: 10)
        inner.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight

        let box = UIView()
        box.backgroundColor = mine ? TGInk.mine : TGInk.bubble
        box.layer.cornerRadius = 14
        box.layer.borderWidth = 1
        box.layer.borderColor = TGInk.bubbleStroke.cgColor
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            box.widthAnchor.constraint(greaterThanOrEqualToConstant: 90),
            body.widthAnchor.constraint(lessThanOrEqualToConstant: 210),
        ])
        box.setContentHuggingPriority(UILayoutPriority(900), for: .horizontal)

        let spacer = UIView()
        spacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        let row = UIStackView(arrangedSubviews: [avatar, box, spacer])
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = 8
        row.semanticContentAttribute = rtl ? .forceRightToLeft : .forceLeftToRight
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        addGestureRecognizer(tap)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func tapped() { onTap?() }
}

// MARK: - the chat panel

final class TogetherChatPanel: UIView, UITextFieldDelegate {
    var onClose: (() -> Void)?
    var onSend: ((String) -> Void)?
    /// How far the keyboard covers the bottom of the panel.
    var keyboardInset: CGFloat = 0 { didSet { setNeedsLayout() } }

    private let shade = CAGradientLayer()
    private let closeButton = UIButton(type: .system)
    private let scroll = UIScrollView()
    private let list = UIStackView()
    private let emojiScroll = UIScrollView()
    private let input = UITextField()
    private let send = UIButton(type: .custom)
    private let quick = ["😂", "❤️", "👍", "😮", "😢", "🔥", "👏", "😍", "🤣", "😱"]

    override init(frame: CGRect) {
        super.init(frame: frame)
        semanticContentAttribute = .forceLeftToRight
        shade.colors = [UIColor(argb: 0xB3000000).cgColor, UIColor(argb: 0x40000000).cgColor]
        shade.startPoint = CGPoint(x: 0, y: 0.5)
        shade.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(shade)

        closeButton.setTitle("✕", for: .normal)
        closeButton.titleLabel?.font = Theme.font(16)
        closeButton.setTitleColor(.white, for: .normal)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        addSubview(closeButton)

        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        list.axis = .vertical
        list.spacing = 10
        list.alignment = .fill
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            list.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -6),
            list.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 10),
            list.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -10),
            list.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -20),
        ])
        addSubview(scroll)

        emojiScroll.showsHorizontalScrollIndicator = false
        var x: CGFloat = 8
        for e in quick {
            let b = TogetherButton(frame: CGRect(x: x, y: 0, width: 40, height: 40))
            b.setTitle(e, for: .normal)
            b.titleLabel?.font = Theme.font(20)
            b.onTap = { [weak self] in self?.input.insertText(e) }
            emojiScroll.addSubview(b)
            x += 40
        }
        emojiScroll.contentSize = CGSize(width: x + 8, height: 40)
        addSubview(emojiScroll)

        input.attributedPlaceholder = NSAttributedString(string: "اكتب رسالة…", attributes: [.foregroundColor: UIColor(argb: 0x99FFFFFF)])
        input.textColor = .white
        input.font = Theme.font(14)
        input.backgroundColor = TGInk.bubble
        input.layer.cornerRadius = 21
        input.layer.borderWidth = 1
        input.layer.borderColor = TGInk.bubbleStroke.cgColor
        input.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        input.leftViewMode = .always
        input.rightView = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 1))
        input.rightViewMode = .always
        input.returnKeyType = .send
        input.autocorrectionType = .default
        input.delegate = self
        addSubview(input)

        send.setTitle("➤", for: .normal)
        send.titleLabel?.font = Theme.font(18, .bold)
        send.setTitleColor(.white, for: .normal)
        send.backgroundColor = TG.red
        send.layer.cornerRadius = 21
        send.semanticContentAttribute = .forceLeftToRight
        send.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        addSubview(send)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        shade.frame = bounds
        let s = safeAreaInsets
        let top = s.top
        let bottomSafe = keyboardInset > 0 ? 0 : s.bottom
        let left = s.left
        let w = bounds.width
        closeButton.frame = CGRect(x: w - 44, y: top, width: 40, height: 40)
        let inputH: CGFloat = 42
        let inputY = bounds.height - keyboardInset - bottomSafe - inputH - 10
        let sendW: CGFloat = 42
        send.frame = CGRect(x: w - 8 - sendW, y: inputY, width: sendW, height: sendW)
        input.frame = CGRect(x: left + 8, y: inputY, width: w - left - 8 - 8 - sendW - 6, height: inputH)
        emojiScroll.frame = CGRect(x: left, y: inputY - 4 - 40, width: w - left, height: 40)
        let scrollTop = top + 40
        scroll.frame = CGRect(x: left, y: scrollTop, width: w - left, height: max(0, emojiScroll.frame.minY - scrollTop))
    }

    // MARK: content

    @discardableResult
    func addBubble(user: [String: Any]?, text: String, posMs: Double, mine: Bool, canSeek: Bool) -> TogetherChatBubble {
        let b = TogetherChatBubble(user: user, text: text, posMs: posMs, mine: mine, canSeek: canSeek)
        list.addArrangedSubview(b)
        scrollToEnd()
        return b
    }

    func addSystemLine(_ text: String) {
        let l = UILabel()
        l.text = text
        l.font = Theme.font(11)
        l.textColor = UIColor(argb: 0x99FFFFFF)
        l.textAlignment = .center
        l.numberOfLines = 0
        list.addArrangedSubview(l)
        scrollToEnd()
    }

    func clear() {
        for v in list.arrangedSubviews {
            list.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
    }

    func scrollToEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.scroll.layoutIfNeeded()
            let y = max(-self.scroll.contentInset.top, self.scroll.contentSize.height - self.scroll.bounds.height)
            self.scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        }
    }

    func dismissKeyboard() { input.resignFirstResponder() }

    @objc private func closeTapped() { onClose?() }

    @objc private func sendTapped() {
        let t = (input.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return }
        input.text = ""
        onSend?(t)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        sendTapped()
        return true
    }
}

// MARK: - the smart panel («|»)

/// The panel the «|» handle opens: a dark sheet with rounded left corners. It only knows how to draw rows; the controller says which.
final class TogetherSmartPanel: UIView {
    private let scroll = UIScrollView()
    private let body = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        semanticContentAttribute = .forceLeftToRight
        backgroundColor = UIColor(argb: 0xF2111113)
        layer.cornerRadius = 18
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        addSubview(scroll)
        body.axis = .vertical
        body.alignment = .fill
        body.spacing = 6
        body.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            body.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
            body.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 14),
            body.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -14),
            body.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -28),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let s = safeAreaInsets
        scroll.frame = CGRect(x: 0, y: s.top, width: bounds.width - s.right, height: max(0, bounds.height - s.top - s.bottom))
    }

    /// Remembers the scroll position across a rebuild (a choice was tapped: the panel redraws in place).
    func reset() {
        for v in body.arrangedSubviews {
            body.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
    }

    var scrollOffset: CGPoint {
        get { return scroll.contentOffset }
        set { scroll.setContentOffset(newValue, animated: false) }
    }

    private func label(_ text: String, size: CGFloat, weight: UIFont.Weight, color: UIColor) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = Theme.font(size, weight)
        l.textColor = color
        l.textAlignment = .right
        l.numberOfLines = 0
        return l
    }

    func addTitle(_ text: String) {
        body.addArrangedSubview(label(text, size: 15, weight: .bold, color: .white))
    }

    /// The members' pictures (a faded one is offline) and a line about the connection; a tap opens the participants.
    func addWho(users: [([String: Any], Bool)], status: String, tap: @escaping () -> Void) {
        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 4
        row.semanticContentAttribute = .forceRightToLeft
        for (u, online) in users {
            let a = TogetherAvatar.make(u, size: 26)
            a.alpha = online ? 1 : 0.4
            row.addArrangedSubview(a)
        }
        if let last = row.arrangedSubviews.last { row.setCustomSpacing(8, after: last) }
        let st = label(status, size: 12, weight: .regular, color: TG.muted)
        st.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        row.addArrangedSubview(st)
        let b = TogetherButton(frame: .zero)
        b.onTap = tap
        b.translatesAutoresizingMaskIntoConstraints = false
        row.translatesAutoresizingMaskIntoConstraints = false
        let holder = UIView()
        holder.addSubview(row)
        holder.addSubview(b)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: holder.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
            b.topAnchor.constraint(equalTo: holder.topAnchor),
            b.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            b.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            b.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        body.addArrangedSubview(holder)
    }

    func addSection(_ text: String) {
        let line = UIView()
        line.backgroundColor = TGInk.divider
        line.translatesAutoresizingMaskIntoConstraints = false
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        if let last = body.arrangedSubviews.last { body.setCustomSpacing(12, after: last) }
        body.addArrangedSubview(line)
        body.setCustomSpacing(10, after: line)
        let t = label(text, size: 13, weight: .bold, color: .white)
        t.alpha = 0.75
        body.addArrangedSubview(t)
    }

    func addInfo(_ text: String) {
        body.addArrangedSubview(label(text, size: 12, weight: .regular, color: TG.muted))
    }

    /// A small coloured line («الموسم 2») between rows.
    func addHeader(_ text: String, color: UIColor) {
        if let last = body.arrangedSubviews.last { body.setCustomSpacing(8, after: last) }
        body.addArrangedSubview(label(text, size: 12.5, weight: .bold, color: color))
    }

    /// «الجودة»: a label and a row of pills; the chosen one is white with black text.
    func addChoice(_ title: String, options: [String], selected: Int, pick: @escaping (Int) -> Void) {
        let l = label(title, size: 12.5, weight: .regular, color: TG.muted)
        body.addArrangedSubview(l)
        body.setCustomSpacing(4, after: l)
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .fillEqually
        row.spacing = 6
        row.semanticContentAttribute = .forceRightToLeft
        for (i, o) in options.enumerated() {
            let on = i == selected
            let b = TogetherButton(frame: .zero)
            b.setTitle(o, for: .normal)
            b.setTitleColor(on ? .black : .white, for: .normal)
            b.titleLabel?.font = Theme.font(12, on ? .bold : .regular)
            b.titleLabel?.adjustsFontSizeToFitWidth = true
            b.titleLabel?.minimumScaleFactor = 0.7
            b.backgroundColor = on ? .white : .clear
            b.layer.cornerRadius = 16
            b.layer.borderWidth = on ? 0 : 1
            b.layer.borderColor = TGInk.bubbleStroke.cgColor
            b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
            b.onTap = { pick(i) }
            row.addArrangedSubview(b)
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        row.heightAnchor.constraint(equalToConstant: 34).isActive = true
        body.addArrangedSubview(row)
        body.setCustomSpacing(8, after: row)
    }

    func addRow(_ text: String, highlighted: Bool = false, tap: @escaping () -> Void) {
        let b = TogetherButton(frame: .zero)
        b.setTitle(text, for: .normal)
        b.setTitleColor(.white, for: .normal)
        b.titleLabel?.font = Theme.font(13.5, highlighted ? .bold : .regular)
        b.contentHorizontalAlignment = .right
        b.contentEdgeInsets = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        b.backgroundColor = highlighted ? UIColor(argb: 0x33E21B14) : UIColor(argb: 0x14FFFFFF)
        b.layer.cornerRadius = 12
        if highlighted {
            b.layer.borderWidth = 1
            b.layer.borderColor = UIColor(argb: 0x80E21B14).cgColor
        }
        b.onTap = tap
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 42).isActive = true
        body.addArrangedSubview(b)
    }
}
