// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

// Immutable decoded images can safely cross the decoding actor boundary.
private struct DecodedArtwork: @unchecked Sendable { let image: UIImage }
private let artworkMemoryTrimmed = Notification.Name("ClawArtworkMemoryTrimmed")
private actor ArtworkCache {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSString, UIImage>()
    private var maximumPixels = 900
    init() { cache.totalCostLimit = 24 * 1024 * 1024; cache.countLimit = 48 }
    func load(_ url: URL, key: String) -> DecodedArtwork? {
        guard !Task.isCancelled else { return nil }
        if let image = cache.object(forKey: key as NSString) { return DecodedArtwork(image: image) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
                kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        guard !Task.isCancelled else { return nil }
        cache.setObject(image, forKey: key as NSString, cost: cg.bytesPerRow * cg.height)
        return DecodedArtwork(image: image)
    }
    func clear(memoryPressure: Bool) {
        cache.removeAllObjects()
        // Rebuild visible thumbnails at a smaller size after real pressure.
        // Gameplay handoff starts a fresh library image budget later.
        maximumPixels = memoryPressure ? 450 : 900
    }
}
struct DiskArtwork: View {
    static func clearLibraryCache(memoryPressure: Bool = false) async {
        await ArtworkCache.shared.clear(memoryPressure: memoryPressure)
        if memoryPressure {
            await MainActor.run { NotificationCenter.default.post(name: artworkMemoryTrimmed, object: nil) }
        }
    }
    let url: URL?
    var revision = ""
    var fill = true
    var crispIcon = false
    var boxBackdrop = false
    @State private var image: UIImage?
    @State private var loadedKey: String?
    @State private var visible = false
    @State private var reload = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var key: String { (url?.path ?? "") + revision }
    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if !crispIcon { ClawPalette.card }
                if let image {
                    if boxBackdrop && !fill {
                        Image(uiImage: image).resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .blur(radius: 18)
                            .opacity(0.42)
                            .clipped()
                            .overlay(Color.black.opacity(0.28))
                        Image(uiImage: image).resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: max(5, min(12, geometry.size.width * 0.05)),
                                                      style: .continuous))
                            .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
                            .padding(geometry.size.width >= 96 ? 6 : 2)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .id(loadedKey).transition(.opacity)
                    } else {
                        Image(uiImage: image).resizable()
                            .interpolation(crispIcon ? .none : .medium)
                            .aspectRatio(contentMode: fill ? .fill : .fit)
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                            .id(loadedKey).transition(.opacity)
                    }
                } else {
                    Image(systemName: "gamecontroller").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
        }
        .task(id: "\(key)-\(reload)") {
            guard let url else { releaseImage(); return }
            guard loadedKey != key || image == nil else { return }
            // Keep the previous bitmap on screen while the replacement decodes.
            // Clearing it here produced a visible placeholder flash whenever a
            // cover view was recycled or briefly covered by a sheet.
            let value = await ArtworkCache.shared.load(url, key: key)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                image = value?.image
                loadedKey = key
            }
        }
        .onAppear { visible = true }
        .onDisappear {
            visible = false
            releaseIfOffscreen(active: scenePhase == .active)
        }
        .onChange(of: scenePhase) { _, phase in
            releaseIfOffscreen(active: phase == .active)
        }
        .onReceive(NotificationCenter.default.publisher(for: artworkMemoryTrimmed)) { _ in
            releaseImage()
            if visible { reload &+= 1 }
        }
    }
    private func releaseIfOffscreen(active: Bool) {
        if CoverArtLifecycle.shouldReleaseImage(visible: visible, active: active) { releaseImage() }
    }
    private func releaseImage() {
        image = nil
        loadedKey = nil
    }
}

extension Game {
    var autoCoverURL: URL? {
        autoCoverFile.map { DiskStore.autoCoverDirectory.appendingPathComponent($0) }
    }
    var isAutoCartridgeIcon: Bool {
        autoCoverFile?.hasSuffix("-icon.png") == true || coverFile?.hasSuffix("-icon.png") == true
    }
    var hasFullCoverArtwork: Bool {
        (coverURL != nil && coverFile?.hasSuffix("-icon.png") != true)
            || (coverRemoved != true && autoCoverURL != nil && autoCoverFile?.hasSuffix("-icon.png") != true)
    }
}

