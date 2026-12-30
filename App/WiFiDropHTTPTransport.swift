// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Dispatch
import Foundation

struct WiFiDropImportOutcome: Sendable, Equatable {
    enum Status: Sendable, Equatable {
        case imported, skipped, failed
    }
    let status: Status
    let message: String
}

struct WiFiDropTransferProgress: Sendable, Equatable {
    let fileName: String
    let receivedBytes: Int64
    let totalBytes: Int64
    let bytesPerSecond: Double
}

struct WiFiDropTransferResult: Sendable, Equatable {
    let fileName: String
    let status: WiFiDropImportOutcome.Status
    let message: String
}

enum WiFiDropTransportError: LocalizedError, Sendable {
    case socketCreationFailed(Int32)
    case bindFailed([UInt16], Int32)
    case selfCheckFailed(String)

    var errorDescription: String? {
        switch self {
        case .socketCreationFailed(let code):
            return "Could not create IPv4 listening socket (errno \(code))."
        case .bindFailed(let ports, let code):
            let list = ports.map { $0 == 0 ? "any" : String($0) }.joined(separator: ", ")
            return "Could not bind IPv4 port (\(list)) (errno \(code))."
        case .selfCheckFailed(let reason):
            return "Server bound port did not accept loopback check: \(reason)"
        }
    }
}

final class WiFiDropHTTPTransport: @unchecked Sendable {
    typealias ImportHandler = @Sendable (URL, String) async -> WiFiDropImportOutcome
    typealias ProgressHandler = @Sendable (WiFiDropTransferProgress?) -> Void
    typealias ResultHandler = @Sendable (WiFiDropTransferResult) -> Void
    typealias PresentationProvider = @Sendable () -> (theme: WiFiDropThemeSnapshot, endpoint: String?)

    let boundPort: UInt16
    let stagingRoot: URL
    let pairingSecret: String

    private let acceptQueue = DispatchQueue(label: "claw.wifidrop.accept", qos: .userInitiated)
    private let stateLock = NSLock()
    private var acceptSource: DispatchSourceRead?
    private var clients: [ObjectIdentifier: WiFiDropSocketClient] = [:]
    private var stopped = false
    private var currentTheme: WiFiDropThemeSnapshot
    private var currentHostAddress: String?

    private let onProgress: ProgressHandler
    private let onImport: ImportHandler
    private let onResult: ResultHandler

