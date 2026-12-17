import AppKit
import Foundation
import Network
import ServiceManagement
import UserNotifications

@MainActor
final class AppModel: ObservableObject {
    @Published var volumes: [VolumeInfo] = []
    @Published var current: IPSnapshot?
    /// Every distinct exit IP seen, newest first (a new row only when the IP changes).
    @Published var history: [IPSnapshot] = []
    @Published var lastChecked: Date?
    @Published var offline = false
    @Published var checking = false
    /// Set when the IP changes; cleared when the user acknowledges it.
    @Published var pendingChange: (from: IPSnapshot, to: IPSnapshot)?
    @Published var expanded: Bool {
        didSet { UserDefaults.standard.set(expanded, forKey: "expanded") }
    }
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    static let ipInterval: Duration = .seconds(15)
    static let storageInterval: Duration = .seconds(20)
    private static let maxHistory = 200

    private let pathMonitor = NWPathMonitor()
    private let historyURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PulseBar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ip-history.json")
    }()

    /// `PULSEBAR_DEMO=1`: sample IPs (documentation addresses), no polling, nothing saved.
    /// Used for README screenshots.
    static let demo = ProcessInfo.processInfo.environment["PULSEBAR_DEMO"] == "1"

    init() {
        expanded = UserDefaults.standard.object(forKey: "expanded") as? Bool ?? true
        if Self.demo {
            loadDemo()
            volumes = StorageReader.read()
            return
        }
        loadHistory()
        current = history.first   // last known; the first check confirms or flags a change
        volumes = StorageReader.read()
    }

    var rootVolume: VolumeInfo? { volumes.first(where: \.isRoot) ?? volumes.first }
    var changeCount: Int { max(history.count - 1, 0) }

    private func loadDemo() {
        let now = Date()
        func snap(_ minutesAgo: Double, _ ip: String, _ cc: String, _ city: String, _ isp: String) -> IPSnapshot {
            IPSnapshot(time: now.addingTimeInterval(-minutesAgo * 60), ip: ip, countryCode: cc, city: city, isp: isp)
        }
        history = [
            snap(2, "203.0.113.42", "JP", "Tokyo", "Example Transit KK"),
            snap(95, "198.51.100.7", "SG", "Singapore", "Example Cloud Pte"),
            snap(60 * 26, "192.0.2.18", "US", "Los Angeles", "Example Networks Inc"),
            snap(60 * 50, "203.0.113.200", "HK", "Hong Kong", "Example HK Ltd"),
        ]
        current = history[0]
        pendingChange = (history[1], history[0])
        lastChecked = now
    }

    func start() {
        observeVolumes()
        if Self.demo {
            Task { [weak self] in
                while let self {
                    self.volumes = StorageReader.read()
                    try? await Task.sleep(for: Self.storageInterval)
                }
            }
            return
        }
        requestNotificationPermission()
        // Meant to stay resident: turn on launch-at-login the first time only,
        // so switching it off in the menu sticks.
        if !UserDefaults.standard.bool(forKey: "loginItemConfigured") {
            UserDefaults.standard.set(true, forKey: "loginItemConfigured")
            if SMAppService.mainApp.status != .enabled { toggleLaunchAtLogin() }
        }
        Task { [weak self] in
            while let self {
                await self.refreshIP()
                try? await Task.sleep(for: Self.ipInterval)
            }
        }
        Task { [weak self] in
            while let self {
                self.volumes = StorageReader.read()
                try? await Task.sleep(for: Self.storageInterval)
            }
        }
        // Network switched (Wi-Fi, VPN up/down, proxy TUN): check right away.
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                await self?.refreshIP()
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "pulsebar.path"))
    }

    /// Disk plugged in, ejected or renamed: update right away instead of at the next poll.
    private func observeVolumes() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshStorage() }
            }
        }
    }

    func refreshStorage() { volumes = StorageReader.read() }

    func refreshIP() async {
        if checking || Self.demo { return }
        checking = true
        defer { checking = false }
        guard let now = try? await IPService.current() else {
            offline = true
            lastChecked = Date()
            return
        }
        offline = false
        lastChecked = Date()
        if let cur = current, cur.ip == now.ip { return }

        var snap = IPSnapshot(time: Date(), ip: now.ip, countryCode: now.countryCode)
        let d = await IPService.details(for: now.ip)
        snap.city = d.city
        snap.region = d.region
        snap.isp = d.isp

        let previous = current
        current = snap
        history.insert(snap, at: 0)
        if history.count > Self.maxHistory { history.removeLast(history.count - Self.maxHistory) }
        saveHistory()
        if let previous {
            pendingChange = (previous, snap)
            notify(from: previous, to: snap)
        }
    }

    func acknowledgeChange() { pendingChange = nil }

    func clearHistory() {
        history = current.map { [$0] } ?? []
        pendingChange = nil
        saveHistory()
    }

    func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("PulseBar: launch at login: \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: persistence

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        history = (try? dec.decode([IPSnapshot].self, from: data)) ?? []
    }

    private func saveHistory() {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted]
        try? enc.encode(history).write(to: historyURL, options: .atomic)
    }

    // MARK: notifications

    private func requestNotificationPermission() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(from old: IPSnapshot, to new: IPSnapshot) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let c = UNMutableNotificationContent()
        c.title = "出口 IP 已变化"
        c.body = "\(old.flag) \(old.ip) → \(new.flag) \(new.ip)（\(new.place)）"
        c.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
