//
//  MoonbumZoom.swift
//  VoidLink (Moonbum – Tors utgave)
//
//  Zoom-knapp for Native Touch, som i Moonlight: trykk på knappen for å zoome inn (2×).
//  Mens du er innzoomet, glir bildet etter cursoren (der du sist rørte skjermen – lest fra hele vinduet),
//  så det du jobber med alltid er synlig. Trykk igjen for å zoome ut.
//  Holdt i egen fil så oppdateringer fra VoidLink går greit inn.
//

import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Ser alle berøringer i vinduet uten å ta dem fra noen (gjenkjenner aldri noe selv).
private final class MoonbumTouchObserver: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouch: ((UITouch, Bool) -> Void)?   // (berøring, true = ny berøring)
    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { touches.first.map { onTouch?($0, true) } }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { touches.first.map { onTouch?($0, false) } }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { finishIfDone(event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { finishIfDone(event) }
    /// Når alle fingrene er løftet: gi opp (uten å ha tatt noe), så den er klar for neste berøring.
    private func finishIfDone(_ event: UIEvent) {
        let allDone = event.allTouches?.allSatisfy { $0.phase == .ended || $0.phase == .cancelled } ?? true
        if allDone { state = .failed }
    }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

@objc class MoonbumZoom: NSObject {

    private static let zoomScale: CGFloat = 2.0
    private static let buttonSize: CGFloat = 48

    private static var button: UIView?
    private static var iconView: UIImageView?
    private static weak var streamView: StreamView?
    private static var isZoomed = false
    /// Der cursoren sist var (der du sist rørte), i streamView-koordinater uten zoom.
    private static var cursor: CGPoint?
    private static var lastFinger: CGPoint?
    /// Hvor mye bildet glir per punkt du drar. Pekeren går 50 % raskere enn fingeren
    /// (MoonbumPointerVelocity), så bildet glir like mye raskere for å holde følge.
    private static let followFactor: CGFloat = 1.5
    // Midlertidig feilsøking (Tor 9.12.2026): viser om cursoren meldes inn og om bildet flyttes.
    private static var debugLabel: UILabel?
    private static var cursorCount = 0
    private static var panCount = 0
    private static var observer: MoonbumTouchObserver?

    private static var scrollView: UIScrollView? {
        streamView?.superview as? UIScrollView
    }

    // MARK: - Knappen

    /// Legger knappen i strømvinduet (og holder den øverst). Kalles fra StreamFrameViewController ved hver layout.
    @objc static func attach(to view: UIView, streamView: StreamView?) {
        self.streamView = streamView
        let button = self.button ?? makeButton()
        if button.superview !== view {
            button.removeFromSuperview()
            view.addSubview(button)
        }
        view.bringSubviewToFront(button)
        let label = debugLabel ?? makeDebugLabel()
        if label.superview !== view { label.removeFromSuperview(); view.addSubview(label) }
        view.bringSubviewToFront(label)
        // Lytt på alle berøringer i vinduet (Native Touch går ikke alltid via StreamView).
        if let window = view.window {
            let obs = observer ?? {
                let o = MoonbumTouchObserver(target: nil, action: nil)
                o.onTouch = { touch, isNew in
                    guard let sv = MoonbumZoom.streamView, touch.view !== MoonbumZoom.button,
                          touch.view?.isDescendant(of: MoonbumZoom.button ?? UIView()) != true else { return }
                    MoonbumZoom.cursor = touch.location(in: sv)
                    // Du drar som på en styreflate: cursoren følger fingerens bevegelse, ikke fingerens plass.
                    // Bildet glir derfor med en gang i samme retning som du drar.
                    let now = touch.location(in: nil)
                    if !isNew, let last = MoonbumZoom.lastFinger { MoonbumZoom.dragged(dx: now.x - last.x, dy: now.y - last.y) }
                    MoonbumZoom.lastFinger = now
                }
                observer = o
                return o
            }()
            if obs.view !== window { obs.view?.removeGestureRecognizer(obs); window.addGestureRecognizer(obs) }
        }
        // Høyre kant, et stykke over hjørnet nede til høyre (der er det plass til høyreklikk-widgeten).
        let area = view.bounds.inset(by: view.safeAreaInsets)
        button.center = CGPoint(x: area.maxX - buttonSize / 2 - 10,
                                y: area.maxY - buttonSize * 1.5 - 24)
        label.frame = CGRect(x: button.frame.maxX - 220, y: button.frame.minY - 22, width: 220, height: 18)
        // Bildet kan ha blitt satt tilbake til 1× (f.eks. ved bretting); hold knappen i takt.
        if isZoomed, let scroll = scrollView, scroll.zoomScale < 1.01 { setZoomed(false) }
    }

    private static func makeDebugLabel() -> UILabel {
        let label = UILabel()
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = UIColor(white: 1, alpha: 0.8)
        label.textAlignment = .right
        label.layer.zPosition = 1000
        label.isUserInteractionEnabled = false
        debugLabel = label
        updateDebug()
        return label
    }

    private static func updateDebug(_ extra: String = "") {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        debugLabel?.text = "v\(version) c\(cursorCount) p\(panCount) \(extra)"
    }

    private static func makeButton() -> UIView {
        let size = buttonSize
        let button = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        button.backgroundColor = UIColor(white: 0.1, alpha: 0.45)
        button.layer.cornerRadius = 14
        button.layer.borderWidth = 1
        button.layer.borderColor = UIColor(white: 0.9, alpha: 0.25).cgColor
        button.layer.zPosition = 1000
        button.isExclusiveTouch = true
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.accessibilityLabel = "Zoom"

        let icon = UIImageView(frame: button.bounds)
        icon.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        icon.contentMode = .center
        icon.tintColor = UIColor(white: 1.0, alpha: 0.85)
        button.addSubview(icon)
        iconView = icon

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        button.addGestureRecognizer(tap)
        self.button = button
        updateIcon()
        return button
    }

    @objc private static func handleTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        setZoomed(!isZoomed)
    }

    private static func updateIcon() {
        let name = isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass"
        iconView?.image = UIImage(systemName: name,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        button?.accessibilityLabel = isZoomed ? "Zoom ut" : "Zoom inn"
    }

    // MARK: - Zoom

    private static func setZoomed(_ zoomed: Bool) {
        isZoomed = zoomed
        updateIcon()
        guard let streamView = streamView, let scroll = scrollView else { return }
        if zoomed {
            let anchor = cursor ?? CGPoint(x: videoRect.midX, y: videoRect.midY)
            // Gå via VoidLinks egen forstørrelse, ellers setter VoidLink zoomen tilbake til 1× ved neste layout.
            let vc = StreamFrameViewController.sharedInstance()
            vc?.moonbumRestoreMagnifier(offset: scroll.contentOffset, scale: zoomScale, animated: false)
            // Midt på det du sist rørte, men aldri utenfor bildet.
            let target = streamView.convert(anchor, to: scroll)
            let wanted = CGPoint(x: target.x - scroll.bounds.width / 2,
                                 y: target.y - scroll.bounds.height / 2)
            vc?.moonbumRestoreMagnifier(offset: clampedToVideo(wanted), scale: zoomScale, animated: false)
        } else {
            let vc = StreamFrameViewController.sharedInstance()
            vc?.moonbumRestoreMagnifier(offset: vc?.restingStreamViewOffset() ?? .zero, scale: 1.0, animated: true)
            _ = streamView
        }
    }

    // MARK: - Følg cursoren

    /// Fingeren er dratt (dx, dy) skjermpunkter: flytt bildet like mye i samme retning.
    static func dragged(dx: CGFloat, dy: CGFloat) {
        cursorCount += 1
        guard isZoomed, let scroll = scrollView, scroll.zoomScale > 1.01 else { updateDebug(); return }
        let wanted = CGPoint(x: scroll.contentOffset.x + dx * followFactor,
                             y: scroll.contentOffset.y + dy * followFactor)
        let clamped = clampedToVideo(wanted)
        if abs(clamped.x - scroll.contentOffset.x) > 0.5 || abs(clamped.y - scroll.contentOffset.y) > 0.5 {
            StreamFrameViewController.sharedInstance()?.moonbumRestoreMagnifier(offset: clamped, scale: scroll.zoomScale, animated: false)
            panCount += 1
        }
        updateDebug(String(format: "d%.0f o%.0f", dx, scroll.contentOffset.x))
    }

    /// Kalles fra Native Touch når du rører skjermen. `point` er i streamView-koordinater.
    @objc static func cursorMoved(to point: CGPoint) {
        cursor = point
        cursorCount += 1
        guard isZoomed, let streamView = streamView, let scroll = scrollView,
              scroll.zoomScale > 1.01 else {
            updateDebug(isZoomed ? (scrollView == nil ? "ingen scroll" : "z\(String(format: "%.2f", scrollView?.zoomScale ?? 0))") : "")
            return
        }
        // Bildet flyttes først når cursoren kommer nær kanten av det synlige, og bare akkurat nok.
        let viewport = scroll.bounds
        let follow = viewport.insetBy(dx: viewport.width * 0.2, dy: viewport.height * 0.2)
        let target = streamView.convert(point, to: scroll)
        var offset = scroll.contentOffset
        offset.x += target.x - min(max(target.x, follow.minX), follow.maxX)
        offset.y += target.y - min(max(target.y, follow.minY), follow.maxY)
        let clamped = clampedToVideo(offset)
        if abs(clamped.x - scroll.contentOffset.x) > 0.5 || abs(clamped.y - scroll.contentOffset.y) > 0.5 {
            StreamFrameViewController.sharedInstance()?.moonbumRestoreMagnifier(offset: clamped, scale: scroll.zoomScale, animated: false)
            panCount += 1
        }
        updateDebug(String(format: "x%.0f o%.0f", point.x, scroll.contentOffset.x))
    }

    // MARK: - Geometri

    private static var videoRect: CGRect {
        guard let streamView = streamView else { return .zero }
        let bounds = streamView.bounds
        let size = streamView.getVideoAreaSize()
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    /// Holder bildet over hele skjermen der det går; ellers sentrert.
    private static func clampedToVideo(_ offset: CGPoint) -> CGPoint {
        guard let streamView = streamView, let scroll = scrollView else { return offset }
        let video = streamView.convert(videoRect, to: scroll)
        func axis(_ value: CGFloat, _ minEdge: CGFloat, _ maxEdge: CGFloat, _ length: CGFloat) -> CGFloat {
            let low = minEdge, high = maxEdge - length
            if high < low { return (low + high) / 2 }
            return min(max(value, low), high)
        }
        return CGPoint(x: axis(offset.x, video.minX, video.maxX, scroll.bounds.width),
                       y: axis(offset.y, video.minY, video.maxY, scroll.bounds.height))
    }
}