    init(
        preferredPorts: [UInt16] = [8080, 8081, 8082, 8088, 0],
        bindAddress: UInt32 = INADDR_ANY,
        hostAddress: String? = nil,
        theme: WiFiDropThemeSnapshot = .default,
        stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("WiFiDrop", isDirectory: true),
        pairingSecret: String = WiFiDropPairing.makeSecret(),
        onProgress: @escaping ProgressHandler,
        onImport: @escaping ImportHandler,
        onResult: @escaping ResultHandler
    ) throws {
        self.currentTheme = theme
        self.currentHostAddress = hostAddress
        self.stagingRoot = stagingRoot
        self.pairingSecret = pairingSecret
        self.onProgress = onProgress
        self.onImport = onImport
        self.onResult = onResult

        let (fd, port) = try Self.openIPv4ListeningSocket(preferredPorts: preferredPorts, bindAddress: bindAddress)
        self.boundPort = port

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        self.acceptSource = source
        source.setEventHandler { [weak self] in
            self?.acceptPending(listeningFD: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
    }

    deinit {
        stop()
    }

    func verifyLoopbackStatus() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw WiFiDropTransportError.selfCheckFailed("socket failed (errno \(errno))")
        }
        defer { Darwin.close(fd) }

        var nosig: Int32 = 1
        Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = boundPort.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let connectResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connectResult == 0 else {
            throw WiFiDropTransportError.selfCheckFailed("connect to 127.0.0.1:\(boundPort) failed (errno \(errno))")
        }

        let probe = Array("GET /status HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)
        let sent = probe.withUnsafeBytes { ptr -> Int in
            Darwin.send(fd, ptr.baseAddress, ptr.count, 0)
        }
        guard sent == probe.count else {
            throw WiFiDropTransportError.selfCheckFailed("send failed (errno \(errno))")
        }

        var response = Data()
        var buf = [UInt8](repeating: 0, count: 1024)
        while response.count < 4096 {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            response.append(buf, count: n)
            if let text = String(data: response, encoding: .utf8),
               text.contains("HTTP/1.1 200 OK"), text.contains("\"ok\":true") {
                return
            }
        }
        throw WiFiDropTransportError.selfCheckFailed("unexpected /status response")
    }

    func updateTheme(_ theme: WiFiDropThemeSnapshot) {
        stateLock.lock()
        currentTheme = theme
        stateLock.unlock()
    }

    func updateHostAddress(_ address: String?) {
        stateLock.lock()
        currentHostAddress = address
        stateLock.unlock()
    }

    private func snapshotPresentation() -> (theme: WiFiDropThemeSnapshot, endpoint: String?) {
        stateLock.lock()
        let theme = currentTheme
        let endpoint = currentHostAddress.map { "\($0):\(boundPort)" }
        stateLock.unlock()
        return (theme, endpoint)
    }

    func stop() {
        let active: [WiFiDropSocketClient]
        let source: DispatchSourceRead?
        stateLock.lock()
        if stopped {
            stateLock.unlock()
            return
        }
        stopped = true
        source = acceptSource
        acceptSource = nil
        active = Array(clients.values)
        clients.removeAll()
        stateLock.unlock()

        source?.cancel()
        for client in active {
            client.cancel()
        }
        onProgress(nil)
    }

    private func acceptPending(listeningFD: Int32) {
        while true {
            stateLock.lock()
            let isStopped = stopped
            stateLock.unlock()
            if isStopped { return }

            var clientAddr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listeningFD, $0, &len)
                }
            }
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }

            var nosig: Int32 = 1
            Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            let flags = Darwin.fcntl(clientFD, F_GETFL, 0)
            if flags >= 0 {
                _ = Darwin.fcntl(clientFD, F_SETFL, flags | O_NONBLOCK)
            }
            _ = Darwin.fcntl(clientFD, F_SETFD, FD_CLOEXEC)

            let client = WiFiDropSocketClient(
                fd: clientFD,
                stagingRoot: stagingRoot,
                pairingSecret: pairingSecret,
                port: boundPort,
                presentationProvider: { [weak self] in
                    self?.snapshotPresentation() ?? (.default, nil)
                },
                onProgress: onProgress,
                onImport: onImport,
                onResult: onResult,
                onClosed: { [weak self] id in
                    self?.removeClient(id)
                }
            )
            stateLock.lock()
            if stopped {
                stateLock.unlock()
                client.cancel()
                return
            }
            clients[client.id] = client
            stateLock.unlock()
            client.start()
        }
    }

    private func removeClient(_ id: ObjectIdentifier) {
        stateLock.lock()
        clients.removeValue(forKey: id)
        let empty = clients.isEmpty
        stateLock.unlock()
        if empty { onProgress(nil) }
    }

    private static func openIPv4ListeningSocket(preferredPorts: [UInt16], bindAddress: UInt32) throws -> (Int32, UInt16) {
        var lastErrno: Int32 = 0
        for candidate in preferredPorts {
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else {
                throw WiFiDropTransportError.socketCreationFailed(errno)
            }

            var reuse: Int32 = 1
            Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var nosig: Int32 = 1
            Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            if flags >= 0 {
                _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            }
            _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = candidate.bigEndian
            addr.sin_addr = in_addr(s_addr: bindAddress)

            let bindRes = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bindRes != 0 {
                lastErrno = errno
                Darwin.close(fd)
                continue
            }

            if Darwin.listen(fd, 16) != 0 {
                lastErrno = errno
                Darwin.close(fd)
                continue
            }

            var actualAddr = sockaddr_in()
            var actualLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let nameRes = withUnsafeMutablePointer(to: &actualAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &actualLen)
                }
            }
            guard nameRes == 0 else {
                lastErrno = errno
                Darwin.close(fd)
                continue
            }
            let boundPort = UInt16(bigEndian: actualAddr.sin_port)
            guard boundPort > 0 else {
                lastErrno = EADDRNOTAVAIL
                Darwin.close(fd)
                continue
            }
            return (fd, boundPort)
        }
        throw WiFiDropTransportError.bindFailed(preferredPorts, lastErrno)
    }

    static func localWiFiIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING),
                  (flags & IFF_LOOPBACK) == 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: current.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard !ip.isEmpty, !ip.hasPrefix("169.254.") else { continue }
            if name == "en0" { return ip }
            if fallback == nil { fallback = ip }
        }
        return fallback
    }
}

private final class WiFiDropSocketClient: @unchecked Sendable {
    var id: ObjectIdentifier { ObjectIdentifier(self) }

