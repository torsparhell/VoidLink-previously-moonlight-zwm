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

/// Lar knipe-zoomen virke sammen med VoidLinks egne gester.
private final class MoonbumGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = MoonbumGestureDelegate()
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Museakselerasjon på indre skjerm (Tor 23.12.2026). Den i Windows er slått av mens Moonbum er koblet til
/// (visning/musaks), for på ytre skjerm må bildet vite nøyaktig hvor pekeren er. På indre skjerm føles det tregt,
/// så der lager Moonbum den samme kurven selv før bevegelsen sendes. Da vet bildet fortsatt hvor pekeren er.
/// Ytre skjerm er alltid stående og indre alltid liggende, så formen på skjermen sier hvilken det er.
enum MoonbumAcceleration {
    /// Målt i Windows: musepunkter i én hendelse → piksler per punkt (visning/musaks/README.md).
    private static let curve: [(size: Double, gain: Double)] = [(1, 0.57), (6, 0.90), (15, 1.27), (30, 1.99), (60, 2.33)]
    private static let lock = NSLock()
    private static var isOn = false
    private static var restX = 0.0, restY = 0.0   // brøkdeler av piksler, så sakte bevegelser ikke går tapt

    static func screenIsInner(_ inner: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard inner != isOn else { return }
        isOn = inner
        restX = 0; restY = 0
    }

    /// Kalles fra berøringskøen. Gir det som skal sendes til PC-en.
    static func apply(_ dx: Int, _ dy: Int) -> (Int, Int) {
        lock.lock(); defer { lock.unlock() }
        guard isOn, dx != 0 || dy != 0 else { return (dx, dy) }
        let g = gain((Double(dx * dx + dy * dy)).squareRoot())
        let x = Double(dx) * g + restX, y = Double(dy) * g + restY
        let outX = min(max(x.rounded(.towardZero), -32000), 32000), outY = min(max(y.rounded(.towardZero), -32000), 32000)
        restX = x - x.rounded(.towardZero); restY = y - y.rounded(.towardZero)
        return (Int(outX), Int(outY))
    }

    private static func gain(_ size: Double) -> Double {
        guard size > curve[0].size else { return curve[0].gain }
        for i in 1..<curve.count where size <= curve[i].size {
            let a = curve[i - 1], b = curve[i]
            return a.gain + (b.gain - a.gain) * (size - a.size) / (b.size - a.size)
        }
        return curve[curve.count - 1].gain
    }
}

@objc class MoonbumZoom: NSObject {

    private static let zoomScale: CGFloat = 2.0
    private static let buttonSize: CGFloat = 48

    private static var button: UIView?
    private static var iconView: UIImageView?
    private static weak var streamView: StreamView?
    private static var isZoomed = false
    /// Det Tor sist valgte med knappen. Hver ny strøm starter innzoomet (Tor 17.12.2026),
    /// og valget huskes når han bytter app og kommer tilbake.
    private static var wantsZoom = MoonbumHome.startZoomed
    private static var reZoomPending = false
    /// Zoomen Moonbum sist satte på denne skjermen. VoidLinks profil lagrer også en zoom (hver gang du bytter app)
    /// og legger den inn igjen bak ryggen vår; da er det denne som gjelder (profileRestored).
    private static var lastScale: CGFloat?
    /// Når den ekte pekerposisjonen sist ble meldt (fra NativeTouchPointer).
    private static var lastPointerUpdate: CFTimeInterval = 0
    private static var lastPointer: CGPoint?
    /// Har den ekte pekeren blitt meldt i denne strømmen? Da følger bildet bare den, aldri fingerdraget.
    private static var hasRealPointer = false
    /// Der cursoren sist var (der du sist rørte), i streamView-koordinater uten zoom.
    private static var cursor: CGPoint?
    private static var lastFinger: CGPoint?
    /// Musepekeren på PC-en, regnet ut fra det museflaten i profilen har sendt (streamView uten zoom).
    private static var mousePoint: CGPoint?
    /// Hvor mye bildet glir per punkt du drar. Pekeren går 50 % raskere enn fingeren
    /// (MoonbumPointerVelocity), så bildet glir like mye raskere for å holde følge.
    private static let followFactor: CGFloat = 1.5
    // Midlertidig feilsøking (Tor 9.12.2026): viser om cursoren meldes inn og om bildet flyttes.
    private static var debugLabel: UILabel?
    private static var cursorCount = 0
    private static var panCount = 0
    private static var observer: MoonbumTouchObserver?

