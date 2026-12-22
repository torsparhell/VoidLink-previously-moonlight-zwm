//
//  MoonbumHome.swift
//  VoidLink (Moonbum – Tors utgave)
//
//  Startskjermen i Moonbum (Tor 17.12.2026, skisse 3): PC-meny øverst, bare innstillingene Tor bruker,
//  og en stor Start-knapp nederst der tommelen er. Erstatter VoidLinks store maskinkort på iPhone.
//  Innstillingene her overstyrer VoidLinks egne når strømmen starter (MainFrameViewController reloadStreamConfig).
//  Holdt i egen fil så oppdateringer fra VoidLink går greit inn.
//

import SwiftUI
import UIKit
import Network

@objc class MoonbumHome: NSObject {

    // MARK: - Innstillinger (UserDefaults)

    enum Key {
        static let resolution = "MoonbumOpplosning"      // 0 skjerm, 1 16:10, 2 16:9, 3 stående
        static let fps = "MoonbumFPS"
        static let wifiKbps = "MoonbumWifiKbps"
        static let mobileKbps = "MoonbumMobilKbps"
        static let lowerBitrate = "MoonbumSenkBitrate"
        static let startZoomed = "MoonbumStartInnzoomet"
        static let hiddenHosts = "MoonbumSkjulteMaskiner"
        static let selectedHost = "MoonbumValgtMaskin"
    }

    private static var defaults: UserDefaults { .standard }

    private static func int(_ key: String, _ fallback: Int) -> Int {
        defaults.object(forKey: key) == nil ? fallback : defaults.integer(forKey: key)
    }
    private static func bool(_ key: String, _ fallback: Bool) -> Bool {
        defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
    }

    @objc static var frameRate: Int32 { Int32(int(Key.fps, 30)) }
    @objc static var lowersBitrate: Bool { bool(Key.lowerBitrate, true) }
    @objc static var startZoomed: Bool { bool(Key.startZoomed, true) }

    /// Bitraten for nettet telefonen er på nå: eget tak for wifi og for mobildata.
    @objc static var bitrateKbps: Int32 {
        Int32(onMobileData ? int(Key.mobileKbps, 3000) : int(Key.wifiKbps, 20000))
    }

    /// Oppløsningen som skal brukes. `width`/`height` er det VoidLink har regnet ut (lik skjermen, liggende).
    @objc static func resolution(width: Int32, height: Int32) -> CGSize {
        switch int(Key.resolution, 0) {
        case 1: return CGSize(width: 1920, height: 1200)
        case 2: return CGSize(width: 1920, height: 1080)
        case 3: return CGSize(width: CGFloat(min(width, height)), height: CGFloat(max(width, height)))
        default: return CGSize(width: CGFloat(width), height: CGFloat(height))
        }
    }

    // MARK: - Nett (wifi eller mobildata)

