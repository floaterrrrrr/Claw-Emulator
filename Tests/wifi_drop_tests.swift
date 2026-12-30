// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

enum DiskStore {
    static let coverDirectory = URL(fileURLWithPath: "/tmp")
    static let gamesDirectory = coverDirectory
}

private final class LockedUploads: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(name: String, data: Data)] = []

    func append(name: String, data: Data) {
        lock.lock()
        entries.append((name, data))
        lock.unlock()
    }

    func snapshot() -> [(name: String, data: Data)] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

private func loopbackExchange(port: UInt16, chunks: [Data]) throws -> Data {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    precondition(fd >= 0, "Client loopback socket failed")
    defer { Darwin.close(fd) }

    var nosig: Int32 = 1
    Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosig, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let res = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    precondition(res == 0, "Client connect to 127.0.0.1:\(port) failed with errno \(errno)")

    for piece in chunks where !piece.isEmpty {
        var sentTotal = 0
        while sentTotal < piece.count {
            let n = piece.withUnsafeBytes { ptr -> Int in
                let start = ptr.baseAddress!.advanced(by: sentTotal)
                return Darwin.send(fd, start, piece.count - sentTotal, 0)
            }
            precondition(n > 0, "Client send failed with errno \(errno)")
            sentTotal += n
        }
    }

    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = Darwin.recv(fd, &buffer, buffer.count, 0)
        if n > 0 { response.append(buffer, count: n) }
        else { break }
    }
    return response
}