    // Løft (Tor 18.12.2026, skisse): knapp under zoom-knappen som legger bildet helt øverst,
    // så det svarte feltet under blir ledig styreflate («omvendt reachability»). Huskes.
    private static var liftButton: UIView?
    private static var liftIcon: UIImageView?
    private static var wantsLift: Bool {
        get { UserDefaults.standard.bool(forKey: "MoonbumLift") }
        set { UserDefaults.standard.set(newValue, forKey: "MoonbumLift") }
    }
    /// Svarte felt over og under det løftede bildet når det er zoomet. Slipper berøringene gjennom,
    /// så det svarte feltet er styreflate som resten (rettet 18.12.2026: med zoom som fylte hele
    /// høyden fantes det ikke noe svart felt, og Løft gjorde ingenting).
    private static var liftMaskTop: UIView?
    private static var liftMaskBottom: UIView?

    // Knipe-zoom (Tor 18.12.2026): finere zoom, dempet – mye knip gir bare litt zoom.
    private static let pinchDamping: CGFloat = 0.35
    private static let maxUserScale: CGFloat = 4.0
    /// Zoomen Tor sist knep seg til. Zoom-knappen går tilbake hit.
    private static var userScale: CGFloat?
    private static var pinch: UIPinchGestureRecognizer?
    private static var pinchStartScale: CGFloat = 1
    private static var pinchAnchor: CGPoint = .zero        // punkt i streamView under fingrene
    private static var pinchAnchorOnScreen: CGPoint = .zero // samme punkt i det synlige

    private static var scrollView: UIScrollView? {
        streamView?.superview as? UIScrollView
    }

    // MARK: - Knappen