    private static let monitor: NWPathMonitor = {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            let mobile = path.usesInterfaceType(.cellular) && !path.usesInterfaceType(.wifi) && !path.usesInterfaceType(.wiredEthernet)
            DispatchQueue.main.async {
                onMobileData = mobile
                NotificationCenter.default.post(name: networkChanged, object: nil)
            }
        }
        m.start(queue: DispatchQueue(label: "no.sparhell.moonbum.nett"))
        return m
    }()
    static let networkChanged = Notification.Name("MoonbumNettEndret")
    private(set) static var onMobileData = false

    @objc static func startNetworkMonitor() { _ = monitor }

    // MARK: - Skjermen

    @objc static func makeViewController(hosts: @escaping () -> [Any],
                                         start: @escaping (TemporaryHost) -> Void,
                                         wake: @escaping (TemporaryHost) -> Void,
                                         pair: @escaping (TemporaryHost) -> Void) -> UIViewController {
        startNetworkMonitor()
        let model = MoonbumHomeModel(hosts: { hosts().compactMap { $0 as? TemporaryHost } },
                                     start: start, wake: wake, pair: pair)
        current = model
        let vc = UIHostingController(rootView: MoonbumHomeView(model: model))
        vc.view.backgroundColor = .clear
        return vc
    }

    private static weak var current: MoonbumHomeModel?

    /// Maskinen som er valgt i menyen øverst (for Programmer i prikk-menyen).
    @objc static var selectedHost: TemporaryHost? { current?.selected }

    /// Prikk-menyen øverst til høyre: Programmer, Legg til maskin, USB og Hjelp.
    @objc static func moreMenu(apps: @escaping (TemporaryHost) -> Void,
                               addHost: @escaping () -> Void,
                               usb: @escaping () -> Void,
                               help: @escaping () -> Void) -> UIMenu {
        let deferred = UIDeferredMenuElement.uncached { done in
            var items: [UIMenuElement] = []
            if let host = selectedHost, host.state == .online, host.pairState == .paired {
                items.append(UIAction(title: "Programmer på \(host.name ?? "PC-en")", image: UIImage(systemName: "square.grid.2x2")) { _ in apps(host) })
            }
            items.append(UIAction(title: "Legg til maskin", image: UIImage(systemName: "plus.circle")) { _ in addHost() })
            items.append(UIAction(title: "USB-tilkobling", image: UIImage(systemName: "cable.connector")) { _ in usb() })
            items.append(UIAction(title: "Hjelp", image: UIImage(systemName: "questionmark.circle")) { _ in help() })
            done(items)
        }
        return UIMenu(children: [deferred])
    }
}

// MARK: - Modell

final class MoonbumHomeModel: ObservableObject {
    @Published var hosts: [TemporaryHost] = []
    @Published var tick = 0
    @Published var resolution: Int { didSet { save(MoonbumHome.Key.resolution, resolution) } }
    @Published var fps: Int { didSet { save(MoonbumHome.Key.fps, fps) } }
    @Published var wifiKbps: Int { didSet { save(MoonbumHome.Key.wifiKbps, wifiKbps) } }
    @Published var mobileKbps: Int { didSet { save(MoonbumHome.Key.mobileKbps, mobileKbps) } }
    @Published var lowerBitrate: Bool { didSet { UserDefaults.standard.set(lowerBitrate, forKey: MoonbumHome.Key.lowerBitrate) } }
    @Published var startZoomed: Bool { didSet { UserDefaults.standard.set(startZoomed, forKey: MoonbumHome.Key.startZoomed) } }
    @Published var hidden: [String] { didSet { UserDefaults.standard.set(hidden, forKey: MoonbumHome.Key.hiddenHosts) } }
    @Published var selectedUUID: String? { didSet { UserDefaults.standard.set(selectedUUID, forKey: MoonbumHome.Key.selectedHost) } }
    @Published var onMobile = MoonbumHome.onMobileData

    let hostsProvider: () -> [TemporaryHost]
    let start: (TemporaryHost) -> Void
    let wake: (TemporaryHost) -> Void
    let pair: (TemporaryHost) -> Void
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    init(hosts: @escaping () -> [TemporaryHost], start: @escaping (TemporaryHost) -> Void,
         wake: @escaping (TemporaryHost) -> Void, pair: @escaping (TemporaryHost) -> Void) {
        let d = UserDefaults.standard
        func int(_ k: String, _ f: Int) -> Int { d.object(forKey: k) == nil ? f : d.integer(forKey: k) }
        func bool(_ k: String, _ f: Bool) -> Bool { d.object(forKey: k) == nil ? f : d.bool(forKey: k) }
        resolution = int(MoonbumHome.Key.resolution, 0)
        fps = int(MoonbumHome.Key.fps, 30)
        wifiKbps = int(MoonbumHome.Key.wifiKbps, 20000)
        mobileKbps = int(MoonbumHome.Key.mobileKbps, 3000)
        lowerBitrate = bool(MoonbumHome.Key.lowerBitrate, true)
        startZoomed = bool(MoonbumHome.Key.startZoomed, true)
        // Tor (17.12.2026): Laptop skal ikke vises. Kan vises igjen fra PC-menyen.
        hidden = d.stringArray(forKey: MoonbumHome.Key.hiddenHosts) ?? ["Laptop"]
        selectedUUID = d.string(forKey: MoonbumHome.Key.selectedHost)
        hostsProvider = hosts
        self.start = start
        self.wake = wake
        self.pair = pair
        refresh()
        // Maskinlista og nettstatus endres i bakgrunnen; hent på nytt jevnlig.
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
        observer = NotificationCenter.default.addObserver(forName: MoonbumHome.networkChanged, object: nil, queue: .main) { [weak self] _ in
            self?.onMobile = MoonbumHome.onMobileData
        }
    }

