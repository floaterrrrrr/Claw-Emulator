// SPDX-License-Identifier: GPL-3.0-or-later
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

struct WiFiDropView: View {
    let onImportFile: WiFiDropServer.ImportHandler
    @StateObject private var server = WiFiDropServer()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.clawAccent) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedURL = false

    private var currentTheme: WiFiDropThemeSnapshot {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let hex: String
        if UIColor(accent).getRed(&r, green: &g, blue: &b, alpha: &a) {
            let ri = min(255, max(0, Int(round(r * 255))))
            let gi = min(255, max(0, Int(round(g * 255))))
            let bi = min(255, max(0, Int(round(b * 255))))
            hex = String(format: "#%02X%02X%02X", ri, gi, bi)
        } else {
            hex = "#FF8538"
        }
        let appearance: WiFiDropThemeSnapshot.Appearance = colorScheme == .light ? .light : .dark
        let model = UIDevice.current.model.trimmingCharacters(in: .whitespacesAndNewlines)
        return WiFiDropThemeSnapshot(
            accentHex: hex,
            appearance: appearance,
            deviceLabel: model.isEmpty ? "iPhone" : model
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    serverPanel
                    if let transfer = server.activeTransfer {
                        activeTransferCard(transfer)
                    }
                    feedSection
                }.padding(20)
            }
            .background { ConsoleBackdrop() }
            .toolbar(.hidden, for: .navigationBar)
        }
        .buttonStyle(ConsolePressStyle())
        .tint(accent)
        .onAppear { server.start(theme: currentTheme, onImport: onImportFile) }
        .onChange(of: currentTheme) { _, updated in server.updateTheme(updated) }
        .onDisappear { server.stop() }
        .presentationDragIndicator(.visible)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Wi-Fi Drop").font(.title2.bold())
                Text("Scan with your phone or open the address on any computer on the same Wi-Fi network.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44).consoleGlass()
            }
            .consoleFocusTarget { dismiss() }
            .accessibilityLabel("Close Wi-Fi Drop")
        }
    }

    @ViewBuilder private var serverPanel: some View {
        switch server.state {
        case .stopped, .starting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Starting…").font(.headline)
                Text("Binding IPv4 receiver and verifying local loopback readiness.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).padding(.vertical, 28).consolePanel()

        case .noWiFi:
            VStack(spacing: 14) {
                Image(systemName: "wifi.slash").font(.system(size: 36, weight: .medium)).foregroundStyle(accent)
                Text("Connect to Wi-Fi").font(.headline)
                Text("Your iPhone isn’t connected to a Wi-Fi network. Connect both devices to the same Wi-Fi network, then tap Retry.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Retry") { server.retry() }.buttonStyle(ClawPrimaryButton())
            }.frame(maxWidth: .infinity).padding(.vertical, 24).consolePanel()

        case .localNetworkDenied:
            VStack(spacing: 14) {
                Image(systemName: "network.slash").font(.system(size: 34, weight: .medium)).foregroundStyle(accent)
                Text("Local Network Access Required").font(.headline)
                Text("Enable Local Network permission for Claw in Settings so other devices on your Wi-Fi can connect.")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("Open Settings") {
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settingsURL)
                        }
                    }.buttonStyle(ClawPrimaryButton())
                    Button("Retry") { server.retry() }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .consoleGlass()
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 24).consolePanel()

        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 34, weight: .medium)).foregroundStyle(accent)
                Text("Could not start Wi-Fi Drop").font(.headline)
                Text(message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("Retry") { server.retry() }.buttonStyle(ClawPrimaryButton())
                    Button("Open Settings") {
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            openURL(settingsURL)
                        }
                    }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .consoleGlass()
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 24).consolePanel()

        case .running(let url):
            VStack(spacing: 16) {
                Label("Listening on \(url.absoluteString)", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                if let qr = WiFiDropQRGenerator.image(for: url.absoluteString) {
                    Image(uiImage: qr)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 196, height: 196)
                        .padding(14)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 20))
                        .accessibilityLabel("QR code for \(url.absoluteString)")
                        .accessibilityIdentifier("wifiDropQRCode")
                }
                VStack(spacing: 6) {
                    Text("Open in your browser").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(url.absoluteString)
                        .font(.system(.title3, design: .monospaced).weight(.semibold))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("wifiDropURL")
                    Text("Include the code after #. It changes each time you open Wi-Fi Drop.")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedURL = true
                    InterfaceHaptics.action()
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedURL = false
                    }
                } label: {
                    Label(copiedURL ? "Copied address" : "Copy address",
                          systemImage: copiedURL ? "checkmark" : "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }.buttonStyle(ClawPrimaryButton())
                    .accessibilityIdentifier("wifiDropCopyURL")

                Text("Accepts games (.3ds, .cia, .nds, .gba, .gb, .gbc, .nes, .zip, .7z), skins (.deltaskin, .manicskin), and saves (.cst, .sav, .srm).")
                    .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity).consolePanel()
        }
    }

    private func activeTransferCard(_ transfer: WiFiDropServer.ActiveTransfer) -> some View {
        let fraction = transfer.totalBytes > 0 ? min(1, Double(transfer.receivedBytes) / Double(transfer.totalBytes)) : 0
        let formatter = ByteCountFormatter()
        let receivedText = formatter.string(fromByteCount: transfer.receivedBytes)
        let totalText = formatter.string(fromByteCount: transfer.totalBytes)
        let speedText = formatter.string(fromByteCount: Int64(max(0, transfer.bytesPerSecond)))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(transfer.fileName).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("\(Int(fraction * 100))%").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(accent)
            }
            ProgressView(value: fraction)
            Text("\(receivedText) of \(totalText) · \(speedText)/s")
                .font(.caption).foregroundStyle(.secondary)
        }.consolePanel()
    }

    @ViewBuilder private var feedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Received files").font(.headline)
            if server.feed.isEmpty {
                Text("Keep this screen open while transferring. Imported games, skins, and saves appear here automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .consolePanel()
            } else {
                VStack(spacing: 8) {
                    ForEach(server.feed) { item in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: symbol(for: item.status))
                                .foregroundStyle(color(for: item.status))
                                .font(.body.weight(.semibold))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.fileName).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(item.message).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }.consolePanel()
                    }
                }
            }
        }
    }

    private func symbol(for status: WiFiDropImportOutcome.Status) -> String {
        switch status {
        case .imported: return "checkmark.circle.fill"
        case .skipped: return "exclamationmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func color(for status: WiFiDropImportOutcome.Status) -> Color {
        switch status {
        case .imported: return .green
        case .skipped: return .orange
        case .failed: return .red
        }
    }
}

private enum WiFiDropQRGenerator {
    static func image(for string: String) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
