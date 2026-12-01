import UIKit

/// The «Cigram» wordmark of the Home header, drawn exactly like the Android CigramWordmark:
///  - heavy letters filled with a two-way gradient: from top to bottom the ink goes from a cool grey (0x8E8E96) to white,
///    and across the word a soft band of light (0xB9B9C0 ⇄ white) drifts from the RIGHT to the LEFT, very slowly
///    (one full pass every 14 s); the two gradients are multiplied, as the Android ComposeShader does;
///  - only the colours move: the letters never scale, move or fade, so the header stays perfectly still;
///  - the drift runs only while the word is on screen, at 25 frames a second, and not at all when «Reduce Motion» is on.
final class CigramWordmarkView: UIView {
    private let imageView = UIImageView()
    private let maskLabel = UILabel()
    private var link: CADisplayLink?
    private let loop: CFTimeInterval = 14
    private let pad: CGFloat = 2

    init(text: String, size: CGFloat) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        maskLabel.text = text
        maskLabel.font = Theme.font(size, .black)
        maskLabel.textColor = .black
        maskLabel.backgroundColor = .clear
        maskLabel.textAlignment = .center
        let s = maskLabel.sizeThatFits(CGSize(width: 400, height: 80))
        frame = CGRect(x: 0, y: 0, width: ceil(s.width) + pad * 2, height: ceil(s.height) + pad * 2)
        imageView.contentMode = .scaleToFill
        addSubview(imageView)
        imageView.mask = maskLabel
        NotificationCenter.default.addObserver(self, selector: #selector(motionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        link?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    override var intrinsicContentSize: CGSize { return bounds.size }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = bounds
        maskLabel.frame = bounds
        render(phase: currentPhase())
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { start() } else { stop() }
    }

    @objc private func motionChanged() {
        if window != nil { start() }
    }

    private func start() {
        stop()
        render(phase: currentPhase())
        if UIAccessibility.isReduceMotionEnabled { return }                 // a still word (the Android «animations off»)
        let target = WeakDisplayTarget(self)
        let l = CADisplayLink(target: target, selector: #selector(WeakDisplayTarget.tick))
        if #available(iOS 10.0, *) { l.preferredFramesPerSecond = 25 }       // 25 fps is plenty for a drift this slow
        l.add(to: .main, forMode: .common)
        link = l
    }

    private func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func step() {
        if window == nil || isHidden || alpha < 0.01 { return }
        render(phase: currentPhase())
    }

    /// Where the light is (0…1 of one pass). Taken from the clock, so a header that comes back continues where it would be.
    private func currentPhase() -> CGFloat {
        let t = CACurrentMediaTime().truncatingRemainder(dividingBy: loop)
        return CGFloat(t / loop)
    }

    private func render(phase: CGFloat) {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let fmt = UIGraphicsImageRendererFormat.default()
        fmt.scale = UIScreen.main.scale
        fmt.opaque = false
        let img = UIGraphicsImageRenderer(size: size, format: fmt).image { r in
            let c = r.cgContext
            let cs = CGColorSpaceCreateDeviceRGB()
            let w = size.width, h = size.height
            // top → bottom: a cool grey to white (from 12 % to 90 % of the height, clamped outside)
            let top = UIColor(argb: 0xFF8E8E96).cgColor, bottom = UIColor.white.cgColor
            if let v = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1]) {
                c.drawLinearGradient(v, start: CGPoint(x: 0, y: h * 0.12), end: CGPoint(x: 0, y: h * 0.9),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            // across: a band of light, twice the word's width, mirrored, so it re-enters from the right as it leaves on the left
            c.setBlendMode(.multiply)
            let dim = UIColor(argb: 0xFFB9B9C0).cgColor, lit = UIColor.white.cgColor
            if let band = CGGradient(colorsSpace: cs, colors: [dim, lit, dim, lit, dim] as CFArray,
                                     locations: [0, 0.25, 0.5, 0.75, 1]) {
                let span = w * 2
                let shift = -phase * span                                   // right → left
                for k in -1...1 {
                    let x0 = shift + CGFloat(k) * span
                    c.drawLinearGradient(band, start: CGPoint(x: x0, y: 0), end: CGPoint(x: x0 + span, y: 0), options: [])
                }
            }
        }
        imageView.image = img
    }
}

/// CADisplayLink keeps its target alive: this hop lets the wordmark go away when its screen does.
private final class WeakDisplayTarget: NSObject {
    private weak var owner: CigramWordmarkView?
    init(_ o: CigramWordmarkView) { owner = o }
    @objc func tick() { owner?.step() }
}
