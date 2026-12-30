// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

@main
struct ThreeDSCheatTests {
    static func main() throws {
        let sample = """
        \u{FEFF}[++Folder++]
        [Max Money]
        *citra_enabled
        *Sets money to 9999999
        00123456 0098967f
        {Multi line
        note}

        [Disabled Code]
        d3000000 08000000
        00000100 00000001
        d2000000 00000000

        [Bad Code]
        not a valid line
        [--]
        """
        let parsed = GatewayCheatParser.parse(sample)
        precondition(parsed.count == 2, "Expected 2 valid cheat entries, got \(parsed.count)")
        precondition(parsed[0].name == "Max Money" && parsed[0].isEnabled)
        precondition(parsed[0].codeLines == ["00123456 0098967F"])
        precondition(parsed[0].notes.contains("Sets money to 9999999") && parsed[0].notes.contains("Multi line"))
        precondition(parsed[1].name == "Disabled Code" && !parsed[1].isEnabled)
        precondition(parsed[1].codeLines.count == 3)

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("claw-cheats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let titleID: UInt64 = 0x000400000011C400
        try ThreeDSCheatStore.save(parsed, titleID: titleID, in: dir)
        let expectedURL = dir.appendingPathComponent("000400000011C400.txt")
        precondition(FileManager.default.fileExists(atPath: expectedURL.path),
                     "Cheat file must be saved by 16-char uppercase TitleID")

        let reloaded = ThreeDSCheatStore.load(titleID: titleID, in: dir)
        precondition(reloaded.count == 2 && reloaded[0].isEnabled && !reloaded[1].isEnabled)
        let hasActive1 = ThreeDSCheatStore.hasActiveCheats(titleID: titleID, in: dir)
        precondition(hasActive1, "hasActiveCheats must be true when at least one cheat is enabled")

        let imported = try ThreeDSCheatStore.importText("""
        [Infinite HP]
        *citra_enabled
        00555555 000003E7
        """, titleID: titleID, in: dir)
        precondition(imported.count == 3 && imported[2].name == "Infinite HP" && imported[2].isEnabled)

        var disabledAll = imported
        for i in disabledAll.indices { disabledAll[i].isEnabled = false }
        try ThreeDSCheatStore.save(disabledAll, titleID: titleID, in: dir)
        let hasActive2 = ThreeDSCheatStore.hasActiveCheats(titleID: titleID, in: dir)
        precondition(!hasActive2, "hasActiveCheats must be false when all cheats are disabled")

        if let gameUtilities = try? String(contentsOfFile: "App/GameUtilitiesOverlay.swift", encoding: .utf8),
           let clawCore = try? String(contentsOfFile: "Native/ClawCore.mm", encoding: .utf8),
           let gpuCpp = try? String(contentsOfFile: "ThirdParty/Cytrus/video_core/gpu.cpp", encoding: .utf8),
           let cheatsCpp = try? String(contentsOfFile: "ThirdParty/Cytrus/core/cheats/cheats.cpp", encoding: .utf8) {
            precondition(gameUtilities.contains("private(set) var hasActiveCheats") &&
                         gameUtilities.contains("CheatsOverlayView("),
                         "GameUtilitiesOverlay must expose read-only hasActiveCheats and CheatsOverlayView")
            precondition(gpuCpp.contains("impl->system.CheatEngine().ApplyFrame()") &&
                         !clawCore.contains("ApplyFrame()") &&
                         clawCore.contains("Claw3DSHasActiveCheats()"),
                         "Cheats must run once per frame from VBlank, not from every scheduler slice")
            precondition(cheatsCpp.contains("ReloadCheatFile") && cheatsCpp.contains("HasActiveCheats"),
                         "Cytrus CheatEngine must support reload and active check")
        }

        print("PASS: 3DS Gateway/Citra cheat parser, per-Title-ID storage, active check, and bridge hooks")
    }
}
