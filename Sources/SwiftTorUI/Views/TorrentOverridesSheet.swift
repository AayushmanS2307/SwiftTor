import SwiftUI
import AppKit
import TorrentCore
import TorrentEngine

public struct TorrentOverridesSheet: View {
    let torrent: TorrentSnapshot
    let manager: TorrentManager
    @Environment(\.dismiss) private var dismiss

    @State private var displayName: String
    @State private var tagsText: String
    @State private var downKB: Int
    @State private var upKB: Int
    @State private var maxPeers: Int
    @State private var ratioTarget: Double
    @State private var useRatioOverride: Bool
    @State private var trackersText: String
    @State private var moveTargetURL: URL
    private let initialTrackersText: String

    public init(torrent: TorrentSnapshot, manager: TorrentManager) {
        self.torrent = torrent
        self.manager = manager
        let trackersJoined = torrent.trackers.map { $0.url.absoluteString }.joined(separator: "\n")
        self.initialTrackersText = trackersJoined
        _displayName = State(initialValue: torrent.override.displayNameOverride ?? torrent.name)
        _tagsText = State(initialValue: torrent.override.tags.joined(separator: ", "))
        _downKB = State(initialValue: Int((torrent.override.downloadLimitBytesPerSec ?? 0) / 1024))
        _upKB = State(initialValue: Int((torrent.override.uploadLimitBytesPerSec ?? 0) / 1024))
        _maxPeers = State(initialValue: torrent.override.maxPeers ?? manager.settings.maxPeersPerTorrent)
        _ratioTarget = State(initialValue: torrent.override.stopSeedingAtRatio ?? 2.0)
        _useRatioOverride = State(initialValue: torrent.override.stopSeedingAtRatio != nil)
        _trackersText = State(initialValue: trackersJoined)
        _moveTargetURL = State(initialValue: torrent.destinationURL)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Torrent Options & Trackers")
                .font(.headline)

            Form {
                Section("Identity & Tags") {
                    LabeledContent("Display Name") {
                        TextField("", text: $displayName, prompt: Text(torrent.name))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                    LabeledContent("Tags (comma-separated)") {
                        TextField("", text: $tagsText, prompt: Text("e.g. linux, iso, favorite"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                    }
                }

                Section("Storage Location") {
                    HStack {
                        Text(moveTargetURL.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Choose…") { pickDestination() }
                        Button("Move Now") {
                            manager.moveStorage(id: torrent.id, to: moveTargetURL)
                        }
                        .disabled(moveTargetURL.standardizedFileURL == torrent.destinationURL.standardizedFileURL)
                    }
                }

                Section("Per-Torrent Overrides (0 = use global)") {
                    LabeledContent("Download Cap (KB/s)") {
                        TextField("", value: $downKB, format: .number, prompt: Text("0"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 90)
                    }
                    LabeledContent("Upload Cap (KB/s)") {
                        TextField("", value: $upKB, format: .number, prompt: Text("0"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 90)
                    }
                    Stepper("Max peers: \(maxPeers)", value: $maxPeers, in: 5...250, step: 5)
                    Toggle("Custom stop-at-ratio", isOn: $useRatioOverride)
                    if useRatioOverride {
                        HStack {
                            Slider(value: $ratioTarget, in: 0.5...10.0, step: 0.5)
                            Text(TorFormat.ratio(ratioTarget)).monospacedDigit().frame(width: 38)
                        }
                    }
                }

                Section("Trackers (one URL per line)") {
                    TextEditor(text: $trackersText)
                        .font(.caption.monospaced())
                        .frame(height: 92)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save Changes") { saveAndClose() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 500, idealWidth: 540, minHeight: 460, idealHeight: 540)
    }

    private func pickDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = moveTargetURL
        if panel.runModal() == .OK, let url = panel.url {
            moveTargetURL = url
        }
    }

    private func saveAndClose() {
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var ov = torrent.override
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        ov.displayNameOverride = (trimmedName.isEmpty || trimmedName == torrent.name) ? nil : trimmedName
        ov.tags = tags
        let maxKB = Int64.max / 1024
        ov.downloadLimitBytesPerSec = downKB > 0 ? min(maxKB, Int64(downKB)) * 1024 : nil
        ov.uploadLimitBytesPerSec = upKB > 0 ? min(maxKB, Int64(upKB)) * 1024 : nil
        ov.maxPeers = maxPeers
        ov.stopSeedingAtRatio = useRatioOverride ? ratioTarget : nil
        manager.updateOverride(id: torrent.id, override: ov)

        if trackersText != initialTrackersText {
            let trackerURLs = trackersText
                .split(whereSeparator: \.isNewline)
                .compactMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            manager.replaceTrackers(id: torrent.id, urls: trackerURLs)
        }
        dismiss()
    }
}