// Use artwork supplied by the player, opt-in downloaded retail box art, local
// sidecars, embedded cartridge headers, save previews, or a console card badge.
struct GameCoverArtwork: View {
    let game: Game
    var fill = true
    var previewURL: URL? = nil
    @Environment(\.clawAccent) private var accent
    private var resolvedAccent: Color {
        guard let rgb = game.accentRGB else { return accent }
        return Color(red: Double((rgb >> 16) & 0xFF) / 255.0,
                     green: Double((rgb >> 8) & 0xFF) / 255.0,
                     blue: Double(rgb & 0xFF) / 255.0)
    }
    var body: some View {
        Group {
            if let url = game.coverURL, game.coverFile?.hasSuffix("-icon.png") != true {
                DiskArtwork(url: url, fill: fill, boxBackdrop: !fill)
            } else if game.coverRemoved != true,
                      let autoURL = (game.autoCoverURL ?? (game.coverFile?.hasSuffix("-icon.png") == true ? game.coverURL : nil)) {
                if game.isAutoCartridgeIcon {
                    GeometryReader { geometry in
                        let w = geometry.size.width
                        ZStack {
                            LinearGradient(colors: [resolvedAccent.opacity(0.32), ClawPalette.card, Color.black.opacity(0.85)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing)
                            RoundedRectangle(cornerRadius: max(6, w * 0.08))
                                .strokeBorder(resolvedAccent.opacity(0.35), lineWidth: 1)
                                .padding(max(2, w * 0.04))
                            VStack(spacing: max(4, w * 0.05)) {
                                DiskArtwork(url: autoURL, fill: false, crispIcon: true)
                                    .frame(width: max(22, w * 0.48), height: max(22, w * 0.48))
                                    .clipShape(RoundedRectangle(cornerRadius: max(5, w * 0.07)))
                                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                                if w >= 96 {
                                    Text(ConsoleCatalog.displayName(game.name))
                                        .font(.caption.weight(.semibold)).lineLimit(2)
                                        .multilineTextAlignment(.center)
                                        .foregroundStyle(.white.opacity(0.92))
                                    Text(game.platform.shortTitle)
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 8).padding(.vertical, 2)
                                        .background(resolvedAccent.opacity(0.24), in: Capsule())
                                        .foregroundStyle(resolvedAccent)
                                }
                            }.padding(max(4, w * 0.07))
                        }
                    }
                } else {
                    DiskArtwork(url: autoURL, fill: fill, boxBackdrop: !fill)
                }
            } else if game.coverRemoved != true, let previewURL {
                ZStack(alignment: .bottomLeading) {
                    DiskArtwork(url: previewURL, fill: true)
                    LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                    Text(game.platform.shortTitle)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.6), in: Capsule())
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(6)
                }
            } else {
                GeometryReader { geometry in
                    ZStack {
                        LinearGradient(colors: [resolvedAccent.opacity(0.24), ClawPalette.card],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        VStack(spacing: 10) {
                            ConsoleSystemIcon(system: game.platform)
                                .frame(width: max(20, min(46, geometry.size.width * 0.25)),
                                       height: max(16, min(37, geometry.size.width * 0.20)))
                            if geometry.size.width >= 100 {
                                Text(ConsoleCatalog.displayName(game.name)).font(.caption.weight(.semibold)).lineLimit(3)
                                    .multilineTextAlignment(.center)
                            }
                            Text(game.platform.shortTitle).font(.caption2.weight(.bold))
                        }.padding(12).foregroundStyle(resolvedAccent)
                    }
                }
            }
        }
    }
}
enum CoverImporter {
    private static let maximumCoverPixels = 1024

    static func store(source: URL, gameID: UUID) throws -> String {
        try storeImported(source: source, gameID: gameID).file
    }

