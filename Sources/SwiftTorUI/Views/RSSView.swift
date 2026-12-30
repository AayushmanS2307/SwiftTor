import SwiftUI
import TorrentCore
import TorrentEngine

public struct RSSManagerView: View {
    let manager: TorrentManager
    public init(manager: TorrentManager) { self.manager = manager }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themeConfig) private var themeConfig
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var name = ""
    @State private var feedURLText = ""
    @State private var includeRegex = ".*"
    @State private var excludeRegex = ""
    @State private var category = "General"
    @State private var regexError: String? = nil

    public var body: some View {
        let colors = themeConfig.statusColors(colorScheme: colorScheme, contrast: colorSchemeContrast)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("RSS / Atom Auto-Downloader", systemImage: "dot.radiowaves.up.forward")
                    .font(.headline)
                Spacer()
                Toggle("Auto-poll (15 min)", isOn: Binding(
                    get: { manager.settings.rssPollingEnabled },
                    set: { enabled in
                        var s = manager.settings
                        s.rssPollingEnabled = enabled
                        manager.applySettings(s)
                    }
                ))
                .toggleStyle(.switch)
                Button("Poll Now") { manager.pollRSSNow() }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            // Add Rule Form
            VStack(alignment: .leading, spacing: 8) {
                Text("Add Feed Rule")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    TextField("Rule Name", text: $name)
                        .frame(maxWidth: 160)
                    TextField("https://example.com/feed.xml", text: $feedURLText)
                }
                HStack(spacing: 8) {
                    TextField("Include Regex (e.g. Ubuntu.*ISO)", text: $includeRegex)
                    TextField("Exclude Regex (optional)", text: $excludeRegex)
                    Picker("Category", selection: $category) {
                        ForEach(manager.categories, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                    Button("Add Rule") { addRule() }
                        .disabled(!isValidFeedURL || regexError != nil)
                }
                if let regexError {
                    Text(regexError)
                        .font(.caption2)
                        .foregroundStyle(colors.error)
                } else if !feedURLText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isValidFeedURL {
                    Text("Enter a valid http:// or https:// feed URL.")
                        .font(.caption2)
                        .foregroundStyle(colors.warning)
                }
            }
            .padding(10)
            .adaptiveCardSurface(cornerRadius: 10, target: .sheetsAndPanels)
            .onChange(of: includeRegex) { _, _ in validateRegexes() }
            .onChange(of: excludeRegex) { _, _ in validateRegexes() }

            HSplitView {
                // Active Rules
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rules (\(manager.settings.rssRules.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(colors.secondary)
                    if manager.settings.rssRules.isEmpty {
                        ContentUnavailableView("No RSS Rules", systemImage: "list.bullet")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List {
                            ForEach(manager.settings.rssRules) { rule in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rule.name).font(.callout.weight(.medium))
                                        Text(rule.feedURL.absoluteString)
                                            .font(.caption2)
                                            .foregroundStyle(colors.secondary)
                                            .lineLimit(1)
                                        Text("Include: \(rule.includeRegex)\(rule.excludeRegex.isEmpty ? "" : "  •  Exclude: \(rule.excludeRegex)")")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(colors.secondary.opacity(0.8))
                                    }
                                    Spacer()
                                    Button(role: .destructive) {
                                        var s = manager.settings
                                        s.rssRules.removeAll { $0.id == rule.id }
                                        manager.applySettings(s)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .listStyle(.inset)
                    }
                }
                .padding(.trailing, 8)
                .frame(minWidth: 280, maxHeight: .infinity)

                // Matched History
                VStack(alignment: .leading, spacing: 6) {
                    Text("Matched History (\(manager.rssHistory.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(colors.secondary)
                    if manager.rssHistory.isEmpty {
                        ContentUnavailableView("No Matches Yet", systemImage: "clock")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(manager.rssHistory) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.caption.weight(.medium)).lineLimit(2)
                                Text(item.link).font(.caption2).foregroundStyle(colors.secondary).lineLimit(1)
                            }
                        }
                        .listStyle(.inset)
                    }
                }
                .padding(.leading, 8)
                .frame(minWidth: 220, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(minWidth: 640, idealWidth: 740, minHeight: 420, idealHeight: 500)
        .onAppear { validateRegexes() }
    }

    private var isValidFeedURL: Bool {
        let trimmed = feedURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    private func validateRegexes() {
        let inc = includeRegex.trimmingCharacters(in: .whitespacesAndNewlines)
        let exc = excludeRegex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !inc.isEmpty, (try? NSRegularExpression(pattern: inc)) == nil {
            regexError = "Invalid include regular expression."
            return
        }
        if !exc.isEmpty, (try? NSRegularExpression(pattern: exc)) == nil {
            regexError = "Invalid exclude regular expression."
            return
        }
        regexError = nil
    }

    private func addRule() {
        validateRegexes()
        let trimmedURL = feedURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidFeedURL, regexError == nil, let url = URL(string: trimmedURL) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = RSSRule(
            name: trimmedName.isEmpty ? (url.host ?? "RSS Rule") : trimmedName,
            feedURL: url,
            includeRegex: includeRegex,
            excludeRegex: excludeRegex,
            category: category
        )
        var s = manager.settings
        s.rssRules.append(rule)
        manager.applySettings(s)
        name = ""
        feedURLText = ""
    }
}