@main enum WiFiDropTests {
    static func main() throws {
        // 1. Filename sanitization & path-traversal rejection.
        let rejected = [
            "", "   ", ".", "..", ".DS_Store", ".hidden", ".htaccess",
            "../secret.3ds", "..\\secret.3ds", "folder/../game.3ds",
            "/etc/passwd", "a/b.3ds", "a\\b.3ds", "bad\0name.3ds", "bad\nname.3ds",
        ]
        for input in rejected {
            precondition(WiFiDropSanitizer.sanitizeFilename(input) == nil,
                         "Expected filename to be rejected: \(input.debugDescription)")
        }
        let cleaned = WiFiDropSanitizer.sanitizeFilename("Pokémon: Y * Special?.3ds")
        precondition(cleaned == "Pokémon_ Y _ Special_.3ds", "Unexpected sanitized name: \(cleaned ?? "nil")")
        let longStem = String(repeating: "a", count: 240) + ".manicskin"
        let truncated = WiFiDropSanitizer.sanitizeFilename(longStem)
        precondition(truncated != nil && truncated!.hasSuffix(".manicskin") && truncated!.utf8.count <= 200,
                     "Long filename must preserve extension and respect UTF-8 byte budget")

        // 2. File-type routing classification across ROMs, archives, skins, and saves.
        let expectedKinds: [(String, WiFiDropImportKind)] = [
            ("Pokemon Y.3ds", .rom(.threeDS)),
            ("Game.CIA", .rom(.threeDS)),
            ("Homebrew.3dsx", .rom(.threeDS)),
            ("Mario Kart.nds", .rom(.ds)),
            ("Emerald.gba", .rom(.gba)),
            ("Tetris.gb", .rom(.gb)),
            ("Crystal.gbc", .rom(.gbc)),
            ("Super Mario.nes", .rom(.nes)),
            ("Archive.zip", .archive),
            ("Archive.7z", .archive),
            ("Skin.deltaskin", .skin),
            ("Skin.MaNiCsKiN", .skin),
            ("Snapshot.cst", .saveState),
            ("Battery.sav", .batterySave),
            ("Battery.srm", .batterySave),
            ("Notes.txt", .unsupported),
            ("NoExtension", .unsupported),
        ]
        for (name, expected) in expectedKinds {
            let actual = WiFiDropImportKind.classify(fileName: name)
            precondition(actual == expected, "Expected \(expected) for \(name), got \(actual)")
        }

        // 3. HTTP request header parsing and limits.
        let reqText = "POST /upload?filename=test.3ds HTTP/1.1\r\nHost: localhost:8080\r\nContent-Length: 5\r\nExpect: 100-continue\r\nX-File-Name: Pok%C3%A9mon%20Y.3ds\r\n\r\nHello"
        let parsedReq = try WiFiDropHTTPRequestHead.parse(from: Data(reqText.utf8))
        precondition(parsedReq != nil)
        precondition(parsedReq!.head.method == "POST" && parsedReq!.head.path == "/upload")
        precondition(parsedReq!.head.contentLength == 5 && parsedReq!.head.expectContinue)
        precondition(parsedReq!.head.fileNameHeader == "Pokémon Y.3ds")
        precondition(parsedReq!.head.host == "localhost:8080")
        precondition(parsedReq!.head.origin == nil && parsedReq!.head.pairingKey == nil)

        // Pairing secret and upload authorization rules.
        let secret = WiFiDropPairing.makeSecret()
        precondition(secret.count == WiFiDropPairing.secretLength &&
                     secret.allSatisfy { WiFiDropPairing.alphabet.contains($0) })
        precondition(secret != WiFiDropPairing.makeSecret(), "Each session needs its own secret")

        func rejection(host: String?, origin: String? = nil, key: String?) throws -> WiFiDropPairing.Rejection? {
            var text = "POST /upload HTTP/1.1\r\n"
            if let host { text += "Host: \(host)\r\n" }
            if let origin { text += "Origin: \(origin)\r\n" }
            if let key { text += "X-Claw-Key: \(key)\r\n" }
            let head = try WiFiDropHTTPRequestHead.parse(from: Data((text + "\r\n").utf8))!.head
            return WiFiDropPairing.rejection(for: head, secret: "abcd2345", port: 8080)
        }
        for host in ["192.168.1.20:8080", "127.0.0.1:8080", "localhost:8080", "My-iPhone.local:8080"] {
            let sameOrigin = try rejection(host: host, origin: "http://\(host)", key: "abcd2345")
            precondition(sameOrigin == nil, "Same-origin paired upload must pass for \(host)")
        }
        let noOrigin = try rejection(host: "192.168.1.20:8080", key: "ABCD2345")
        precondition(noOrigin == nil, "Non-browser clients omit Origin; typed codes ignore case")
        for key in [nil, "", "abcd2346", "abcd234"] as [String?] {
            let result = try rejection(host: "192.168.1.20:8080", key: key)
            precondition(result == .unpaired, "Key \(key ?? "nil") must be rejected")
        }
        for origin in ["http://evil.example", "null", "https://192.168.1.20:8080", "http://192.168.1.20:9000"] {
            let result = try rejection(host: "192.168.1.20:8080", origin: origin, key: "abcd2345")
            precondition(result == .crossOrigin, "Origin \(origin) must be rejected")
        }
        for host in [nil, "evil.example:8080", "192.168.1.20", "192.168.1.20:9000", "192.168.1.999:8080"] as [String?] {
            let result = try rejection(host: host, key: "abcd2345")
            precondition(result == .foreignHost, "Host \(host ?? "nil") must be rejected")
        }

        let multipartHeadText = "POST /upload HTTP/1.1\r\nContent-Type: multipart/form-data; boundary=\"----ClawForm123\"\r\nContent-Length: 42\r\n\r\n"
        let parsedMultipartHead = try WiFiDropHTTPRequestHead.parse(from: Data(multipartHeadText.utf8))
        precondition(parsedMultipartHead?.head.boundary == "----ClawForm123")

        let oversizedHeader = Data(repeating: 65, count: WiFiDropHTTPRequestHead.maxHeaderBytes + 64)
        var threwOversize = false
        do { _ = try WiFiDropHTTPRequestHead.parse(from: oversizedHeader) }
        catch let err as WiFiDropTransferError { threwOversize = err == .headersTooLarge }
        precondition(threwOversize, "Headers exceeding 16 KB must be rejected")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("claw-wifi-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 4. Streaming multipart parser with arbitrary tiny chunk splits across boundaries.
        let boundary = "----ClawBoundary987"
        let payloadA = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let payloadB = Data("SKIN-PAYLOAD-DATA".utf8)
        let multipartBody =
            "--\(boundary)\r\n" +
            "Content-Disposition: form-data; name=\"note\"\r\n\r\n" +
            "ignored-field\r\n" +
            "--\(boundary)\r\n" +
            "Content-Disposition: form-data; name=\"file\"; filename=\"Alpha.gba\"\r\nContent-Type: application/octet-stream\r\n\r\n"
        var bodyData = Data(multipartBody.utf8)
        bodyData.append(payloadA)
        let part2Header =
            "\r\n--\(boundary)\r\n" +
            "Content-Disposition: form-data; name=\"file\"; filename=\"fallback.deltaskin\"; filename*=UTF-8''Custom%20Skin.deltaskin\r\n\r\n"
        bodyData.append(Data(part2Header.utf8))
        bodyData.append(payloadB)
        bodyData.append(Data("\r\n--\(boundary)--\r\n".utf8))

        let multipartSession = try WiFiDropStreamSession(
            stagingRoot: root,
            expectedLength: Int64(bodyData.count),
            mode: .multipart(boundary: boundary)
        )
        var offset = 0
        while offset < bodyData.count {
            let end = min(bodyData.count, offset + 5)
            try multipartSession.append(bodyData[offset..<end])
            offset = end
        }
        let multipartFiles = try multipartSession.finish()
        precondition(multipartFiles.count == 2)
        precondition(multipartFiles[0].fileName == "Alpha.gba" && multipartFiles[0].byteCount == Int64(payloadA.count))
        let diskA = try Data(contentsOf: multipartFiles[0].fileURL)
        precondition(diskA == payloadA)
        precondition(multipartFiles[1].fileName == "Custom Skin.deltaskin" && multipartFiles[1].byteCount == Int64(payloadB.count))
        let diskB = try Data(contentsOf: multipartFiles[1].fileURL)
        precondition(diskB == payloadB)
        multipartSession.cleanupStagingDirectory()
        precondition(!FileManager.default.fileExists(atPath: multipartSession.stagingDirectory.path))

        // 5. Large raw disk streaming + aborted transfer cleanup.
        let largeTotal: Int64 = 6 * 1024 * 1024
        let rawSession = try WiFiDropStreamSession(
            stagingRoot: root,
            expectedLength: largeTotal,
            mode: .raw(fileName: "LargeGame.3ds")
        )
        let chunk = Data(repeating: 0x5A, count: 65_536)
        for _ in 0..<(Int(largeTotal) / chunk.count) {
            try rawSession.append(chunk)
        }
        let rawFiles = try rawSession.finish()
        precondition(rawFiles.count == 1 && rawFiles[0].byteCount == largeTotal)
        let rawAttrs = try FileManager.default.attributesOfItem(atPath: rawFiles[0].fileURL.path)
        precondition((rawAttrs[.size] as? NSNumber)?.int64Value == largeTotal)
        rawSession.cleanupStagingDirectory()

        let abortedSession = try WiFiDropStreamSession(
            stagingRoot: root,
            expectedLength: 1024,
            mode: .raw(fileName: "Partial.3ds")
        )
        try abortedSession.append(Data(repeating: 0x11, count: 256))
        var threwIncomplete = false
        do { _ = try abortedSession.finish() }
        catch let err as WiFiDropTransferError { threwIncomplete = err == .incompleteTransfer }
        precondition(threwIncomplete, "Truncated upload must throw incompleteTransfer and delete temp files")
        precondition(!FileManager.default.fileExists(atPath: abortedSession.stagingDirectory.path))

        // Traversal filename inside multipart fails cleanly and deletes staging directory.
        let traversalBody = Data(("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"../evil.3ds\"\r\n\r\nhi\r\n--\(boundary)--\r\n").utf8)
        let traversalSession = try WiFiDropStreamSession(
            stagingRoot: root,
            expectedLength: Int64(traversalBody.count),
            mode: .multipart(boundary: boundary)
        )
        var threwTraversal = false
        do { try traversalSession.append(traversalBody) }
        catch let err as WiFiDropTransferError { threwTraversal = err == .invalidFilename }
        precondition(threwTraversal, "Traversal filename inside multipart must be rejected")
        precondition(!FileManager.default.fileExists(atPath: traversalSession.stagingDirectory.path))

        // 6. Save header matching + battery save backup protection.
        let gbaID = UUID()
        let gbaTitle = GameSystem.gba.saveIdentity(for: gbaID)
        let gbaGame = Game(id: gbaID, name: "Pokemon Emerald (USA).gba", fileName: "\(gbaID.uuidString).gba",
                           titleID: gbaTitle, system: .gba)
        let threeDSID = UUID()
        let threeDSGame = Game(id: threeDSID, name: "Orbit.3ds", fileName: "\(threeDSID.uuidString).3ds",
                               titleID: 0x0004000001234500, system: .threeDS)
        let games = [gbaGame, threeDSGame]

        let matchSav = WiFiDropSaveMatcher.matchBatterySaveGame(fileName: "Pokemon Emerald (USA).sav", games: games)
        precondition(matchSav == .matched(gbaGame))
        let missSav = WiFiDropSaveMatcher.matchBatterySaveGame(fileName: "Unknown Game.sav", games: games)
        precondition(missSav == .notFound)

        let coreDir = root.appendingPathComponent("Core", isDirectory: true)
        let firstSaveURL = root.appendingPathComponent("Pokemon Emerald.sav")
        let secondSaveURL = root.appendingPathComponent("Pokemon Emerald Update.sav")
        let firstSaveBytes = Data(repeating: 0xAA, count: 32_768)
        let secondSaveBytes = Data(repeating: 0xBB, count: 32_768)
        try firstSaveBytes.write(to: firstSaveURL)
        try secondSaveBytes.write(to: secondSaveURL)

        try WiFiDropSaveMatcher.installBatterySave(from: firstSaveURL, for: gbaGame, coreDirectory: coreDir)
        let hex = String(format: "%016llX", gbaTitle)
        let installedURL = coreDir.appendingPathComponent("BatterySaves/\(hex)/battery.srm")
        let installedFirst = try Data(contentsOf: installedURL)
        precondition(installedFirst == firstSaveBytes)

        try WiFiDropSaveMatcher.installBatterySave(from: secondSaveURL, for: gbaGame, coreDirectory: coreDir)
        let installedSecond = try Data(contentsOf: installedURL)
        precondition(installedSecond == secondSaveBytes)
        let backupsDir = coreDir.appendingPathComponent("BatterySaves/\(hex)/Backups", isDirectory: true)
        let backups = try FileManager.default.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
        precondition(backups.count == 1)
        let backedUpBytes = try Data(contentsOf: backups[0])
        precondition(backedUpBytes == firstSaveBytes, "Existing battery save must be backed up intact before overwrite")

        // Snapshot CST/CRS header match.
        var cst = Data(repeating: 0, count: 256)
        cst.replaceSubrange(0..<4, with: [67, 83, 84, 27])
        for i in 0..<8 { cst[4 + i] = UInt8(truncatingIfNeeded: (0x0004000001234500 as UInt64) >> (i * 8)) }
        let cstURL = root.appendingPathComponent("shot.cst")
        try cst.write(to: cstURL)
        let cstHeader = try WiFiDropSaveMatcher.readSnapshotHeader(at: cstURL)
        precondition(cstHeader.core == 0 && cstHeader.titleID == 0x0004000001234500)
        precondition(WiFiDropSaveMatcher.matchSnapshotGame(header: cstHeader, games: games) == threeDSGame)

        // 7. Theme contrast & dynamic Light/Dark + Claw SVG web UI checks.
        precondition(WiFiDropThemeSnapshot.contrastInkHex(forHex: "#FF8538") == "#111113",
                     "Bright orange accent must select dark button ink")
        precondition(WiFiDropThemeSnapshot.contrastInkHex(forHex: "#FFE600") == "#111113",
                     "Bright yellow accent must select dark button ink")
        precondition(WiFiDropThemeSnapshot.contrastInkHex(forHex: "#2B2D8F") == "#FFFFFF",
                     "Dark indigo accent must select white button ink")
        precondition(WiFiDropThemeSnapshot.contrastInkHex(forHex: "#111111") == "#FFFFFF",
                     "Near-black accent must select white button ink")

        let lightOrange = WiFiDropThemeSnapshot(accentHex: "#FF8538", appearance: .light, deviceLabel: "iPhone")
        let darkIndigo = WiFiDropThemeSnapshot(accentHex: "#2B2D8F", appearance: .dark, deviceLabel: "iPhone")

        // 8. Live IPv4 loopback HTTP server test (GET /, GET /status, live theme update, streamed POST /upload, shutdown).
        let loopbackRoot = root.appendingPathComponent("LoopbackStaging", isDirectory: true)
        let recorded = LockedUploads()
        let transport = try WiFiDropHTTPTransport(
            preferredPorts: [0],
            bindAddress: inet_addr("127.0.0.1"),
            hostAddress: "127.0.0.1",
            theme: lightOrange,
            stagingRoot: loopbackRoot,
            onProgress: { _ in },
            onImport: { fileURL, fileName in
                if let bytes = try? Data(contentsOf: fileURL) {
                    recorded.append(name: fileName, data: bytes)
                    return WiFiDropImportOutcome(status: .imported, message: "Imported \(fileName)")
                }
                return WiFiDropImportOutcome(status: .failed, message: "Read error")
            },
            onResult: { _ in }
        )
        let boundPort = transport.boundPort
        precondition(boundPort > 0)
        try transport.verifyLoopbackStatus()

        let getHTML = try loopbackExchange(
            port: boundPort,
            chunks: [Data("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)]
        )
        let htmlText = String(data: getHTML, encoding: .utf8) ?? ""
        precondition(htmlText.contains("HTTP/1.1 200 OK"), "GET / must return HTTP 200 OK")
        precondition(htmlText.contains("<title>Claw Wi-Fi Drop</title>"), "GET / must serve Claw web UI HTML")
        precondition(htmlText.contains("data-theme=\"light\""), "GET / must inject active light theme")
        precondition(htmlText.contains("--accent:#FF8538;--accent-ink:#111113"),
                     "GET / must inject accent and readable ink CSS variables")
        precondition(htmlText.contains(WiFiDropWebUI.clawMarkSVGPath), "GET / must embed inline Claw vector SVG mark")
        precondition(!htmlText.contains("<div class=\"badge\">C</div>"), "Placeholder C badge must be removed")
        precondition(htmlText.contains("rel=\"icon\" type=\"image/svg+xml\" href=\"data:image/svg+xml"),
                     "GET / must embed dynamic inline SVG favicon")
        precondition(htmlText.contains("Connected to iPhone (127.0.0.1:\(boundPort))"),
                     "GET / must show connected endpoint pill")

        transport.updateTheme(darkIndigo)
        let getDarkHTML = try loopbackExchange(
            port: boundPort,
            chunks: [Data("GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)]
        )
        let darkHTMLText = String(data: getDarkHTML, encoding: .utf8) ?? ""
        precondition(darkHTMLText.contains("data-theme=\"dark\"") &&
                     darkHTMLText.contains("--accent:#2B2D8F;--accent-ink:#FFFFFF"),
                     "Updated theme must reflect on GET /")

        let statusResponse = try loopbackExchange(
            port: boundPort,
            chunks: [Data("GET /status HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n".utf8)]
        )
        let headerSplit = Data([13, 10, 13, 10])
        let statusRange = statusResponse.firstRange(of: headerSplit)
        precondition(statusRange != nil, "GET /status must include HTTP header separator")
        let statusBody = Data(statusResponse[statusRange!.upperBound...])
        let decodedStatus = try JSONDecoder().decode(WiFiDropStatusPayload.self, from: statusBody)
        precondition(decodedStatus.ok &&
                     decodedStatus.accentHex == "#2B2D8F" &&
                     decodedStatus.accentInkHex == "#FFFFFF" &&
                     decodedStatus.appearance == "dark" &&
                     decodedStatus.endpoint == "127.0.0.1:\(boundPort)",
                     "GET /status must expose active theme and endpoint metadata")

        precondition(htmlText.contains("setRequestHeader('X-Claw-Key', pairingKey())"),
                     "Web page must send the pairing code with uploads")
        precondition(!htmlText.contains(transport.pairingSecret),
                     "GET / must never hand the pairing code to whoever asks")

        // Unauthenticated and cross-origin uploads are refused from the headers alone:
        // no body is sent here, so a response proves the server did not wait for one.
        let local = "127.0.0.1:\(boundPort)"
        let paired = "X-Claw-Key: \(transport.pairingSecret)\r\n"
        let refused: [(label: String, headers: String, status: String)] = [
            ("no key", "Host: \(local)\r\n", "401 Unauthorized"),
            ("wrong key", "Host: \(local)\r\nX-Claw-Key: wrong\r\n", "401 Unauthorized"),
            ("cross-origin", "Host: \(local)\r\nOrigin: http://evil.example\r\n" + paired, "403 Forbidden"),
            ("rebound host", "Host: evil.example:\(boundPort)\r\n" + paired, "403 Forbidden"),
        ]
        for attempt in refused {
            let head = "POST /upload?filename=Intruder.gba HTTP/1.1\r\n" + attempt.headers +
                "Content-Length: 1048576\r\nExpect: 100-continue\r\n\r\n"
            let response = try loopbackExchange(port: boundPort, chunks: [Data(head.utf8)])
            let text = String(data: response, encoding: .utf8) ?? ""
            precondition(text.hasPrefix("HTTP/1.1 \(attempt.status)"), "\(attempt.label): \(text)")
        }
        precondition(recorded.snapshot().isEmpty, "Refused uploads must never reach the importer")
        precondition(!FileManager.default.fileExists(atPath: loopbackRoot.path),
                     "Refused uploads must not create staging files")

        let streamedPayload = Data((0..<131_072).map { UInt8(($0 * 7) & 0xFF) })
        let uploadHead = "POST /upload?filename=LoopbackGame.gba HTTP/1.1\r\nHost: \(local)\r\nOrigin: http://\(local)\r\n\(paired)Content-Length: \(streamedPayload.count)\r\nConnection: close\r\n\r\n"
        var uploadChunks = [Data(uploadHead.utf8)]
        var sentPos = 0
        while sentPos < streamedPayload.count {
            let nextPos = min(streamedPayload.count, sentPos + 16_384)
            uploadChunks.append(Data(streamedPayload[sentPos..<nextPos]))
            sentPos = nextPos
        }
        let postResponse = try loopbackExchange(port: boundPort, chunks: uploadChunks)
        let postText = String(data: postResponse, encoding: .utf8) ?? ""
        precondition(postText.contains("HTTP/1.1 200 OK") && postText.contains("imported"),
                     "POST /upload must succeed: \(postText)")

        let savedUploads = recorded.snapshot()
        precondition(savedUploads.count == 1 && savedUploads[0].name == "LoopbackGame.gba" && savedUploads[0].data == streamedPayload,
                     "Streamed loopback upload must preserve exact filename and payload bytes")

        let deadline = Date().addingTimeInterval(2.0)
        while FileManager.default.fileExists(atPath: loopbackRoot.path) &&
              ((try? FileManager.default.contentsOfDirectory(atPath: loopbackRoot.path))?.isEmpty == false) &&
              Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        let leftover = (try? FileManager.default.contentsOfDirectory(atPath: loopbackRoot.path)) ?? []
        precondition(leftover.isEmpty, "Loopback staging directory must not leak temp directories")

        transport.stop()
        var probeAfterStop: Int32 = 0
        let stopDeadline = Date().addingTimeInterval(1.0)
        while probeAfterStop == 0 && Date() < stopDeadline {
            let checkFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            if checkFD >= 0 {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = boundPort.bigEndian
                addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
                probeAfterStop = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.connect(checkFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                Darwin.close(checkFD)
            }
            if probeAfterStop == 0 { Thread.sleep(forTimeInterval: 0.01) }
        }
        precondition(probeAfterStop != 0, "Stopped server must no longer accept connections")

        // 8. Source checks when running from repository root.
        if let plistData = try? Data(contentsOf: URL(fileURLWithPath: "App/Info.plist")),
           let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] {
            let desc = (plist["NSLocalNetworkUsageDescription"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            precondition(!desc.isEmpty, "App/Info.plist must include NSLocalNetworkUsageDescription")
            let bonjour = plist["NSBonjourServices"] as? [String] ?? []
            precondition(bonjour.contains("_http._tcp"), "App/Info.plist must include _http._tcp in NSBonjourServices")
        }
        if let serverSrc = try? String(contentsOfFile: "App/WiFiDropServer.swift", encoding: .utf8) {
            precondition(serverSrc.contains("didEnterBackgroundNotification"))
            precondition(serverSrc.contains("willEnterForegroundNotification"))
            precondition(serverSrc.contains("NWPathMonitor"))
            precondition(serverSrc.contains("isIdleTimerDisabled"))
            precondition(serverSrc.contains("localNetworkDenied"))
        }

        print("PASS: Wi-Fi Drop filename sanitization, streaming disk upload parser, loopback IPv4 HTTP server, cleanup, routing, save backup and lifecycle checks")
    }
}