    /// Legger knappen i strømvinduet (og holder den øverst). Kalles fra StreamFrameViewController ved hver layout.
    @objc static func attach(to view: UIView, streamView: StreamView?) {
        // Ny strøm: start alltid innzoomet.
        if let sv = streamView, sv !== self.streamView { wantsZoom = MoonbumHome.startZoomed; isZoomed = false; cursor = nil; lastPointer = nil; hasRealPointer = false; lastFinger = nil; mousePoint = nil; lastScale = nil
            DispatchQueue.main.async { profileRestored() } }
        self.streamView = streamView
        let screen = view.window?.screen.bounds ?? view.bounds
        MoonbumAcceleration.screenIsInner(screen.width > screen.height)
        let button = self.button ?? makeButton()
        if button.superview !== view {
            button.removeFromSuperview()
            view.addSubview(button)
        }
        view.bringSubviewToFront(button)
        let lift = liftButton ?? makeLiftButton()
        if lift.superview !== view { lift.removeFromSuperview(); view.addSubview(lift) }
        view.bringSubviewToFront(lift)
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
                    // Meldes den ekte pekeren, er den fasit – ikke fingerens plass.
                    if !MoonbumZoom.hasRealPointer, CACurrentMediaTime() - MoonbumZoom.lastPointerUpdate > 0.5 { MoonbumZoom.cursor = touch.location(in: sv) }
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
            let pin = pinch ?? {
                let p = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
                p.delegate = MoonbumGestureDelegate.shared
                pinch = p
                return p
            }()
            if pin.view !== window { pin.view?.removeGestureRecognizer(pin); window.addGestureRecognizer(pin) }
        }
        // Øverst til høyre (Tor 17.12.2026).
        let area = view.bounds.inset(by: view.safeAreaInsets)
        button.center = CGPoint(x: area.maxX - buttonSize / 2 - 10,
                                y: area.minY + buttonSize / 2 + 10)
        lift.center = CGPoint(x: button.center.x, y: button.frame.maxY + 8 + buttonSize / 2)
        label.frame = CGRect(x: button.frame.maxX - 220, y: lift.frame.maxY + 4, width: 220, height: 18)
        arrangeWidgets(in: view, area: area)
        resetOldLiftOffset()
        updateLiftMask()
        NativeTouchPointer.moonbumSetVideoRect(videoRect)
        // VoidLink setter bildet tilbake til 1× (appbytte, bretting, ny strøm). Har Tor valgt zoom, zoom inn igjen.
        if let scroll = scrollView, scroll.zoomScale < 1.01 {
            if wantsZoom { scheduleReZoom() } else if isZoomed { isZoomed = false; updateIcon() }
        }
        if wantsLift { scheduleSettle() }
    }

    // MARK: - Knappene fra profilen (Tor 17.12.2026)

    /// Høyreklikk («MouseR», M_RIGHT) står nede til høyre, og hjulet («Wheel») vises ikke.
    private static func arrangeWidgets(in view: UIView, area: CGRect) {
        for widget in widgets(in: view) {
            let cmd = widget.cmdString.uppercased()
            let label = widget.widgetLabel.lowercased()
            if cmd.contains("M_RIGHT") || label == "mouser" {
                let size = widget.bounds.size
                let center = CGPoint(x: area.maxX - size.width / 2 - 10, y: area.maxY - size.height / 2 - 10)
                if let parent = widget.superview {
                    widget.center = parent.convert(center, from: view)
                }
            } else if ["MOUSEWHEEL", "WHEEL", "DISCRETEWHEEL", "DSWHEEL"].contains(widget.touchPadString.uppercased())
                        || cmd == "MOUSEWHEEL" || cmd == "WHEEL" || label == "wheel" {
                widget.isHidden = true
            }
        }
    }

    private static func widgets(in view: UIView) -> [OnScreenWidgetView] {
        var found: [OnScreenWidgetView] = []
        for sub in view.subviews where !(sub is UIScrollView) {
            if let w = sub as? OnScreenWidgetView { found.append(w) } else { found += widgets(in: sub) }
        }
        return found
    }

    /// Zoomer inn etter at layouten er ferdig (ikke midt i den), når bildet har fått størrelse.
    private static func scheduleReZoom() {
        guard !reZoomPending else { return }
        reZoomPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            reZoomPending = false
            guard wantsZoom, let scroll = scrollView, scroll.zoomScale < 1.01,
                  videoRect.width > 1, videoRect.height > 1 else { return }
            setZoomed(true)
        }
    }

    /// VoidLink har nettopp lagt inn zoomen som er lagret i profilen (oppstart, appbytte, innstillinger lukket).
    /// Den trenger ikke være den Tor har valgt: med lagret 2× ble bildet stående innzoomet mens `isZoomed` var
    /// false, så bildet ikke fulgte pekeren, og «Start innzoomet» av ble ikke fulgt. Rett opp så snart den er på plass.
    @objc static func profileRestored() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let scroll = scrollView, videoRect.width > 1, videoRect.height > 1 else { return }
            if let p = pinch, p.state == .began || p.state == .changed { return }   // Tor kniper nå
            let scale = scroll.zoomScale
            if wantsZoom {
                if abs(scale - (lastScale ?? targetScale)) > 0.02 {
                    setZoomed(true, scale: lastScale)
                } else if !isZoomed {
                    isZoomed = true
                    updateIcon()
                    updateLiftMask()
                }
            } else if scale > 1.02 {
                setZoomed(false)
                return
            }
            settle()
        }
    }

    /// Byttet skjerm eller retning: zoomen fra forrige skjerm passer ikke (ytre skjerm fylles med mer enn 2×).
    @objc static func screenChanged() { lastScale = nil }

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

    private static func makeLiftButton() -> UIView {
        let size = buttonSize
        let lift = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        lift.layer.cornerRadius = 14
        lift.layer.borderWidth = 1
        lift.layer.zPosition = 1000
        lift.isExclusiveTouch = true
        lift.isAccessibilityElement = true
        lift.accessibilityTraits = .button
        let icon = UIImageView(frame: lift.bounds)
        icon.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        icon.contentMode = .center
        icon.image = UIImage(systemName: "arrow.up.to.line",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        lift.addSubview(icon)
        liftIcon = icon
        lift.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleLiftTap)))
        liftButton = lift
        updateLiftLook()
        return lift
    }

    private static func updateLiftLook() {
        let on = wantsLift
        liftButton?.backgroundColor = on ? UIColor.systemBlue.withAlphaComponent(0.85) : UIColor(white: 0.1, alpha: 0.45)
        liftButton?.layer.borderColor = (on ? UIColor.systemBlue : UIColor(white: 0.9, alpha: 0.25)).cgColor
        liftIcon?.tintColor = on ? .white : UIColor(white: 1.0, alpha: 0.85)
        liftButton?.accessibilityLabel = on ? "Bildet i midten" : "Løft bildet til toppen"
    }

    @objc private static func handleLiftTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        wantsLift.toggle()
        updateLiftLook()
        applyLift()
    }

    /// Legger bildet helt øverst (eller tilbake i midten) uten å endre zoomen, og ikke lenger opp enn toppen
    /// (Tor 21. og 23.12.2026). Virker også uten zoom: berøringer i det svarte feltet går til strømbildet
    /// (StreamContainerScrollView). Rettet 23.12.2026: Løft tvang zoomen til minst 2×, og gikk via
    /// setZoomScale(animated: true), som flyttet bildet på egen hånd – det stoppet et stykke fra toppen og skled sidelengs.
    private static func applyLift() {
        guard let scroll = scrollView, videoRect.width > 1, videoRect.height > 1 else { return }
        let scale = scroll.zoomScale
        if isZoomed { lastScale = scale }
        move(scale: scale, animated: true) {
            var offset = scroll.contentOffset
            if wantsLift, let sv = streamView {
                offset.y += max(0, sv.convert(videoRect, to: scroll).minY - offset.y)
            }
            return clampedToVideo(offset)
        }
        updateLiftMask()
    }

    /// Setter zoom og plass. Animasjonen er vår egen: UIScrollViews egen zoom-animasjon overstyrer plassen vi setter.
    /// `offset` regnes ut etter at zoomen er satt.
    private static func move(scale: CGFloat, animated: Bool, offset: @escaping () -> CGPoint) {
        guard let scroll = scrollView, let vc = StreamFrameViewController.sharedInstance() else { return }
        let apply = {
            vc.moonbumRestoreMagnifier(offset: scroll.contentOffset, scale: scale, animated: false)
            vc.moonbumRestoreMagnifier(offset: offset(), scale: scale, animated: false)
        }
        guard animated else { apply(); return }
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                       animations: apply) { _ in
            settle()
            if let sv = streamView, let scroll = scrollView {
                let top = sv.convert(videoRect, to: scroll).minY - scroll.contentOffset.y
                updateDebug(String(format: "topp%.0f z%.2f", top, scroll.zoomScale))
            }
        }
    }

    /// Retter plassen hvis noe annet har flyttet bildet (layout, profil, appbytte): helt øverst med Løft, ellers midt på.
    private static func settle() {
        guard let scroll = scrollView, videoRect.width > 1, videoRect.height > 1 else { return }
        if let p = pinch, p.state == .began || p.state == .changed { return }
        let now = scroll.contentOffset, right = clampedToVideo(now)
        guard abs(now.x - right.x) > 0.5 || abs(now.y - right.y) > 0.5 else { return }
        StreamFrameViewController.sharedInstance()?.moonbumRestoreMagnifier(offset: right, scale: scroll.zoomScale, animated: false)
        updateLiftMask()
    }

    private static var settlePending = false
    private static func scheduleSettle() {
        guard !settlePending else { return }
        settlePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            settlePending = false
            if wantsLift { settle() }
        }
    }

    /// 0.1.17 brukte VoidLinks «stående posisjon» 100 % for Løft, og den ble lagret. Sett den tilbake én gang.
    private static func resetOldLiftOffset() {
        let key = "MoonbumLiftOffsetReset"
        guard !UserDefaults.standard.bool(forKey: key),
              let vc = StreamFrameViewController.sharedInstance() else { return }
        UserDefaults.standard.set(true, forKey: key)
        vc.updatePortraitStreamOffset(percent: 0)
    }

    /// Det synlige feltet med Løft på: helt øverst, like høyt som bildet er på skjermen, så hele bildet vises
    /// og bare flyttes opp. Fyller det zoomede bildet hele høyden, er feltet like høyt som bildet uten zoom.
    /// Uten Løft: hele skjermen.
    private static var viewport: CGRect { viewport(lifted: wantsLift) }

    private static func viewport(lifted: Bool) -> CGRect {
        guard let scroll = scrollView else { return .zero }
        let full = CGRect(origin: .zero, size: scroll.bounds.size)
        guard lifted else { return full }
        let zoomedH = videoRect.height * scroll.zoomScale
        let h = zoomedH < full.height - 1 ? zoomedH : videoRect.height
        guard h > 1, full.height - h > 1 else { return full }
        return CGRect(x: 0, y: 0, width: full.width, height: h)
    }

    /// Legger de svarte feltene over og under det løftede bildet (eller fjerner dem).
    private static func updateLiftMask() {
        guard let scroll = scrollView, let parent = scroll.superview else {
            liftMaskTop?.isHidden = true; liftMaskBottom?.isHidden = true; return
        }
        func mask(_ existing: UIView?) -> UIView {
            let m = existing ?? UIView()
            m.backgroundColor = .black
            m.isUserInteractionEnabled = false
            if m.superview !== parent { m.removeFromSuperview(); parent.insertSubview(m, aboveSubview: scroll) }
            return m
        }
        let top = mask(liftMaskTop), bottom = mask(liftMaskBottom)
        liftMaskTop = top; liftMaskBottom = bottom
        let vp = viewport
        let frame = scroll.frame
        let on = vp.height < frame.height - 1
        top.isHidden = !on || vp.minY < 0.5
        bottom.isHidden = !on
        if on {
            top.frame = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: vp.minY)
            bottom.frame = CGRect(x: frame.minX, y: frame.minY + vp.maxY, width: frame.width, height: frame.height - vp.maxY)
        }
    }

    // MARK: - Knipe-zoom

    @objc private static func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard let sv = streamView, let scroll = scrollView, let vc = StreamFrameViewController.sharedInstance() else { return }
        switch g.state {
        case .began:
            pinchStartScale = max(scroll.zoomScale, 1)
            pinchAnchor = g.location(in: sv)
            let inScroll = g.location(in: scroll)
            pinchAnchorOnScreen = CGPoint(x: inScroll.x - scroll.contentOffset.x, y: inScroll.y - scroll.contentOffset.y)
        case .changed:
            var scale = pinchStartScale * pow(max(g.scale, 0.01), pinchDamping)
            scale = min(max(scale, 1), maxUserScale)
            vc.moonbumRestoreMagnifier(offset: scroll.contentOffset, scale: scale, animated: false)
            let p = sv.convert(pinchAnchor, to: scroll)
            let wanted = CGPoint(x: p.x - pinchAnchorOnScreen.x, y: p.y - pinchAnchorOnScreen.y)
            vc.moonbumRestoreMagnifier(offset: clampedToVideo(wanted), scale: scale, animated: false)
            let zoomed = scroll.zoomScale > 1.02
            if zoomed != isZoomed { isZoomed = zoomed; updateIcon() }
            wantsZoom = zoomed
            updateLiftMask()
        case .ended, .cancelled, .failed:
            if scroll.zoomScale < 1.05 {
                // Knepet helt ut. Husk zoomen fra før – ellers ble «siste knip» 1,03×, og zoom-knappen
                // (og neste strøm) zoomet inn uten at det syntes.
                wantsZoom = false
                setZoomed(false)
            } else {
                userScale = scroll.zoomScale
                lastScale = scroll.zoomScale
            }
            updateLiftMask()
        default:
            break
        }
    }

    @objc private static func handleTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        wantsZoom = !isZoomed
        setZoomed(wantsZoom)
    }

    private static func updateIcon() {
        let name = isZoomed ? "minus.magnifyingglass" : "plus.magnifyingglass"
        iconView?.image = UIImage(systemName: name,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular))
        button?.accessibilityLabel = isZoomed ? "Zoom ut" : "Zoom inn"
    }

    // MARK: - Zoom

    /// 2×, men på stående skjerm (ytre skjerm) så mye at bildet fyller hele høyden – ingen svarte felt.
    private static var targetScale: CGFloat {
        guard let scroll = scrollView else { return zoomScale }
        if let user = userScale { return user }
        let video = videoRect
        guard video.width > 1, video.height > 1 else { return zoomScale }
        // Med Løft fyller zoomen det løftede feltet, ikke hele høyden.
        let height = wantsLift ? min(scroll.bounds.height, video.height) : scroll.bounds.height
        let fill = max(height / video.height, scroll.bounds.width / video.width)
        return min(max(zoomScale, fill), 10)
    }

    private static func setZoomed(_ zoomed: Bool, scale: CGFloat? = nil) {
        isZoomed = zoomed
        updateIcon()
        guard let streamView = streamView, let scroll = scrollView else { return }
        if zoomed {
            let zoomScale = scale ?? targetScale
            lastScale = zoomScale
            let anchor = cursor ?? CGPoint(x: videoRect.midX, y: videoRect.midY)
            // Gå via VoidLinks egen forstørrelse, ellers setter VoidLink zoomen tilbake til 1× ved neste layout.
            let vc = StreamFrameViewController.sharedInstance()
            vc?.moonbumRestoreMagnifier(offset: scroll.contentOffset, scale: zoomScale, animated: false)
            // Midt på det du sist rørte, men aldri utenfor bildet.
            let target = streamView.convert(anchor, to: scroll)
            let vp = viewport
            let wanted = CGPoint(x: target.x - vp.midX,
                                 y: target.y - vp.midY)
            vc?.moonbumRestoreMagnifier(offset: clampedToVideo(wanted), scale: zoomScale, animated: false)
            updateLiftMask()
        } else {
            move(scale: 1.0, animated: true) {
                clampedToVideo(wantsLift ? .zero : StreamFrameViewController.sharedInstance()?.restingStreamViewOffset() ?? .zero)
            }
            updateLiftMask()
        }
    }

    // MARK: - Følg cursoren

    /// Fingeren er dratt (dx, dy) skjermpunkter: flytt bildet like mye i samme retning.
    static func dragged(dx: CGFloat, dy: CGFloat) {
        // Meldes den ekte pekerposisjonen, følger bildet den (cursorMoved) – da brukes ikke fingerdraget.
        // Det første draget kommer før pekeren er meldt, så sjekk hele strømmen, ikke bare siste halvsekund.
        if hasRealPointer || CACurrentMediaTime() - lastPointerUpdate < 0.5 { return }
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

    /// Kalles fra NativeTouchPointer (på hovedtråden) hver gang pekeren flyttes. `from`/`point` er pekerens
    /// forrige og nye plass i streamView (det PC-en får), for samme finger. Bildet flyttes like langt som
    /// pekeren, så den står stille på skjermen og bildet følger med en gang. Til slutt sjekkes det mot det
    /// som faktisk vises nå at pekeren er godt innenfor (Tor 17.12, rettet 18.12.2026: kom fra bakgrunnskø
    /// og regnet hopp mellom to fingertrykk som flytting, så pekeren kunne havne utenfor).
    @objc static func cursorMoved(from: CGPoint, to point: CGPoint) {
        lastPointer = point
        cursor = point
        mousePoint = point
        lastPointerUpdate = CACurrentMediaTime()
        hasRealPointer = true
        cursorCount += 1
        guard isZoomed, let streamView = streamView, let scroll = scrollView,
              scroll.zoomScale > 1.01 else {
            updateDebug()
            return
        }
        let target = streamView.convert(point, to: scroll)
        let before = streamView.convert(from, to: scroll)
        var offset = scroll.contentOffset
        offset.x += target.x - before.x
        offset.y += target.y - before.y
        offset = keepingVisible(target, offset: offset)
        let clamped = clampedToVideo(offset)
        if abs(clamped.x - scroll.contentOffset.x) > 0.5 || abs(clamped.y - scroll.contentOffset.y) > 0.5 {
            StreamFrameViewController.sharedInstance()?.moonbumRestoreMagnifier(offset: clamped, scale: scroll.zoomScale, animated: false)
            panCount += 1
        }
        updateDebug(String(format: "x%.0f o%.0f", point.x, scroll.contentOffset.x))
    }

    /// Museflaten («MOUSEPAD», dekker nesten hele skjermen i standardprofilen) har sendt (dx, dy) musepunkter til PC-en.
    /// Den går utenom NativeTouchPointer, så bildet fulgte før bare fingeren med fast faktor 1,5. PC-en flytter pekeren
    /// 1,7 × følsomheten (2,15) = 3,7 piksler per punkt, så bildet kom etter selv uten akselerasjon i Windows (22.12.2026).
    /// Nå flyttes bildet nøyaktig så langt som det som ble sendt. Da må ett musepunkt være én piksel på PC-en:
    /// akselerasjonen av (visning/musaks) og pekerfarten i Windows på midten.
    static func mouseSent(dx: Int, dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        DispatchQueue.main.async {
            guard let vc = StreamFrameViewController.sharedInstance(), let streamView = streamView else { return }
            let video = videoRect
            let width = vc.moonbumStreamWidth()
            guard video.width > 1, video.height > 1, width > 1 else { return }
            guard let from = mousePoint else {
                placeMouse(in: video, streamView: streamView)
                return
            }
            let pointsPerPixel = video.width / width
            // PC-en stopper pekeren ved skjermkanten. Slik retter også en feil seg når du drar den helt ut.
            let to = CGPoint(x: min(max(from.x + CGFloat(dx) * pointsPerPixel, video.minX), video.maxX),
                             y: min(max(from.y + CGFloat(dy) * pointsPerPixel, video.minY), video.maxY))
            cursorMoved(from: from, to: to)
        }
    }

    /// Relative flytt sier ikke hvor pekeren er. Første gang i hver strøm settes den midt i det du ser,
    /// ellers kunne den ligge utenfor det innzoomede bildet fra start.
    private static func placeMouse(in video: CGRect, streamView: StreamView) {
        var point = CGPoint(x: video.midX, y: video.midY)
        if isZoomed, let scroll = scrollView {
            let vp = viewport.offsetBy(dx: scroll.contentOffset.x, dy: scroll.contentOffset.y)
            let mid = scroll.convert(CGPoint(x: vp.midX, y: vp.midY), to: streamView)
            point = CGPoint(x: min(max(mid.x, video.minX), video.maxX), y: min(max(mid.y, video.minY), video.maxY))
        }
        let size: CGFloat = 10000
        LiSendMousePositionEvent(Int16((point.x - video.minX) / video.width * size),
                                 Int16((point.y - video.minY) / video.height * size), Int16(size), Int16(size))
        cursorMoved(from: point, to: point)
    }

    /// Pekeren skal aldri havne utenfor: hold den minst 12 % fra kanten av det synlige.
    private static func keepingVisible(_ target: CGPoint, offset: CGPoint) -> CGPoint {
        var offset = offset
        let vp = self.viewport
        let viewport = vp.offsetBy(dx: offset.x, dy: offset.y)
        let keep = viewport.insetBy(dx: viewport.width * 0.12, dy: viewport.height * 0.12)
        offset.x += target.x - min(max(target.x, keep.minX), keep.maxX)
        offset.y += target.y - min(max(target.y, keep.minY), keep.maxY)
        return offset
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
        let vp = viewport
        // Det synlige feltet (vp) skal ligge innenfor bildet: offset + vp.min ≥ bildets kant.
        func axis(_ value: CGFloat, _ minEdge: CGFloat, _ maxEdge: CGFloat, _ start: CGFloat, _ length: CGFloat, top: Bool) -> CGFloat {
            let low = minEdge - start, high = maxEdge - start - length
            if high < low { return top ? low : (low + high) / 2 }   // Løft: bildet helt øverst
            return min(max(value, low), high)
        }
        return CGPoint(x: axis(offset.x, video.minX, video.maxX, vp.minX, vp.width, top: false),
                       y: axis(offset.y, video.minY, video.maxY, vp.minY, vp.height, top: wantsLift))
    }
}
