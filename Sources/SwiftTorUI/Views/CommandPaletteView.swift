import SwiftUI
import TorrentEngine

public struct CommandPaletteView: View {
    let manager: TorrentManager
    public init(manager: TorrentManager) { self.manager = manager }
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @FocusState private var isFocused: Bool

    private struct ActionItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let run: () -> Void
    }

    private var actions: [ActionItem] {
        var items: [ActionItem] = [
            ActionItem(id: "act.turtle", title: "Toggle Turtle Mode", subtitle: "Action", icon: "tortoise") {
                manager.toggleTurtleMode()
            },
            ActionItem(id: "act.magnet", title: "Add Magnet Link…", subtitle: "Action", icon: "link.badge.plus") {
                manager.showMagnetSheet = true
            },
            ActionItem(id: "act.create", title: "Create .torrent File…", subtitle: "Action", icon: "doc.badge.plus") {
                manager.showCreateTorrentSheet = true
            },
            ActionItem(id: "act.pauseAll", title: "Pause All Torrents", subtitle: "Action", icon: "pause.fill") {
                manager.pauseAll()
            },
            ActionItem(id: "act.resumeAll", title: "Resume All Torrents", subtitle: "Action", icon: "play.fill") {
                manager.resumeAll()
            },
            ActionItem(id: "act.diag", title: "Open Diagnostics & Activity Log", subtitle: "View", icon: "stethoscope") {
                manager.showDiagnosticsSheet = true
            },
            ActionItem(id: "act.rss", title: "Open RSS Auto-Downloader", subtitle: "View", icon: "dot.radiowaves.up.forward") {
                manager.showRSSSheet = true
            },
            ActionItem(id: "act.tools", title: "Search, Cloud & Ecosystem Tools", subtitle: "View", icon: "puzzlepiece.extension") {
                manager.showEcosystemSheet = true
            },
            ActionItem(id: "act.timer", title: "Stop & Quit in 1 Hour", subtitle: "Timer", icon: "timer") {
                manager.startSessionTimer(minutes: 60)
            },
            ActionItem(id: "act.trackers", title: "Fetch Public Tracker List", subtitle: "Action", icon: "antenna.radiowaves.left.and.right") {
                manager.fetchPublicTrackers()
            },
            ActionItem(id: "act.inspector", title: "Toggle Inspector Pane", subtitle: "View", icon: "sidebar.right") {
                manager.inspectorVisible.toggle()
            }
        ]
        for t in manager.torrents {
            items.append(ActionItem(
                id: "torrent.\(t.id.hexString)",
                title: t.name,
                subtitle: "\(t.state.displayName) • \(TorFormat.percent(t.progress))",
                icon: "arrow.down.doc"
            ) {
                manager.selectedTorrentID = t.id
                manager.inspectorVisible = true
            })
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.title.lowercased().contains(q) || $0.subtitle.lowercased().contains(q)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Jump to torrent or run action…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($isFocused)
                    .onSubmit {
                        if let first = actions.first {
                            first.run()
                            dismiss()
                        }
                    }
                Button("Esc") { dismiss() }
                    .controlSize(.mini)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(12)

            Divider()

            let currentActions = actions
            if currentActions.isEmpty {
                ContentUnavailableView(
                    "No Matching Commands",
                    systemImage: "magnifyingglass",
                    description: Text("No actions or torrents match \"\(query)\".")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(currentActions) { item in
                    Button {
                        item.run()
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: item.icon)
                                .foregroundStyle(.tint)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title).lineLimit(1)
                                Text(item.subtitle).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
                .listStyle(.inset)
            }
        }
        .frame(width: 500, height: 360)
        .onAppear { isFocused = true }
    }
}
