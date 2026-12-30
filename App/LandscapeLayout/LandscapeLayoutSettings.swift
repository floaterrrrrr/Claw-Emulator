// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct LandscapeLayoutPickerSection: View {
    @Binding var preset: DualScreenLandscapePreset
    @Binding var swapShortcut: DualScreenSwapShortcut
    var showSwapAction: Bool = false
    var isSwapped: Bool = false
    var onSwapNow: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Landscape Layout").font(.subheadline.weight(.medium))
            ConsoleSegments(values: DualScreenLandscapePreset.allCases, selection: $preset) {
                $0.shortTitle
            }
            .accessibilityIdentifier("dualScreenLandscapePreset")
            Text(presetDescription)
                .font(.caption)
                .foregroundStyle(.secondary)

            if preset == .singleFullscreen {
                Divider()
                HStack {
                    Text("Swap screen shortcut")
                    Spacer(minLength: 8)
                    Picker("Swap screen shortcut", selection: $swapShortcut) {
                        ForEach(DualScreenSwapShortcut.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("dualScreenSwapShortcut")
                }
                Text("Press the selected controller stick button in Fullscreen mode to toggle Top and Bottom screens.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if showSwapAction {
                    Button {
                        onSwapNow()
                    } label: {
                        Label(isSwapped ? "Show Top Screen" : "Swap to Bottom Screen",
                              systemImage: "rectangle.2.swap")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("swapScreensNow")
                }
            }
        }
    }

    private var presetDescription: String {
        switch preset {
        case .sideBySide:
            return "Balanced dual screens side-by-side (3DS & DS)."
        case .hybrid:
            return "Full-height main screen on the left (~72%) with a compact touch screen on the right."
        case .singleFullscreen:
            return "Maximizes the active screen across landscape. Swap Top and Bottom on the fly with \(swapShortcut == .off ? "the Pause menu" : swapShortcut.shortTitle)."
        }
    }
}
