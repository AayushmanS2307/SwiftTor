import SwiftUI
import AppKit
import os
import UniformTypeIdentifiers
import TorrentCore
import TorrentEngine

public struct CreateTorrentSheet: View {
    let manager: TorrentManager
    public init(manager: TorrentManager) { self.manager = manager }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var sourceURL: URL?
    @State private var trackersText: String = "udp://tracker.opentrackr.org:1337/announce"
    @State private var webSeedsText: String = ""
    @State private var comment: String = ""
    @State private var isPrivate: Bool = false
    @State private var statusMessage: String?
    @State private var statusIsError = false
    @State private var isCreating = false
    @State private var cancelFlag = OSAllocatedUnfairLock(initialState: false)

    public var body: some View {
        let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        VStack(alignment: .leading, spacing: 14) {
            Text("Create .torrent File")
                .font(.headline)

            Form {
                HStack(spacing: 8) {
                    Text("Source")
                        .foregroundStyle(colors.secondary)
                    Spacer()
                    Text(sourceURL?.path ?? "None selected")
                        .font(.caption)
                        .foregroundStyle(sourceURL == nil ? colors.secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { chooseSource() }
                        .fixedSize()
                }
                TextField("Trackers (one URL per line)", text: $trackersText, axis: .vertical)
                    .lineLimit(2...5)
                TextField("WebSeeds (optional, one URL per line)", text: $webSeedsText, axis: .vertical)
                    .lineLimit(1...3)
                TextField("Comment", text: $comment)
                Toggle("Private torrent (disables DHT, PEX, LSD — BEP 27)", isOn: $isPrivate)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(statusIsError ? colors.error : colors.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    cancelFlag.withLock { $0 = true }
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(isCreating ? "Hashing…" : "Create & Save…") {
                    createAndSave()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(sourceURL == nil || isCreating)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onDisappear {
            cancelFlag.withLock { $0 = true }
        }
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK {
            sourceURL = panel.url
        }
    }

    private func createAndSave() {
        guard let sourceURL else { return }
        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = "\(sourceURL.lastPathComponent).torrent"
        savePanel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        guard savePanel.runModal() == .OK, let outURL = savePanel.url else { return }

        let trackers = trackersText
            .split(whereSeparator: \.isNewline)
            .compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
        let webSeeds = webSeedsText
            .split(whereSeparator: \.isNewline)
            .compactMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }

        let opts = TorrentCreateOptions(
            trackers: trackers,
            webSeeds: webSeeds,
            comment: comment.isEmpty ? nil : comment,
            isPrivate: isPrivate
        )
        let flag = cancelFlag
        flag.withLock { $0 = false }
        isCreating = true
        statusIsError = false
        statusMessage = "Computing piece SHA-1 hashes…"

        Task.detached(priority: .userInitiated) {
            do {
                let meta = try TorrentCreator.create(from: sourceURL, options: opts)
                let cancelled = flag.withLock { $0 }
                guard !cancelled else { return }
                let bytes = meta.encodeTorrentFile()
                try bytes.write(to: outURL, options: .atomic)
                await MainActor.run {
                    guard !flag.withLock({ $0 }) else { return }
                    isCreating = false
                    statusIsError = false
                    statusMessage = "Saved \(outURL.lastPathComponent) (hash: \(meta.infoHash.hexString.prefix(12))…)"
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    guard !flag.withLock({ $0 }) else { return }
                    isCreating = false
                    statusIsError = true
                    statusMessage = "Error: \(error.localizedDescription)"
                }
            }
        }
    }
}