    static func storeImported(source: URL, gameID: UUID) throws -> (file: String, accentRGB: UInt32?) {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        guard let input = CGImageSourceCreateWithURL(source as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try writeJPEG(from: input, gameID: gameID, directory: DiskStore.coverDirectory,
                             suffix: UUID().uuidString)
    }

    static func storeImage(data: Data, gameID: UUID) throws -> (file: String, accentRGB: UInt32?) {
        guard !data.isEmpty,
              let input = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try writeJPEG(from: input, gameID: gameID, directory: DiskStore.coverDirectory,
                             suffix: UUID().uuidString)
    }

    static func storeAutoBoxArt(data: Data, gameID: UUID) throws -> (file: String, accentRGB: UInt32?) {
        guard !data.isEmpty,
              let input = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try writeJPEG(from: input, gameID: gameID, directory: DiskStore.autoCoverDirectory,
                             suffix: "boxart")
    }

    private static func writeJPEG(from input: CGImageSource, gameID: UUID, directory: URL,
                                  suffix: String) throws -> (file: String, accentRGB: UInt32?) {
        guard let cg = CGImageSourceCreateThumbnailAtIndex(input, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumCoverPixels] as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try DiskStore.prepare()
        let name = "\(gameID.uuidString)-\(suffix).jpg"
        let url = directory.appendingPathComponent(name)
        guard let data = CFDataCreateMutable(nil, 0),
              let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(target, cg, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(target), let bytes = CFDataGetBytePtr(data) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try Data(bytes: bytes, count: CFDataGetLength(data)).write(to: url, options: .atomic)
        if directory == DiskStore.autoCoverDirectory {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var stored = url
            try? stored.setResourceValues(values)
        }
        return (name, accentRGB(of: cg))
    }
}

extension CoverImporter {
    static func autoCover(for game: Game) -> (file: String, accentRGB: UInt32?)? {
        if let sidecar = detectSidecar(for: game) { return sidecar }
        return embeddedAutoIcon(from: game.url, gameID: game.id)
    }

    static func detectSidecar(for game: Game) -> (file: String, accentRGB: UInt32?)? {
        let extensions = ["png", "jpg", "jpeg", "webp"]
        let romBase = game.url.deletingPathExtension().lastPathComponent
        let cleanBase = game.name
        let candidateBases = Array(Set([cleanBase, romBase])).filter {
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\\")
        }
        let searchDirectories = [game.url.deletingLastPathComponent(), DiskStore.coverDirectory]
        for directory in searchDirectories {
            for base in candidateBases {
                for ext in extensions {
                    let candidate = directory.appendingPathComponent("\(base).\(ext)")
                    guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                          values.isRegularFile == true, values.isSymbolicLink != true,
                          let input = CGImageSourceCreateWithURL(candidate as CFURL, nil),
                          let stored = try? writeJPEG(from: input, gameID: game.id,
                                                      directory: DiskStore.autoCoverDirectory, suffix: "sidecar") else {
                        continue
                    }
                    return stored
                }
            }
        }
        return nil
    }

    static func embeddedAutoIcon(from url: URL, gameID: UUID) -> (file: String, accentRGB: UInt32?)? {
        guard let icon = try? GameFileIdentity.embeddedIconData(at: url),
              let name = writeIconPNG(rgba: icon.rgba, width: icon.width, height: icon.height,
                                      directory: DiskStore.autoCoverDirectory, gameID: gameID) else {
            return nil
        }
        let accent = GameFileIdentity.dominantAccentRGB(rgba: icon.rgba, width: icon.width, height: icon.height)
        return (name, accent)
    }

    static func embeddedIcon(from url: URL, gameID: UUID) -> String? {
        guard let icon = try? GameFileIdentity.embeddedIconData(at: url) else { return nil }
        return writeIconPNG(rgba: icon.rgba, width: icon.width, height: icon.height,
                            directory: DiskStore.coverDirectory, gameID: gameID)
    }

    static func accentRGB(at url: URL) -> UInt32? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 48] as CFDictionary) else {
            return nil
        }
        return accentRGB(of: cg)
    }

    private static func accentRGB(of cg: CGImage) -> UInt32? {
        let width = min(48, max(1, cg.width)), height = min(48, max(1, cg.height))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &rgba, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return GameFileIdentity.dominantAccentRGB(rgba: Data(rgba), width: width, height: height)
    }

    private static func writeIconPNG(rgba: Data, width: Int, height: Int, directory: URL, gameID: UUID) -> String? {
        guard width > 0, height > 0, rgba.count == width * height * 4,
              let provider = CGDataProvider(data: rgba as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            return nil
        }
        do {
            try DiskStore.prepare()
            let name = "\(gameID.uuidString)-icon.png"
            let url = directory.appendingPathComponent(name)
            guard let bytes = CFDataCreateMutable(nil, 0),
                  let output = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
                return nil
            }
            CGImageDestinationAddImage(output, cg, nil)
            guard CGImageDestinationFinalize(output), let pointer = CFDataGetBytePtr(bytes) else { return nil }
            try Data(bytes: pointer, count: CFDataGetLength(bytes)).write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var stored = url
            try? stored.setResourceValues(values)
            return name
        } catch { return nil }
    }
}

struct BoxArtCoverUpdate: Sendable {
    let id: UUID
    let file: String
    let accentRGB: UInt32?
    let clearRemoved: Bool
}

struct BoxArtBatchResult: Sendable {
    let updates: [BoxArtCoverUpdate]
    let attempted: Int
    let networkError: String?
}

