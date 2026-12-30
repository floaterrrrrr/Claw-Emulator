// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Foundation
import Network
import UIKit

@MainActor final class WiFiDropServer: ObservableObject {
    enum State: Equatable {
        case stopped
        case starting
        case running(URL)
        case noWiFi
        case localNetworkDenied
        case failed(String)
    }

    struct ActiveTransfer: Equatable {
        let fileName: String
        let receivedBytes: Int64
        let totalBytes: Int64
        let bytesPerSecond: Double
    }

    struct TransferFeedItem: Identifiable, Equatable {
        let id = UUID()
        let fileName: String
        let status: WiFiDropImportOutcome.Status
        let message: String
        let timestamp: Date
    }

    typealias ImportHandler = WiFiDropHTTPTransport.ImportHandler

    @Published private(set) var state: State = .stopped
    @Published private(set) var activeTransfer: ActiveTransfer?
    @Published private(set) var feed: [TransferFeedItem] = []

    private let monitorQueue = DispatchQueue(label: "claw.wifidrop.monitor", qos: .utility)
    private let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent("WiFiDrop", isDirectory: true)
    private var transport: WiFiDropHTTPTransport?
    private var bonjour: WiFiDropBonjourAdvertiser?
    private var pathMonitor: NWPathMonitor?
    private var importHandler: ImportHandler?
    private var shouldHost = false
    private var isStarting = false
    private var startGeneration = 0
    private var activeIP: String?
    private var latestTheme: WiFiDropThemeSnapshot = .default
    /// New for each sheet presentation; kept across background/retry restarts.
    private var pairingSecret = ""
    private var priorIdleTimerDisabled: Bool?
    // Mutated only on the main actor (and emptied by stop()); the nonisolated
    // deinit reads it once no other reference to the server can exist.
    private nonisolated(unsafe) var observers: [NSObjectProtocol] = []

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    func start(theme: WiFiDropThemeSnapshot = .default, onImport: @escaping ImportHandler) {
        stop()
        shouldHost = true
        latestTheme = theme
        pairingSecret = WiFiDropPairing.makeSecret()
        importHandler = onImport
        installLifecycleObservers()
        cleanupStaleStaging()
        priorIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        startPathMonitor()
        startTransportIfConnected()
    }

    func updateTheme(_ theme: WiFiDropThemeSnapshot) {
        latestTheme = theme
        transport?.updateTheme(theme)
    }

    func stop() {
        shouldHost = false
        importHandler = nil
        startGeneration += 1
        isStarting = false
        removeLifecycleObservers()
        if let pathMonitor {
            pathMonitor.cancel()
            self.pathMonitor = nil
        }
        tearDownTransport(nextState: .stopped)
        cleanupStaleStaging()
        restoreIdleTimer()
    }

    func retry() {
        guard shouldHost else { return }
        tearDownTransport(nextState: .starting)
        startTransportIfConnected()
    }