    deinit {
        timer?.invalidate()
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func save(_ key: String, _ value: Int) { UserDefaults.standard.set(value, forKey: key) }

    private var lastSignature: [String]?

    func refresh() {
        // Tilstanden (online/offline) ligger i vertsobjektene og endres uten at lista endres. Tegn bare på nytt når
        // noe er endret – timeren går også mens strømmen går, og en åpen meny skal ikke bygges om hvert 1,5. sekund.
        let new = hostsProvider()
        let signature = new.map { "\($0.uuid ?? "")|\($0.name ?? "")|\($0.state.rawValue)|\($0.pairState.rawValue)" }
        guard signature != lastSignature || !new.elementsEqual(hosts, by: { $0 === $1 }) else { return }
        lastSignature = signature
        hosts = new
        tick &+= 1
    }

    var visibleHosts: [TemporaryHost] { hosts.filter { !hidden.contains($0.name ?? "") } }
    var hiddenHosts: [TemporaryHost] { hosts.filter { hidden.contains($0.name ?? "") } }

    var selected: TemporaryHost? {
        let visible = visibleHosts
        if let uuid = selectedUUID, let host = visible.first(where: { $0.uuid == uuid }) { return host }
        return visible.first(where: { $0.state == .online && $0.pairState == .paired })
            ?? visible.first(where: { $0.state == .online }) ?? visible.first
    }

    func hide(_ host: TemporaryHost) {
        let name: String = host.name
        guard !name.isEmpty, !hidden.contains(name) else { return }
        hidden.append(name)
        if selectedUUID == host.uuid { selectedUUID = nil }
    }

    func unhide(_ host: TemporaryHost) {
        hidden.removeAll { $0 == host.name }
    }
}

// MARK: - Visning

struct MoonbumHomeView: View {
    @ObservedObject var model: MoonbumHomeModel

    private static let bitrates: [Int] = [500, 1000, 2000, 3000, 5000, 10000, 20000, 40000]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hostMenu
                    .padding(.horizontal, 4)
                    .padding(.bottom, 6)

                header("Oppløsning")
                Picker("Oppløsning", selection: $model.resolution) {
                    Text("Skjerm").tag(0)
                    Text("16:10").tag(1)
                    Text("16:9").tag(2)
                    Text("Stående").tag(3)
                }
                .pickerStyle(.segmented)
                Text(resolutionNote)
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)

                header("Bilde")
                card {
                    menuRow(title: Text("Bildefrekvens"), value: "\(model.fps) fps") {
                        ForEach([30, 60, 120], id: \.self) { f in
                            Button { model.fps = f } label: { check("\(f) fps", model.fps == f) }
                        }
                    }
                    divider
                    menuRow(title: netTitle("Wifi", "wifi", now: !model.onMobile), value: mbit(model.wifiKbps)) {
                        ForEach(Self.bitrates, id: \.self) { k in
                            Button { model.wifiKbps = k } label: { check(mbit(k), model.wifiKbps == k) }
                        }
                    }
                    divider
                    menuRow(title: netTitle("Mobildata", "antenna.radiowaves.left.and.right", now: model.onMobile), value: mbit(model.mobileKbps)) {
                        ForEach(Self.bitrates, id: \.self) { k in
                            Button { model.mobileKbps = k } label: { check(mbit(k), model.mobileKbps == k) }
                        }
                    }
                    divider
                    Toggle("Senk ved dårlig nett", isOn: $model.lowerBitrate)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                }

