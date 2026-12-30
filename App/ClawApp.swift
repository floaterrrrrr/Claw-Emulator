// SPDX-License-Identifier: GPL-3.0-or-later
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if !CLAW_FRONTEND_FIXTURE
@main struct ClawApp: App {
    @UIApplicationDelegateAdaptor(ClawAppDelegate.self) private var appDelegate
    init() {
        ThreeDSDisplay.migrate(.standard)
        Claw3DSSetPredictiveShaderCaching(ThreeDSDisplay.predictiveCaching(in: .standard))
        // Left behind if Claw was closed while a backup was being shared.
        DiskStore.removeSaveExports()
    }
    var body: some Scene { WindowGroup { LibraryView().modifier(ClawStyle()) } }
}
#endif
struct SharedArchive: Identifiable { let id = UUID(); let url: URL }
struct GameLaunch: Identifiable {
    let id = UUID()
    let game: Game
    var slot: Int? = nil
    var skipAutoResume = false
}
private enum ImportTarget { case game, keys, cover(UUID) }
struct LibraryView: View {
    @StateObject private var library = Library()
    @State private var importing = false
    @State private var importTarget = ImportTarget.game
    @State private var launch: GameLaunch?
    @State private var pendingLoad: GameLaunch?
    @State private var deletingGame: Game?
    @State private var showingDeleteConfirmation = false
    @State private var archive: SharedArchive?
    @State private var exporting = false
    @State private var preparingLaunch = false
    @State private var saveRevision = 0
    @State private var resumeSlots: [UUID: Int] = [:]
    @State private var latestSaves: [UUID: SaveEntry] = [:]
    @State private var latestSavePreviews: [UUID: URL] = [:]
    @State private var saveTransfer = false
    @State private var pickingPhoto = false
    @State private var photoPickerTarget: UUID?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var fetchingBoxArt = false
    @State private var wifiDropPresented = false
    @AppStorage("onlineBoxArtEnabled") private var onlineBoxArtEnabled = false
    @AppStorage("claw.skinRevision") private var skinRevision = 0
    @AppStorage("automaticGraphicsProfile") private var automatic = true
    @AppStorage("cpuClock") private var cpuClock = 100
    @AppStorage("asyncShaderCompilation") private var asyncShaderCompilation = true
    private let store = SaveStateStore(directory: DiskStore.coreDirectory.appendingPathComponent("save_states"))
    var body: some View {
        ZStack {
            // Destroy the library subtree during gameplay. Its artwork, clock,
            // battery observation and animations cannot compete with the core.
            if launch == nil {
                ConsoleHomeView(games: library.games, busy: library.busy || preparingLaunch || saveTransfer, exporting: exporting,
                    notice: library.notice, resumeSlots: resumeSlots, saveRevision: saveRevision, store: store,
                    onImport: { openImport(.game) }, onWiFiDrop: { wifiDropPresented = true },
                    onImportKeys: { openImport(.keys) }, onExport: export,
                    onLaunch: { game, resume in
                        startGame(GameLaunch(game: game, slot: resume ? resumeSlots[game.id] : nil,
                                             skipAutoResume: !resume))
                    }, onLoad: { game, entry in
                        guard RetroAchievementsManager.shared.sessionPolicy(for: game.platform).allowsStateLoading else {
                            library.error = "Loading save states is \(RetroAchievementsSessionPolicy.blockedStatus.lowercased())."
                            return
                        }
                        pendingLoad = GameLaunch(game: game, slot: entry.slot)
                    },
                    onFavorite: { game in
                        Task { await library.update(id: game.id) { $0.favorite = !($0.favorite ?? false) } }
                    }, onCover: { openImport(.cover($0.id)) }, onRemoveCover: removeCover,
                    onDelete: { game in deletingGame = game; showingDeleteConfirmation = true },
                    onPickPhoto: { game in photoPickerTarget = game.id; pickingPhoto = true },
                    onResetCover: resetCover,
                    fetchingBoxArt: fetchingBoxArt,
                    onFetchBoxArt: { game in Task { await fetchSingleBoxArt(game) } },
                    onFetchMissingBoxArt: { Task { await fetchBoxArt(explicit: true) } },
                    latestSaves: latestSaves, latestSavePreviews: latestSavePreviews, onSavesChanged: {
                        saveRevision += 1
                        Task { await refreshLatest() }
                    }, onTransferActivity: { saveTransfer = $0 })
            } else { Color.black.ignoresSafeArea() }
        }
        .background(ClawPalette.background)
        .overlay(alignment: .bottom) {
            if launch == nil, let progress = library.importDisplay {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(progress.stage).font(.subheadline.weight(.semibold))
                        if let fraction = progress.fraction {
                            HStack(spacing: 10) {
                                ProgressView(value: fraction)
                                    .accessibilityValue("\(Int(fraction * 100)) percent")
                                Text("\(Int(fraction * 100))%")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 34, alignment: .trailing)
                                    .accessibilityHidden(true)
                            }
                        } else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
                        Text("Large games may take a few minutes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button { library.cancelArchiveImport() } label: {
                        Text("Cancel").font(.subheadline.weight(.medium)).frame(minWidth: 64, minHeight: 44)
                    }
                        .disabled(progress.cancelling)
                }
                .padding(16)
                .background(ClawPalette.card, in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(ClawPalette.border) }
                .padding(.horizontal, 18)
                .padding(.bottom, 78)
                .accessibilityIdentifier("archiveImportProgress")
            }
        }
        .modifier(AppIconSync(enabled: launch == nil && !preparingLaunch))
        .fileImporter(isPresented: $importing, allowedContentTypes: importTypes) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let error):
                library.error = "Could not open the file provider. In Google Drive, use Send a copy > Open in Claw, or save the ROM to On My iPhone first. (\(error.localizedDescription))"
            }
        }
        .photosPicker(isPresented: $pickingPhoto, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: pickingPhoto) { _, presented in
            if !presented && selectedPhotoItem == nil { photoPickerTarget = nil }
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item, let id = photoPickerTarget else { return }
            selectedPhotoItem = nil
            photoPickerTarget = nil
            importPhotoCover(item, gameID: id)
        }
        .background { ConsoleTouchMonitor().allowsHitTesting(false) }
        .fullScreenCover(item: $launch, onDismiss: {
            saveRevision += 1
            Task { await refreshLatest() }
            AppReviewPromptManager.shared.exitGameplay()
        }) { request in
            let display = ThreeDSDisplay.current()
            GameScreen(game: request.game,
                resolution: display.scale,
                cpuClock: automatic ? 100 : cpuClock, asyncShaders: asyncShaderCompilation,
                displayOptions: display.options,
                initialStateSlot: request.slot,
                onLoaded: { title in
                    Task {
                        await library.update(id: request.game.id) { game in
                            game.titleID = title; game.lastPlayed = Date()
                        }
                    }
                }, onPlaytime: { seconds in
                    Task {
                        await library.update(id: request.game.id) { game in
                            game.playedSeconds = ConsoleCatalog.seconds(game.playedSeconds) + seconds
                        }
                    }
                }, skipAutoResume: request.skipAutoResume, onExit: { launch = nil })
                .modifier(ClawStyle()).preferredColorScheme(.dark)
                .ignoresSafeArea(.container)
                .statusBarHidden(true).interactiveDismissDisabled()
        }
        .sheet(item: $archive) { ShareSheet(url: $0.url, onFinished: DiskStore.removeSaveExports) }
        .sheet(isPresented: $wifiDropPresented) {
            WiFiDropView { url, fileName in
                await handleWiFiDropFile(url: url, fileName: fileName)
            }
        }
        .confirmationDialog("Delete \(deletingGame.map { ConsoleCatalog.displayName($0.name) } ?? "game")?",
            isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
            if let game = deletingGame {
                Button("Delete ROM", role: .destructive) {
                    InterfaceHaptics.warning()
                    Task { await library.delete(id: game.id); await refreshLatest() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the game file from Claw. Save data and save states will stay on this device.")
        }
        .onChange(of: showingDeleteConfirmation) { _, shown in if !shown { deletingGame = nil } }
        .sheet(item: $pendingLoad) { request in
            ClawGamePrompt(title: "Load this save state?", message: "Claw will start the game and restore the selected snapshot.",
                confirmTitle: "Load", destructive: false, initialName: nil, onCancel: {}) { _ in
                startGame(request)
            }
        }
        .clawMessage("Could not complete that", message: $library.error)
        .task {
            ThreeDSDisplay.migrate(.standard)
            AppReviewPromptManager.shared.noteHomeVisible()
            RetroAchievementsManager.shared.restoreSessionIfAvailable()
            Task.detached(priority: .utility) {
                Claw3DSWarmMetalPipelines()
            }
            // Earlier builds cached remote covers. Remove them once without
            // blocking the library or the emulation thread.
            Task.detached(priority: .background) {
                let preference = "removedLegacyCoverCache"
                guard !UserDefaults.standard.bool(forKey: preference) else { return }
                let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("ClawCoverArt", isDirectory: true)
                do {
                    if FileManager.default.fileExists(atPath: cache.path) {
                        try FileManager.default.removeItem(at: cache)
                    }
                    UserDefaults.standard.set(true, forKey: preference)
                } catch { /* Retry on the next launch. */ }
            }
            await library.refreshIdentities()
            await refreshLatest()
            if onlineBoxArtEnabled {
                await fetchBoxArt(explicit: false)
            }
        }
        .onChange(of: onlineBoxArtEnabled) { _, enabled in
            guard enabled else { return }
            Task { await fetchBoxArt(explicit: false) }
        }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            importTarget = .game
            importFile(url)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            // Real pressure is different from a scene transition. Drop the
            // bounded decoded-image cache while retaining local artwork files.
            Task {
                await DiskArtwork.clearLibraryCache(memoryPressure: true)
            }
        }
    }
    private func startGame(_ request: GameLaunch) {
        guard !preparingLaunch, !saveTransfer, launch == nil else { return }
        LaunchTiming.shared.begin(gameID: request.game.id)
        Task.detached(priority: .utility) {
            await DiskArtwork.clearLibraryCache()
        }
        if UIApplication.shared.applicationState == .active {
            var request = request
            // Hardcore boots from the game's own save, never a snapshot.
            request.slot = RetroAchievementsManager.shared.sessionPolicy(for: request.game.platform)
                .launchSlot(request.slot)
            launch = request
        }
    }
    private var importTypes: [UTType] {
        switch importTarget {
        case .cover: return [.image]
        case .keys: return [.plainText]
        case .game: return (GameSystem.allCases.flatMap(\.extensions) + ["7z", "zip"] + ImportedSkin.packageExtensions)
                .compactMap { UTType(filenameExtension: $0) } + [.data, .archive]
        }
    }
    private func openImport(_ target: ImportTarget) { importTarget = target; importing = true }
    private func importFile(_ url: URL) {
        let target = importTarget
        Task {
            switch target {
            case .keys: await library.importFile(url, keys: true)
            case .game:
                // Files and share sheets enter through the same path as the library picker.
                if ImportedSkin.isPackage(url) {
                    do {
                        let skin = try await ImportedSkinStore.shared.importFile(url)
                        skinRevision += 1
                        library.notice = "Imported \(skin.name). Select it in Controls & skins for \(skin.system.shortTitle)."
                    } catch { library.error = error.localizedDescription }
                    return
                }
                await library.importFile(url, keys: false)
                if onlineBoxArtEnabled {
                    await fetchBoxArt(explicit: false)
                }
            case .cover(let id):
                var old: URL?
                do {
                    let stored = try await Task.detached(priority: .utility) {
                        try CoverImporter.storeImported(source: url, gameID: id)
                    }.value
                    let saved = await library.update(id: id) { game in
                        old = game.coverURL
                        game.coverFile = stored.file
                        game.accentRGB = stored.accentRGB ?? game.accentRGB
                        game.coverRemoved = false
                    }
                    let unused = saved ? old : DiskStore.coverDirectory.appendingPathComponent(stored.file)
                    if let unused {
                        _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: unused) }.value
                    }
                } catch { library.error = error.localizedDescription }
            }
            await refreshLatest()
        }
    }
    private func importPhotoCover(_ item: PhotosPickerItem, gameID id: UUID) {
        Task {
            var old: URL?
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let stored = try await Task.detached(priority: .utility) {
                    try CoverImporter.storeImage(data: data, gameID: id)
                }.value
                let saved = await library.update(id: id) { game in
                    old = game.coverURL
                    game.coverFile = stored.file
                    game.accentRGB = stored.accentRGB ?? game.accentRGB
                    game.coverRemoved = false
                }
                let unused = saved ? old : DiskStore.coverDirectory.appendingPathComponent(stored.file)
                if let unused {
                    _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: unused) }.value
                }
            } catch { library.error = error.localizedDescription }
            await refreshLatest()
        }
    }
    private func resetCover(_ game: Game) {
        Task {
            var old: URL?
            let saved = await library.update(id: game.id) { current in
                old = current.coverURL
                current.coverFile = nil
                current.coverRemoved = false
                current.accentRGB = nil
            }
            if saved, let old {
                _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: old) }.value
            }
            await library.refreshIdentities()
            await refreshLatest()
        }
    }
    private func fetchBoxArt(explicit: Bool) async {
        guard !fetchingBoxArt else { return }
        guard explicit || onlineBoxArtEnabled else { return }
        fetchingBoxArt = true
        defer { fetchingBoxArt = false }
        let batch = await OnlineBoxArtService.shared.fetchMissingCovers(for: library.games, explicit: explicit)
        if !batch.updates.isEmpty {
            await library.applyAutoCovers(batch.updates.map {
                (id: $0.id, file: $0.file, accentRGB: $0.accentRGB, clearRemoved: $0.clearRemoved)
            })
            if explicit {
                library.notice = "Updated box art for \(batch.updates.count) \(batch.updates.count == 1 ? "game" : "games")."
            }
        } else if explicit {
            if let error = batch.networkError {
                library.error = "Could not download box art: \(error)"
            } else if batch.attempted == 0 {
                library.notice = "All games already have full box art."
            } else {
                library.notice = "No additional retail box art matches were found."
            }
        }
    }
    private func fetchSingleBoxArt(_ game: Game) async {
        guard !fetchingBoxArt else { return }
        fetchingBoxArt = true
        defer { fetchingBoxArt = false }
        let result = await OnlineBoxArtService.shared.fetchSingleCover(for: game)
        if let update = result.update {
            var oldCustom: URL?
            let saved = await library.update(id: game.id) { current in
                oldCustom = current.coverURL
                current.coverFile = nil
                current.coverRemoved = false
                current.autoCoverFile = update.file
                if let rgb = update.accentRGB { current.accentRGB = rgb }
            }
            if saved, let oldCustom {
                _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: oldCustom) }.value
            }
            library.notice = "Box art updated for \(ConsoleCatalog.displayName(game.name))."
        } else if let message = result.message {
            library.notice = message
        }
    }
    private func removeCover(_ game: Game) {
        Task {
            var old: URL?
            let saved = await library.update(id: game.id) { current in
                old = current.coverURL
                current.coverFile = nil
                current.coverRemoved = true
            }
            if saved, let old {
                _ = await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: old) }.value
            }
            await refreshLatest()
        }
    }
    private func refreshLatest() async {
        var slots: [UUID: Int] = [:]
        var entries: [UUID: SaveEntry] = [:]
        var previews: [UUID: URL] = [:]
        for game in library.games {
            guard let title = game.titleID, let entry = try? await store.list(title: title).first else { continue }
            slots[game.id] = entry.slot
            entries[game.id] = entry
            if let preview = try? await store.preview(title: title, entry: entry) {
                previews[game.id] = preview
            }
        }
        resumeSlots = slots
        latestSaves = entries
        latestSavePreviews = previews
    }
    private func export() {
        guard !exporting else { return }
        exporting = true
        Task {
            do { archive = SharedArchive(url: try await Task.detached(priority: .utility) { try DiskStore.exportSaves() }.value) }
            catch {
                DiskStore.removeSaveExports()
                library.error = error.localizedDescription
            }
            exporting = false
        }
    }

    private func handleWiFiDropFile(url: URL, fileName: String) async -> WiFiDropImportOutcome {
        switch WiFiDropImportKind.classify(fileName: fileName) {
        case .rom, .archive:
            let beforeIDs = Set(library.games.map(\.id))
            library.error = nil
            library.notice = nil
            await library.importFile(url, keys: false)
            if let error = library.error {
                library.error = nil
                return WiFiDropImportOutcome(status: .failed, message: error)
            }
            if library.notice == "Import cancelled." {
                return WiFiDropImportOutcome(status: .skipped, message: "Import cancelled.")
            }
            await refreshLatest()
            if onlineBoxArtEnabled {
                await fetchBoxArt(explicit: false)
            }
            let added = library.games.first { !beforeIDs.contains($0.id) }
            let display = added.map { ConsoleCatalog.displayName($0.name) } ?? fileName
            return WiFiDropImportOutcome(status: .imported, message: "Added \(display) to your library.")

        case .skin:
            do {
                let skin = try await ImportedSkinStore.shared.importFile(url)
                skinRevision += 1
                library.notice = "Imported \(skin.name). Select it in Skins for \(skin.system.shortTitle)."
                return WiFiDropImportOutcome(status: .imported,
                    message: "Imported skin “\(skin.name)” for \(skin.system.shortTitle).")
            } catch {
                return WiFiDropImportOutcome(status: .failed, message: error.localizedDescription)
            }

        case .saveState:
            do {
                let header = try WiFiDropSaveMatcher.readSnapshotHeader(at: url)
                guard let game = WiFiDropSaveMatcher.matchSnapshotGame(header: header, games: library.games) else {
                    return WiFiDropImportOutcome(status: .failed,
                        message: "No matching game in your library for this save snapshot.")
                }
                _ = try await store.importSnapshot(from: url, title: header.titleID, core: header.core)
                saveRevision += 1
                await refreshLatest()
                return WiFiDropImportOutcome(status: .imported,
                    message: "Imported save snapshot for \(ConsoleCatalog.displayName(game.name)).")
            } catch {
                return WiFiDropImportOutcome(status: .failed, message: error.localizedDescription)
            }

        case .batterySave:
            switch WiFiDropSaveMatcher.matchBatterySaveGame(fileName: fileName, games: library.games) {
            case .matched(let game):
                do {
                    try await Task.detached(priority: .utility) {
                        try WiFiDropSaveMatcher.installBatterySave(from: url, for: game, coreDirectory: DiskStore.coreDirectory)
                    }.value
                    saveRevision += 1
                    await refreshLatest()
                    return WiFiDropImportOutcome(status: .imported,
                        message: "Imported battery save for \(ConsoleCatalog.displayName(game.name)) (existing save backed up if present).")
                } catch {
                    return WiFiDropImportOutcome(status: .failed, message: error.localizedDescription)
                }
            case .notFound:
                return WiFiDropImportOutcome(status: .failed,
                    message: "No matching game found for “\(fileName)”. Match the save filename to the game title.")
            case .ambiguous(let matches):
                let names = matches.prefix(2).map { ConsoleCatalog.displayName($0.name) }.joined(separator: ", ")
                return WiFiDropImportOutcome(status: .failed,
                    message: "Multiple games match “\(fileName)” (\(names)). Use a more specific filename.")
            }

        case .unsupported:
            let ext = URL(fileURLWithPath: fileName).pathExtension
            let label = ext.isEmpty ? "file" : ".\(ext)"
            return WiFiDropImportOutcome(status: .skipped, message: "Unsupported \(label) file skipped.")
        }
    }
}
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    /// Called once the file is no longer needed. Never called after AirDrop is
    /// chosen, because it can keep sending after the sheet has closed.
    var onFinished: (() -> Void)?
    final class Coordinator { var usedAirDrop = false }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        let coordinator = context.coordinator
        controller.completionWithItemsHandler = { activity, completed, _, _ in
            if activity == .airDrop { coordinator.usedAirDrop = true }
            // Backing out of one activity returns to the sheet, which still needs the file.
            guard !coordinator.usedAirDrop, completed || activity == nil else { return }
            onFinished?()
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