    private func installLifecycleObservers() {
        guard observers.isEmpty else { return }
        let bg = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shouldHost else { return }
                if let pathMonitor = self.pathMonitor {
                    pathMonitor.cancel()
                    self.pathMonitor = nil
                }
                self.tearDownTransport(nextState: .stopped)
                self.cleanupStaleStaging()
                self.restoreIdleTimer()
            }
        }
        let fg = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.shouldHost else { return }
                if self.priorIdleTimerDisabled == nil {
                    self.priorIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
                }
                if self.pathMonitor == nil { self.startPathMonitor() }
                if self.transport == nil && !self.isStarting {
                    self.startTransportIfConnected()
                }
            }
        }
        observers = [bg, fg]
    }

    private func removeLifecycleObservers() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
    }

    private func startPathMonitor() {
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.shouldHost else { return }
                let currentIP = WiFiDropHTTPTransport.localWiFiIPv4Address()
                if currentIP == nil {
                    if self.transport != nil || self.isStarting || self.state != .noWiFi {
                        self.tearDownTransport(nextState: .noWiFi)
                        self.restoreIdleTimer()
                    }
                    return
                }
                if let ip = currentIP {
                    if let activeTransport = self.transport {
                        if self.activeIP != ip, let updated = self.pairingURL(host: ip, port: activeTransport.boundPort) {
                            self.activeIP = ip
                            activeTransport.updateHostAddress(ip)
                            self.state = .running(updated)
                        }
                    } else if !self.isStarting && self.state != .localNetworkDenied {
                        self.startTransportIfConnected()
                    }
                }
            }
        }
        monitor.start(queue: monitorQueue)
    }

    private func startTransportIfConnected() {
        guard shouldHost, !isStarting else { return }
        guard let ip = WiFiDropHTTPTransport.localWiFiIPv4Address() else {
            tearDownTransport(nextState: .noWiFi)
            restoreIdleTimer()
            return
        }
        guard let handler = importHandler else { return }

        tearDownTransport(nextState: .starting)
        isStarting = true
        startGeneration += 1
        let generation = startGeneration
        let staging = stagingRoot

        Task { [weak self] in
            guard let self else { return }
            do {
                let server = try WiFiDropHTTPTransport(
                    preferredPorts: [8080, 8081, 8082, 8088, 0],
                    hostAddress: ip,
                    theme: self.latestTheme,
                    stagingRoot: staging,
                    pairingSecret: self.pairingSecret,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.shouldHost else { return }
                            self.activeTransfer = progress.map {
                                ActiveTransfer(
                                    fileName: $0.fileName,
                                    receivedBytes: $0.receivedBytes,
                                    totalBytes: $0.totalBytes,
                                    bytesPerSecond: $0.bytesPerSecond
                                )
                            }
                        }
                    },
                    onImport: handler,
                    onResult: { [weak self] result in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            let item = TransferFeedItem(
                                fileName: result.fileName,
                                status: result.status,
                                message: result.message,
                                timestamp: Date()
                            )
                            self.feed.insert(item, at: 0)
                            if self.feed.count > 50 { self.feed.removeLast() }
                        }
                    }
                )
                try await Task.detached(priority: .userInitiated) {
                    try server.verifyLoopbackStatus()
                }.value

                guard self.shouldHost, self.startGeneration == generation else {
                    server.stop()
                    return
                }
                let currentIP = WiFiDropHTTPTransport.localWiFiIPv4Address() ?? ip
                guard let url = self.pairingURL(host: currentIP, port: server.boundPort) else {
                    server.stop()
                    self.isStarting = false
                    self.tearDownTransport(nextState: .noWiFi)
                    self.restoreIdleTimer()
                    return
                }

                self.isStarting = false
                self.transport = server
                self.activeIP = currentIP
                if self.priorIdleTimerDisabled == nil {
                    self.priorIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
                }
                UIApplication.shared.isIdleTimerDisabled = true
                self.state = .running(url)
                self.startBonjour(port: server.boundPort, generation: generation)
            } catch {
                guard self.shouldHost, self.startGeneration == generation else { return }
                self.isStarting = false
                self.tearDownTransport(nextState: .failed(error.localizedDescription))
                self.restoreIdleTimer()
            }
        }
    }

    private func pairingURL(host: String, port: UInt16) -> URL? {
        URL(string: "http://\(host):\(port)/#\(pairingSecret)")
    }

    private func startBonjour(port: UInt16, generation: Int) {
        bonjour?.stop()
        let advertiser = WiFiDropBonjourAdvertiser(port: port) { [weak self] errorCode in
            Task { @MainActor [weak self] in
                guard let self, self.shouldHost, self.startGeneration == generation else { return }
                // kDNSServiceErr_PolicyDenied (-72008) / NetService policy denied indicates Local Network permission is off.
                if errorCode == -72008 {
                    self.tearDownTransport(nextState: .localNetworkDenied)
                    self.restoreIdleTimer()
                }
            }
        }
        bonjour = advertiser
        advertiser.start()
    }

    private func tearDownTransport(nextState: State) {
        isStarting = false
        activeIP = nil
        bonjour?.stop()
        bonjour = nil
        transport?.stop()
        transport = nil
        activeTransfer = nil
        state = nextState
    }

    private func restoreIdleTimer() {
        if let saved = priorIdleTimerDisabled {
            UIApplication.shared.isIdleTimerDisabled = saved
            priorIdleTimerDisabled = nil
        }
    }

    private func cleanupStaleStaging() {
        let root = stagingRoot
        monitorQueue.async {
            try? FileManager.default.removeItem(at: root)
        }
    }
}

private final class WiFiDropBonjourAdvertiser: NSObject, NetServiceDelegate {
    private let service: NetService
    private let onError: @Sendable (Int) -> Void

    init(port: UInt16, onError: @escaping @Sendable (Int) -> Void) {
        self.service = NetService(domain: "local.", type: "_http._tcp.", name: "Claw Wi-Fi Drop", port: Int32(port))
        self.onError = onError
        super.init()
        self.service.delegate = self
    }

    func start() {
        service.publish()
    }

    func stop() {
        service.delegate = nil
        service.stop()
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        if let code = errorDict[NetService.errorCode]?.intValue {
            onError(code)
        }
    }
}