                header("Zoom og peker")
                card {
                    Toggle("Start innzoomet", isOn: $model.startZoomed)
                        .padding(.horizontal, 14).frame(minHeight: 44)
                    divider
                    HStack {
                        Text("Pekerfart")
                        Spacer()
                        Text("150 %").foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 14).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) { startButton }
    }

    // MARK: PC-menyen øverst

    private var hostMenu: some View {
        let _ = model.tick
        let host = model.selected
        return Menu {
            ForEach(model.visibleHosts, id: \.uuid) { h in
                Button { model.selectedUUID = h.uuid } label: { check(h.name ?? "PC", h.uuid == host?.uuid) }
            }
            if model.visibleHosts.count > 1 || !model.hiddenHosts.isEmpty {
                Divider()
            }
            if model.visibleHosts.count > 1 {
                Menu("Skjul fra lista") {
                    ForEach(model.visibleHosts, id: \.uuid) { h in
                        Button(h.name ?? "PC") { model.hide(h) }
                    }
                }
            }
            if !model.hiddenHosts.isEmpty {
                Menu("Vis skjult maskin") {
                    ForEach(model.hiddenHosts, id: \.uuid) { h in
                        Button(h.name ?? "PC") { model.unhide(h) }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "desktopcomputer")
                Text(host?.name ?? "Leter etter PC-er").foregroundColor(.primary)
                if let host = host {
                    Text(statusText(host)).foregroundColor(statusColor(host))
                }
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
            }
            .font(.subheadline)
            .padding(.vertical, 6)
        }
    }

    private func statusText(_ host: TemporaryHost) -> String {
        switch host.state {
        case .online: return host.pairState == .paired ? "· Online" : "· Ikke paret"
        case .offline: return "· Offline"
        default: return "· Leter"
        }
    }

    private func statusColor(_ host: TemporaryHost) -> Color {
        host.state == .online && host.pairState == .paired ? .green : .secondary
    }

    // MARK: Start nederst

    private var startButton: some View {
        let _ = model.tick
        let host = model.selected
        let (title, icon): (String, String) = {
            guard let host = host else { return ("Leter etter PC-er", "magnifyingglass") }
            let name = host.name ?? "PC-en"
            if host.state != .online { return ("Vekk \(name)", "power") }
            if host.pairState != .paired { return ("Koble til \(name)", "link") }
            return ("Start \(name)", "play.fill")
        }()
        return Button {
            guard let host = host else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            if host.state != .online { model.wake(host) }
            else if host.pairState != .paired { model.pair(host) }
            else { model.start(host) }
        } label: {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(Color.accentColor))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .padding(.top, 6)
    }

    // MARK: Byggeklosser

    private var resolutionNote: String {
        switch model.resolution {
        case 1: return "1920 × 1200"
        case 2: return "1920 × 1080"
        case 3: return "Stående, lik skjermen. PiP blir smalt."
        default: return "Lik skjermen, liggende"
        }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundColor(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 16)
            .padding(.bottom, 6)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(UIColor.secondarySystemGroupedBackground)))
    }

    private var divider: some View {
        Divider().padding(.leading, 14)
    }

    private func netTitle(_ name: String, _ icon: String, now: Bool) -> Text {
        var text = Text(Image(systemName: icon)).foregroundColor(.secondary) + Text(" \(name)")
        if now { text = text + Text("  nå").font(.caption).foregroundColor(.green) }
        return text
    }

    private func menuRow<Items: View>(title: Text, value: String, @ViewBuilder items: () -> Items) -> some View {
        Menu {
            items()
        } label: {
            HStack {
                title.foregroundColor(.primary)
                Spacer()
                Text(value)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private func check(_ title: String, _ on: Bool) -> some View {
        Group {
            if on { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func mbit(_ kbps: Int) -> String {
        if kbps % 1000 == 0 { return "\(kbps / 1000) Mbit/s" }
        return String(format: "%.1f Mbit/s", Double(kbps) / 1000).replacingOccurrences(of: ".", with: ",")
    }
}
