//
//  MoonbumZoom.swift
//  VoidLink (Moonbum – Tors utgave)
//
//  Zoom-knapp for Native Touch, som i Moonlight: trykk på knappen for å zoome inn (2×).
//  Mens du er innzoomet, glir bildet etter cursoren (der du sist rørte skjermen),
//  så det du jobber med alltid er synlig. Trykk igjen for å zoome ut.
//  Holdt i egen fil så oppdateringer fra VoidLink går greit inn.
//

import UIKit

@objc class MoonbumZoom: NSObject {

    private static let zoomScale: CGFloat = 2.0
    private static let buttonSize: CGFloat = 48

    private static var button: UIView?
    private static var iconView: UIImageView?
    private static weak var streamView: StreamView?
    private static var isZoomed = false
    /// Der cursoren sist var (der du sist rørte), i streamView-koordinater uten zoom.
    private static var cursor: CGPoint?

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
        // Høyre kant, et stykke over hjørnet nede til høyre (der er det plass til høyreklikk-widgeten).
        let area = view.bounds.inset(by: view.safeAreaInsets)
        button.center = CGPoint(x: area.maxX - buttonSize / 2 - 10,
                                y: area.maxY - buttonSize * 1.5 - 24)
        // Bildet kan ha blitt satt tilbake til 1× (f.eks. ved bretting); hold knappen i takt.
        if isZoomed, let scroll = scrollView, scroll.zoomScale < 1.01 { setZoomed(false) }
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
            scroll.zoomScale = zoomScale
            // Midt på det du sist rørte, men aldri utenfor bildet.
            let target = streamView.convert(anchor, to: scroll)
            let wanted = CGPoint(x: target.x - scroll.bounds.width / 2,
                                 y: target.y - scroll.bounds.height / 2)
            scroll.contentOffset = clampedToVideo(wanted)
        } else {
            let rest = StreamFrameViewController.sharedInstance()?.restingStreamViewOffset() ?? .zero
            UIView.animate(withDuration: 0.2) {
                scroll.zoomScale = 1.0
                scroll.contentOffset = rest
            }
            _ = streamView
        }
    }

    // MARK: - Følg cursoren

    /// Kalles fra Native Touch når du rører skjermen. `point` er i streamView-koordinater.
    @objc static func cursorMoved(to point: CGPoint) {
        cursor = point
        guard isZoomed, let streamView = streamView, let scroll = scrollView,
              scroll.zoomScale > 1.01 else { return }
        // Bildet flyttes først når cursoren kommer nær kanten av det synlige, og bare akkurat nok.
        let viewport = scroll.bounds
        let follow = viewport.insetBy(dx: viewport.width * 0.2, dy: viewport.height * 0.2)
        let target = streamView.convert(point, to: scroll)
        var offset = scroll.contentOffset
        offset.x += target.x - min(max(target.x, follow.minX), follow.maxX)
        offset.y += target.y - min(max(target.y, follow.minY), follow.maxY)
        let clamped = clampedToVideo(offset)
        if abs(clamped.x - scroll.contentOffset.x) > 0.5 || abs(clamped.y - scroll.contentOffset.y) > 0.5 {
            scroll.contentOffset = clamped
        }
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