// Opt-in on-device cover downloader using Libretro's public Named_Boxarts
// index with automatic GitHub libretro-thumbnails fallback. Never runs unless
// explicitly enabled by preference or user button tap.
actor OnlineBoxArtService {
    static let shared = OnlineBoxArtService()
    private static let indexRefreshInterval: TimeInterval = 7 * 24 * 60 * 60
    private static let retryCooldown: TimeInterval = 60 * 60
    private static let maxConcurrentDownloads = 3
    private static let maxIndexBytes = 24 * 1024 * 1024
    private static let maxImageBytes = 16 * 1024 * 1024

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 25
        config.waitsForConnectivity = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    private var memoryIndices: [GameSystem: [String]] = [:]
    private var indexTasks: [GameSystem: Task<[String], Error>] = [:]
    private var failedCooldown: [UUID: Date] = [:]

    static var isAutoEnabled: Bool {
        UserDefaults.standard.bool(forKey: "onlineBoxArtEnabled")
    }

    func fetchMissingCovers(for games: [Game], explicit: Bool) async -> BoxArtBatchResult {
        guard explicit || Self.isAutoEnabled else {
            return BoxArtBatchResult(updates: [], attempted: 0, networkError: nil)
        }
        let now = Date()
        let targets = games.filter { game in
            let hasUserCustomCover = game.coverFile != nil && game.coverFile?.hasSuffix("-icon.png") != true
            guard !hasUserCustomCover, game.coverRemoved != true, !game.hasFullCoverArtwork else {
                return false
            }
            if !explicit, let blockedUntil = failedCooldown[game.id], blockedUntil > now {
                return false
            }
            return true
        }
        guard !targets.isEmpty else {
            return BoxArtBatchResult(updates: [], attempted: 0, networkError: nil)
        }

        let systems = Array(Set(targets.map(\.platform)))
        var loadedIndices: [GameSystem: [String]] = [:]
        var firstError: String?
        for system in systems {
            do {
                loadedIndices[system] = try await index(for: system)
            } catch {
                if firstError == nil { firstError = error.localizedDescription }
            }
        }

        var updates: [BoxArtCoverUpdate] = []
        let urlSession = session
        await withTaskGroup(of: (UUID, BoxArtCoverUpdate?).self) { group in
            var pending = 0
            for game in targets {
                guard let filenames = loadedIndices[game.platform], !filenames.isEmpty else { continue }
                if pending >= Self.maxConcurrentDownloads {
                    if let (id, result) = await group.next() {
                        pending -= 1
                        if let result {
                            updates.append(result)
                            failedCooldown.removeValue(forKey: id)
                        } else {
                            failedCooldown[id] = Date().addingTimeInterval(Self.retryCooldown)
                        }
                    }
                }
                pending += 1
                group.addTask {
                    let result = await Self.resolveAndDownload(game: game, index: filenames,
                                                               clearRemoved: false, session: urlSession)
                    return (game.id, result)
                }
            }
            for await (id, result) in group {
                if let result {
                    updates.append(result)
                    failedCooldown.removeValue(forKey: id)
                } else {
                    failedCooldown[id] = Date().addingTimeInterval(Self.retryCooldown)
                }
            }
        }
        return BoxArtBatchResult(updates: updates, attempted: targets.count,
                                 networkError: updates.isEmpty ? firstError : nil)
    }

    func fetchSingleCover(for game: Game) async -> (update: BoxArtCoverUpdate?, message: String?) {
        do {
            let filenames = try await index(for: game.platform)
            guard !filenames.isEmpty else {
                return (nil, "Box art index was unavailable for \(game.platform.shortTitle).")
            }
            guard let update = await Self.resolveAndDownload(game: game, index: filenames,
                                                             clearRemoved: true, session: session) else {
                failedCooldown[game.id] = Date().addingTimeInterval(Self.retryCooldown)
                return (nil, "No matching retail box art was found for \(ConsoleCatalog.displayName(game.name)).")
            }
            failedCooldown.removeValue(forKey: game.id)
            return (update, nil)
        } catch {
            return (nil, "Could not download box art: \(error.localizedDescription)")
        }
    }

    private func index(for system: GameSystem) async throws -> [String] {
        if let cached = memoryIndices[system], !cached.isEmpty {
            return cached
        }
        if let disk = Self.readCachedIndex(for: system) {
            memoryIndices[system] = disk
            return disk
        }
        if let ongoing = indexTasks[system] {
            return try await ongoing.value
        }
        let urlSession = session
        let task = Task<[String], Error> {
            let names = try await Self.downloadSystemIndex(for: system, session: urlSession)
            Self.writeCachedIndex(names, for: system)
            return names
        }
        indexTasks[system] = task
        do {
            let resolved = try await task.value
            indexTasks.removeValue(forKey: system)
            memoryIndices[system] = resolved
            return resolved
        } catch {
            indexTasks.removeValue(forKey: system)
            throw error
        }
    }

    private static func indexURL(for system: GameSystem) -> URL {
        DiskStore.coverIndexDirectory.appendingPathComponent("\(system.libretroRepoName).json")
    }

    private static func readCachedIndex(for system: GameSystem) -> [String]? {
        let url = indexURL(for: system)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modified = attributes[.modificationDate] as? Date,
              Date().timeIntervalSince(modified) < indexRefreshInterval,
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([String].self, from: data),
              !list.isEmpty else {
            return nil
        }
        return list
    }

    private static func writeCachedIndex(_ names: [String], for system: GameSystem) {
        guard !names.isEmpty else { return }
        do {
            try DiskStore.prepare()
            let url = indexURL(for: system)
            let encoded = try JSONEncoder().encode(names)
            try encoded.write(to: url, options: .atomic)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var stored = url
            try? stored.setResourceValues(values)
        } catch { /* Best-effort cache. */ }
    }

    private static func resolveAndDownload(game: Game, index: [String], clearRemoved: Bool,
                                           session: URLSession) async -> BoxArtCoverUpdate? {
        let romBase = game.url.deletingPathExtension().lastPathComponent
        var queries: [String] = []
        if !game.name.isEmpty { queries.append(game.name) }
        if !romBase.isEmpty && romBase != game.name { queries.append(romBase) }
        if let embedded = game.embeddedTitle, !embedded.isEmpty { queries.append(embedded) }
        guard let matched = BoxArtMatcher.bestMatch(queries: queries, in: index) else {
            return nil
        }
        let candidates = BoxArtMatcher.libretroBoxArtURLs(system: game.platform, filename: matched)

        for url in candidates {
            guard !Task.isCancelled else { return nil }
            guard let data = try? await httpData(from: url, session: session, maxBytes: maxImageBytes),
                  let stored = try? CoverImporter.storeAutoBoxArt(data: data, gameID: game.id) else {
                continue
            }
            return BoxArtCoverUpdate(id: game.id, file: stored.file,
                                     accentRGB: stored.accentRGB, clearRemoved: clearRemoved)
        }
        return nil
    }

    private static func downloadSystemIndex(for system: GameSystem, session: URLSession) async throws -> [String] {
        let encodedSystem = BoxArtMatcher.urlEncodedPathComponent(system.libretroDirectory)
        if let primaryURL = URL(string: "https://thumbnails.libretro.com/\(encodedSystem)/Named_Boxarts/"),
           let htmlData = try? await httpData(from: primaryURL, session: session, maxBytes: maxIndexBytes),
           let html = String(data: htmlData, encoding: .utf8) ?? String(data: htmlData, encoding: .isoLatin1) {
            let parsed = BoxArtMatcher.parseHTMLDirectoryIndex(html)
            if !parsed.isEmpty { return parsed }
        }
        return try await fetchGitHubTreeIndex(repo: system.libretroRepoName, session: session)
    }

    private struct GitHubTreeResponse: Decodable {
        struct Entry: Decodable {
            let path: String
            let type: String
            let url: String?
        }
        let tree: [Entry]
    }

    private static func fetchGitHubTreeIndex(repo: String, session: URLSession) async throws -> [String] {
        guard let rootURL = URL(string: "https://api.github.com/repos/libretro-thumbnails/\(repo)/git/trees/master") else {
            throw URLError(.badURL)
        }
        let rootData = try await httpData(from: rootURL, session: session, maxBytes: maxIndexBytes)
        let rootTree = try JSONDecoder().decode(GitHubTreeResponse.self, from: rootData)
        guard let boxarts = rootTree.tree.first(where: { $0.path == "Named_Boxarts" && $0.type == "tree" }),
              let treeURLString = boxarts.url,
              let treeURL = URL(string: treeURLString) else {
            throw CocoaError(.fileReadUnknown)
        }
        let subtreeData = try await httpData(from: treeURL, session: session, maxBytes: maxIndexBytes)
        let subtree = try JSONDecoder().decode(GitHubTreeResponse.self, from: subtreeData)
        return subtree.tree
            .filter { $0.type == "blob" && $0.path.lowercased().hasSuffix(".png") }
            .map(\.path)
    }

    private static func httpData(from url: URL, session: URLSession, maxBytes: Int) async throws -> Data {
        var request = URLRequest(url: url)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let userAgent = version.map { "Claw-Emulator/\($0)" } ?? "Claw-Emulator"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              !data.isEmpty, data.count <= maxBytes else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