    private let fd: Int32
    private let queue = DispatchQueue(label: "claw.wifidrop.client", qos: .userInitiated)
    private let stagingRoot: URL
    private let pairingSecret: String
    private let port: UInt16
    private let presentationProvider: WiFiDropHTTPTransport.PresentationProvider
    private let onProgress: WiFiDropHTTPTransport.ProgressHandler
    private let onImport: WiFiDropHTTPTransport.ImportHandler
    private let onResult: WiFiDropHTTPTransport.ResultHandler
    private let onClosed: @Sendable (ObjectIdentifier) -> Void

    private var readSource: DispatchSourceRead?
    private var readSuspended = false
    private var writeSource: DispatchSourceWrite?
    private var writeBuffer = Data()
    private var closeAfterWrite = false
    private var closed = false
    private var finishing = false

    private var headerBuffer = Data()
    private var session: WiFiDropStreamSession?
    private var startTime: TimeInterval = 0
    private var lastProgressReport: TimeInterval = 0

    init(
        fd: Int32,
        stagingRoot: URL,
        pairingSecret: String,
        port: UInt16,
        presentationProvider: @escaping WiFiDropHTTPTransport.PresentationProvider,
        onProgress: @escaping WiFiDropHTTPTransport.ProgressHandler,
        onImport: @escaping WiFiDropHTTPTransport.ImportHandler,
        onResult: @escaping WiFiDropHTTPTransport.ResultHandler,
        onClosed: @escaping @Sendable (ObjectIdentifier) -> Void
    ) {
        self.fd = fd
        self.stagingRoot = stagingRoot
        self.pairingSecret = pairingSecret
        self.port = port
        self.presentationProvider = presentationProvider
        self.onProgress = onProgress
        self.onImport = onImport
        self.onResult = onResult
        self.onClosed = onClosed
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            let reader = DispatchSource.makeReadSource(fileDescriptor: self.fd, queue: self.queue)
            self.readSource = reader
            reader.setEventHandler { [weak self] in
                self?.handleReadable()
            }
            reader.setCancelHandler { [fd = self.fd] in
                Darwin.close(fd)
            }
            reader.resume()
        }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.closeConnection()
        }
    }

    private func handleReadable() {
        guard !closed else { return }
        var chunkBuffer = [UInt8](repeating: 0, count: 65_536)
        while !closed && !finishing {
            let n = Darwin.read(fd, &chunkBuffer, chunkBuffer.count)
            if n > 0 {
                let data = Data(chunkBuffer[..<n])
                handleChunk(data)
            } else if n == 0 {
                handleRemoteEOF()
                return
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return }
                closeConnection()
                return
            }
        }
    }

    private func handleChunk(_ data: Data) {
        // Already answered (e.g. a rejected upload): ignore whatever follows.
        guard !closeAfterWrite else { return }
        if let activeSession = session {
            appendToSession(activeSession, chunk: data)
            return
        }

        headerBuffer.append(data)
        do {
            guard let parsed = try WiFiDropHTTPRequestHead.parse(from: headerBuffer) else { return }
            let remainder = Data(headerBuffer[parsed.bodyOffset...])
            headerBuffer.removeAll(keepingCapacity: false)
            try beginRequest(parsed.head, initialBody: remainder)
        } catch let error as WiFiDropTransferError {
            let statusCode = error == .headersTooLarge ? 431 : 400
            let statusText = error == .headersTooLarge ? "Request Header Fields Too Large" : "Bad Request"
            sendJSONError(statusCode: statusCode, statusText: statusText, message: error.localizedDescription)
        } catch {
            sendJSONError(statusCode: 400, statusText: "Bad Request", message: error.localizedDescription)
        }
    }

    private func beginRequest(_ head: WiFiDropHTTPRequestHead, initialBody: Data) throws {
        switch (head.method, head.path) {
        case ("GET", "/"):
            let (theme, endpoint) = presentationProvider()
            sendHTTP(status: "200 OK", contentType: "text/html; charset=utf-8",
                     body: Data(WiFiDropWebUI.html(theme: theme, endpoint: endpoint).utf8))
        case ("GET", "/status"):
            let (theme, endpoint) = presentationProvider()
            let payload = WiFiDropStatusPayload(
                ok: true,
                accentHex: theme.accentHex,
                accentInkHex: theme.accentInkHex,
                appearance: theme.appearance.rawValue,
                deviceLabel: theme.deviceLabel,
                endpoint: endpoint
            )
            let body = (try? JSONEncoder().encode(payload)) ?? Data("{\"ok\":true}".utf8)
            sendHTTP(status: "200 OK", contentType: "application/json; charset=utf-8", body: body)
        case ("OPTIONS", _):
            sendHTTP(status: "204 No Content", contentType: "text/plain; charset=utf-8", body: Data())
        case ("POST", "/upload"):
            // Checked on the headers alone: no 100 Continue, staging or body handling first.
            if let rejection = WiFiDropPairing.rejection(for: head, secret: pairingSecret, port: port) {
                switch rejection {
                case .foreignHost, .crossOrigin:
                    sendJSONError(statusCode: 403, statusText: "Forbidden",
                                  message: "Uploads are only accepted from the Wi-Fi Drop page.")
                case .unpaired:
                    sendJSONError(statusCode: 401, statusText: "Unauthorized",
                                  message: "Pairing code missing or expired. Scan the QR code or open the full address shown in Claw.")
                }
                return
            }
            if head.isChunked {
                sendJSONError(statusCode: 501, statusText: "Not Implemented",
                              message: WiFiDropTransferError.unsupportedTransferEncoding.localizedDescription)
                return
            }
            guard let contentLength = head.contentLength else {
                sendJSONError(statusCode: 411, statusText: "Length Required", message: "Content-Length header is required.")
                return
            }
            let mode: WiFiDropStreamSession.Mode
            if let boundary = head.boundary {
                mode = .multipart(boundary: boundary)
            } else if let rawName = head.fileNameHeader ?? head.queryFileName {
                mode = .raw(fileName: rawName)
            } else {
                sendJSONError(statusCode: 400, statusText: "Bad Request", message: "Missing upload filename.")
                return
            }

            let created = try WiFiDropStreamSession(stagingRoot: stagingRoot, expectedLength: contentLength, mode: mode)
            session = created
            startTime = ProcessInfo.processInfo.systemUptime
            lastProgressReport = 0

            if head.expectContinue {
                queueWrite(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), closeWhenDone: false)
            }
            appendToSession(created, chunk: initialBody)
        default:
            sendJSONError(statusCode: 404, statusText: "Not Found", message: "Endpoint not found.")
        }
    }

    private func appendToSession(_ activeSession: WiFiDropStreamSession, chunk: Data) {
        do {
            try autoreleasepool {
                try activeSession.append(chunk)
            }
            let now = ProcessInfo.processInfo.systemUptime
            let received = activeSession.totalReceived
            let total = activeSession.expectedLength
            if now - lastProgressReport >= 0.12 || received == total {
                lastProgressReport = now
                let elapsed = max(0.05, now - startTime)
                let speed = Double(received) / elapsed
                let name = activeSession.activeFileName ?? "Uploading…"
                onProgress(WiFiDropTransferProgress(
                    fileName: name,
                    receivedBytes: received,
                    totalBytes: total,
                    bytesPerSecond: speed
                ))
            }
            if activeSession.totalReceived == activeSession.expectedLength {
                finalizeSession(activeSession)
            }
        } catch let error as WiFiDropTransferError {
            activeSession.abort()
            session = nil
            onProgress(nil)
            sendJSONError(statusCode: 400, statusText: "Bad Request", message: error.localizedDescription)
        } catch {
            activeSession.abort()
            session = nil
            onProgress(nil)
            sendJSONError(statusCode: 500, statusText: "Internal Server Error", message: error.localizedDescription)
        }
    }

    private func handleRemoteEOF() {
        if finishing {
            if !readSuspended {
                readSuspended = true
                readSource?.suspend()
            }
            return
        }
        guard let activeSession = session else {
            if writeBuffer.isEmpty { closeConnection() }
            else if !readSuspended {
                readSuspended = true
                readSource?.suspend()
            }
            return
        }
        if activeSession.totalReceived < activeSession.expectedLength {
            activeSession.abort()
            session = nil
            onProgress(nil)
            closeConnection()
        } else {
            if !readSuspended {
                readSuspended = true
                readSource?.suspend()
            }
            finalizeSession(activeSession)
        }
    }

    private func finalizeSession(_ activeSession: WiFiDropStreamSession) {
        guard !finishing else { return }
        finishing = true
        let files: [WiFiDropCompletedFile]
        do {
            files = try activeSession.finish()
        } catch {
            activeSession.abort()
            session = nil
            onProgress(nil)
            sendJSONError(statusCode: 400, statusText: "Bad Request", message: error.localizedDescription)
            return
        }
        guard !files.isEmpty else {
            activeSession.cleanupStagingDirectory()
            session = nil
            onProgress(nil)
            sendJSONError(statusCode: 400, statusText: "Bad Request", message: "No files were present in the upload.")
            return
        }

        let stagingDirectory = activeSession.stagingDirectory
        let handler = onImport
        let resultCallback = onResult
        let progressCallback = onProgress
        Task { [weak self] in
            var results: [(WiFiDropCompletedFile, WiFiDropImportOutcome)] = []
            for file in files {
                let outcome = await handler(file.fileURL, file.fileName)
                results.append((file, outcome))
                resultCallback(WiFiDropTransferResult(
                    fileName: file.fileName,
                    status: outcome.status,
                    message: outcome.message
                ))
            }
            try? FileManager.default.removeItem(at: stagingDirectory)
            // The queue closure runs concurrently: hand it an immutable copy.
            let completedResults = results
            self?.queue.async { [weak self] in
                guard let self, !self.closed else { return }
                self.session = nil
                progressCallback(nil)
                if completedResults.count == 1, let single = completedResults.first {
                    let ok = single.1.status != .failed
                    let statusTag = single.1.status == .skipped ? "skipped" : (ok ? "imported" : "failed")
                    let json = Self.jsonPayload(ok: ok, status: statusTag, message: single.1.message)
                    self.sendHTTP(
                        status: ok ? "200 OK" : "422 Unprocessable Content",
                        contentType: "application/json; charset=utf-8",
                        body: json
                    )
                } else {
                    let importedCount = completedResults.filter { $0.1.status == .imported }.count
                    let failedCount = completedResults.filter { $0.1.status == .failed }.count
                    let skippedCount = completedResults.filter { $0.1.status == .skipped }.count
                    let summary = "Imported \(importedCount), skipped \(skippedCount), failed \(failedCount)."
                    let ok = failedCount == 0
                    let json = Self.jsonPayload(ok: ok, status: ok ? "imported" : "failed", message: summary)
                    self.sendHTTP(
                        status: ok ? "200 OK" : "422 Unprocessable Content",
                        contentType: "application/json; charset=utf-8",
                        body: json
                    )
                }
            }
        }
    }

    private func sendJSONError(statusCode: Int, statusText: String, message: String) {
        let json = Self.jsonPayload(ok: false, status: "failed", message: message)
        sendHTTP(status: "\(statusCode) \(statusText)", contentType: "application/json; charset=utf-8", body: json)
    }

    private func sendHTTP(status: String, contentType: String, body: Data) {
        guard !closed else { return }
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(body)
        queueWrite(packet, closeWhenDone: true)
    }

    private func queueWrite(_ data: Data, closeWhenDone: Bool) {
        guard !closed else { return }
        writeBuffer.append(data)
        if closeWhenDone { closeAfterWrite = true }
        flushWriteBuffer()
    }

    private func flushWriteBuffer() {
        guard !closed else { return }
        while !writeBuffer.isEmpty {
            let written = writeBuffer.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return 0 }
                return Darwin.write(fd, base, writeBuffer.count)
            }
            if written > 0 {
                writeBuffer.removeFirst(written)
            } else if written < 0 && errno == EINTR {
                continue
            } else if written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                ensureWriteSource()
                return
            } else {
                closeConnection()
                return
            }
        }
        writeSource?.cancel()
        writeSource = nil
        if closeAfterWrite {
            closeConnection()
        }
    }

    private func ensureWriteSource() {
        guard writeSource == nil, !closed else { return }
        let writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        writeSource = writer
        writer.setEventHandler { [weak self] in
            self?.flushWriteBuffer()
        }
        writer.resume()
    }

    private func closeConnection() {
        guard !closed else { return }
        closed = true
        session?.abort()
        session = nil
        headerBuffer.removeAll(keepingCapacity: false)
        writeBuffer.removeAll(keepingCapacity: false)
        writeSource?.cancel()
        writeSource = nil
        // Note: readSource's cancel handler owns Darwin.close(fd).
        let reader = readSource
        readSource = nil
        if readSuspended {
            readSuspended = false
            reader?.resume()
        }
        reader?.cancel()
        onClosed(id)
    }

    private static func jsonPayload(ok: Bool, status: String, message: String) -> Data {
        let object: [String: Any] = ["ok": ok, "status": status, "message": message]
        return (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{\"ok\":false}".utf8)
    }
}
