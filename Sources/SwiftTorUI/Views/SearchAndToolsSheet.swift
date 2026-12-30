import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TorrentCore
import TorrentEngine

/// Unified ecosystem workbench: Prowlarr/Jackett search, segmented HTTP/Metalink direct
/// downloads, TorBox/Real-Debrid instant cache check, zero-space APFS cross-seed matcher,
/// declarative config backup/restore, and public tracker list auto-fetch.
public struct EcosystemToolsSheet: View {
    let manager: TorrentManager
    public init(manager: TorrentManager) { self.manager = manager }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var selectedTab = 0
    @State private var searchText = ""
    @State private var directURLText = ""
    @State private var debridHashText = ""
    @State private var showCrossSeedImporter = false
    @State private var showConfigImporter = false
    @State private var exportedYAMLPreview: String? = nil

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Search, Cloud & Ecosystem Tools", systemImage: "puzzlepiece.extension")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            if let banner = manager.lastStatusBanner {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.tint)
                    Text(banner)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button { manager.lastStatusBanner = nil } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            Picker("", selection: $selectedTab) {
                Text("Indexer Search").tag(0)
                Text("Direct & Metalink").tag(1)
                Text("Cloud Debrid").tag(2)
                Text("Cross-Seed & Config").tag(3)
            }
            .pickerStyle(.segmented)

            Group {
                switch selectedTab {
                case 0: indexerTab
                case 1: directDownloadTab
                case 2: debridTab
                default: crossSeedAndConfigTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(16)
        .frame(minWidth: 640, idealWidth: 740, minHeight: 460, idealHeight: 540)
        .fileImporter(
            isPresented: $showCrossSeedImporter,
            allowedContentTypes: [UTType(filenameExtension: "torrent") ?? .data]
        ) { result in
            if case .success(let url) = result {
                manager.crossSeedFromTorrentFile(at: url)
            }
        }
        .fileImporter(
            isPresented: $showConfigImporter,
            allowedContentTypes: [.json]
        ) { result in
            if case .success(let url) = result, let data = try? Data(contentsOf: url) {
                manager.importConfigJSON(data)
            }
        }
    }

    // MARK: - 1. Prowlarr / Jackett API Search

    private var indexerTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("Search Prowlarr / Jackett indexers…", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { manager.searchIndexers(query: searchText) }
                Button("Search") { manager.searchIndexers(query: searchText) }
                    .disabled(searchText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if manager.settings.prowlarrURL.isEmpty {
                Text("Tip: Configure your Prowlarr or Jackett URL & API key in Settings → Automation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if manager.indexerResults.isEmpty {
                ContentUnavailableView(
                    "No Search Results",
                    systemImage: "magnifyingglass",
                    description: Text("Query your configured Prowlarr or Jackett instance to add magnets in one click.")
                )
            } else {
                List(manager.indexerResults) { res in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(res.title).font(.callout.weight(.medium)).lineLimit(1)
                            Text("\(res.indexer) • \(TorFormat.bytes(res.sizeBytes)) • S:\(res.seeders) L:\(res.leechers)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Add") {
                            if res.downloadURL.lowercased().hasPrefix("magnet:?") {
                                manager.addMagnet(urlString: res.downloadURL)
                            } else {
                                manager.enqueueDirectDownload(urlString: res.downloadURL)
                            }
                        }
                        .controlSize(.small)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - 2. Multi-Protocol HTTP/HTTPS/FTP/Metalink Direct Downloads

    private var directDownloadTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("https://example.com/file.iso (segmented Range download)", text: $directURLText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        manager.enqueueDirectDownload(urlString: directURLText)
                        directURLText = ""
                    }
                Button("Download") {
                    manager.enqueueDirectDownload(urlString: directURLText)
                    directURLText = ""
                }
                .disabled(directURLText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Downloads files using 4 parallel HTTP Range segments when supported by the server (aria2 / Motrix-style).")
                .font(.caption)
                .foregroundStyle(.secondary)
            if manager.directDownloads.isEmpty {
                ContentUnavailableView("No Direct Downloads", systemImage: "arrow.down.to.line")
            } else {
                List(manager.directDownloads) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.fileName).font(.callout.weight(.medium)).lineLimit(1)
                            Spacer()
                            Text(item.status).font(.caption2).foregroundStyle(.secondary)
                        }
                        ProgressView(value: item.progress)
                        Text("\(TorFormat.bytes(item.downloadedBytes)) / \(TorFormat.bytes(item.totalBytes))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    // MARK: - 3. Cloud Debrid Instant Cache Check

    private var debridTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Provider: \(manager.settings.debridProvider.label) (configure API key in Settings → Automation)")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                TextField("40-char SHA-1 info-hash hex…", text: $debridHashText)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                Button("Check Cache") {
                    manager.checkCloudDebrid(infoHashHex: debridHashText)
                }
                .disabled(debridHashText.trimmingCharacters(in: .whitespaces).count < 32)
            }
            if let selected = manager.selectedTorrent {
                Button("Use Selected Torrent Hash (\(selected.name))") {
                    debridHashText = selected.id.hexString
                }
                .controlSize(.small)
            }
            if let status = manager.lastDebridStatus {
                let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
                HStack(spacing: 8) {
                    Image(systemName: status.isCached ? "checkmark.seal.fill" : "clock.badge.questionmark")
                        .foregroundStyle(status.isCached ? colors.upload : colors.warning)
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status.provider.label).font(.callout.weight(.semibold))
                        Text(status.message).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(10)
                .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)
            }
            Spacer()
        }
    }

    // MARK: - 4. Cross-Seed, Trackers, Declarative Config & iCloud Sync

    private var crossSeedAndConfigTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Zero-Space Cross-Seed (APFS clonefile)")
                        .font(.subheadline.weight(.semibold))
                    Text("Match a new .torrent from another tracker against completed library files and clone them via APFS copy-on-write (zero extra disk blocks).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Choose .torrent to Cross-Seed…") {
                        showCrossSeedImporter = true
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Auto-Fetch Public Tracker List")
                        .font(.subheadline.weight(.semibold))
                    Text(manager.settings.trackerListURL)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Fetch & Merge Best Trackers Now") {
                        manager.fetchPublicTrackers()
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Declarative Config & iCloud Sync")
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 8) {
                        Button("Export JSON…") { saveConfigJSON() }
                        Button("Preview YAML") { exportedYAMLPreview = manager.exportConfigYAML() }
                        Button("Import JSON…") { showConfigImporter = true }
                    }
                    HStack(spacing: 8) {
                        Button("Push to iCloud") { manager.syncSettingsToICloud() }
                        Button("Pull from iCloud") { manager.pullSettingsFromICloud() }
                    }
                    if let yaml = exportedYAMLPreview {
                        ScrollView {
                            Text(yaml)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 110)
                        .padding(6)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)
            }
        }
    }

    private func saveConfigJSON() {
        guard let data = manager.exportConfigJSON() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "swifttor-config.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
                manager.lastStatusBanner = "Exported config to \(url.lastPathComponent)."
            } catch {
                manager.lastStatusBanner = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
