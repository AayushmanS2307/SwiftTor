import SwiftUI
import AppKit
import TorrentCore
import TorrentEngine

public struct AddTorrentSheet: View {
    let item: PendingTorrentImport
    let manager: TorrentManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var destination: URL
    @State private var category: String = "General"
    @State private var startPaused: Bool = false
    @State private var strategy: PieceSelectionStrategy = .rarestFirst
    @State private var priorities: [FilePriority]
    @State private var freeSpace: Int64?

    public init(item: PendingTorrentImport, manager: TorrentManager) {
        self.item = item
        self.manager = manager
        let defaultDir = manager.settings.defaultDownloadDirectory
        _destination = State(initialValue: defaultDir)
        _priorities = State(initialValue: Array(repeating: .normal, count: item.metadata.files.count))
        _freeSpace = State(initialValue: PieceStore.availableDiskSpace(at: defaultDir))
    }

    private var selectedBytes: Int64 {
        zip(item.metadata.files, priorities).reduce(0) { total, pair in
            total + (pair.1 > .skip ? pair.0.length : 0)
        }
    }

    public var body: some View {
        let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "doc.zipper")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.metadata.name)
                        .font(.headline)
                        .lineLimit(1)
                    Text("Selected \(TorFormat.bytes(selectedBytes)) of \(TorFormat.bytes(item.metadata.totalLength)) • \(item.metadata.files.count) file(s)")
                        .font(.caption)
                        .foregroundStyle(colors.secondary)
                }
                Spacer()
                if item.metadata.isPrivate {
                    Text("Private")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(colors.warning)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(colors.warning.opacity(0.15), in: Capsule())
                }
            }

            Form {
                HStack(spacing: 8) {
                    Text("Save to")
                        .foregroundStyle(colors.secondary)
                    Spacer()
                    Text(destination.path)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") {
                        chooseDestination()
                    }
                    .fixedSize()
                }
                if let free = freeSpace {
                    Text(free < selectedBytes
                         ? "Warning: \(TorFormat.bytes(free)) available (selective / sparse download still allowed)"
                         : "Available space: \(TorFormat.bytes(free))")
                        .font(.caption)
                        .foregroundStyle(free < selectedBytes ? colors.warning : colors.secondary)
                }
                Picker("Category", selection: $category) {
                    ForEach(manager.categories, id: \.self) { cat in
                        Text(cat).tag(cat)
                    }
                }
                Picker("Strategy", selection: $strategy) {
                    Text("Rarest First").tag(PieceSelectionStrategy.rarestFirst)
                    Text("Sequential").tag(PieceSelectionStrategy.sequential)
                }
                .pickerStyle(.segmented)
                Toggle("Add paused", isOn: $startPaused)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .frame(maxHeight: 200)

            HStack {
                Text("Files")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Select All") {
                    priorities = Array(repeating: .normal, count: item.metadata.files.count)
                }
                .controlSize(.small)
                Button("Select None") {
                    priorities = Array(repeating: .skip, count: item.metadata.files.count)
                }
                .controlSize(.small)
            }

            Table(item.metadata.files) {
                TableColumn("") { file in
                    Toggle("", isOn: Binding(
                        get: {
                            guard file.id >= 0, file.id < priorities.count else { return false }
                            return priorities[file.id] > .skip
                        },
                        set: {
                            guard file.id >= 0, file.id < priorities.count else { return }
                            priorities[file.id] = $0 ? .normal : .skip
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                }
                .width(30)

                TableColumn("Path") { file in
                    Text(file.relativePath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                TableColumn("Size") { file in
                    Text(TorFormat.bytes(file.length))
                        .monospacedDigit()
                }
                .width(86)
            }
            .scrollContentBackground(.hidden)
            .frame(minHeight: 160, maxHeight: 240)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    manager.pendingImport = nil
                    dismiss()
                }
                Button("Add Torrent") {
                    manager.confirmImport(
                        item,
                        destination: destination,
                        category: category,
                        startPaused: startPaused,
                        strategy: strategy,
                        priorities: priorities
                    )
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedBytes == 0 && item.metadata.totalLength > 0)
            }
        }
        .padding(18)
        .frame(width: 580, height: 540)
        .onChange(of: destination) { _, newURL in
            freeSpace = PieceStore.availableDiskSpace(at: newURL)
        }
        .task {
            let suggested = await SmartIntelligence.suggestCategory(for: item.metadata)
            if manager.categories.contains(suggested) {
                category = suggested
            }
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = destination
        if panel.runModal() == .OK, let url = panel.url {
            destination = url
        }
    }
}

public struct AddMagnetSheet: View {
    let manager: TorrentManager
    @Environment(\.dismiss) private var dismiss

    public init(manager: TorrentManager) {
        self.manager = manager
    }

    @State private var magnetText: String = ""
    @State private var category: String = "General"
    @State private var startPaused: Bool = false

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Magnet Link")
                .font(.headline)

            TextField("magnet:?xt=urn:btih:…", text: $magnetText, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())

            Picker("Category", selection: $category) {
                ForEach(manager.categories, id: \.self) { cat in
                    Text(cat).tag(cat)
                }
            }
            Toggle("Add paused", isOn: $startPaused)

            HStack {
                Button("Paste Clipboard") {
                    if let clip = NSPasteboard.general.string(forType: .string) {
                        magnetText = clip
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                Button("Add Magnet") {
                    manager.addMagnet(urlString: magnetText, category: category, startPaused: startPaused)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(MagnetLink(urlString: magnetText) == nil)
            }
        }
        .padding(18)
        .frame(width: 480)
        .onAppear {
            if let clip = NSPasteboard.general.string(forType: .string),
               clip.lowercased().contains("magnet:?") {
                magnetText = clip
            }
        }
    }
}
