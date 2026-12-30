import SwiftUI
import AVKit
import AppKit

/// Native embedded macOS media player (`AVPlayer` + AirPlay route picker) for previewing
/// completed files or live-streaming active downloads via `LocalStreamingServer`.
public struct MediaPreviewSheet: View {
    let url: URL
    let title: String
    public init(url: URL, title: String) { self.url = url; self.title = title }
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "play.rectangle.fill")
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url.isFileURL ? "Local File Preview" : "Live HTTP Range Stream")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                AirPlayRoutePicker()
                    .frame(width: 28, height: 28)
                    .help("Stream via AirPlay to Apple TV or speakers")
                Button("Open Externally") {
                    NSWorkspace.shared.open(url)
                }
                .controlSize(.small)
                Button("Close") {
                    player?.pause()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .controlSize(.small)
            }
            .padding(12)

            Divider()

            if let player {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Loading media…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 640, idealWidth: 820, minHeight: 420, idealHeight: 520)
        .onAppear {
            let avPlayer = AVPlayer(url: url)
            self.player = avPlayer
            avPlayer.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

private struct AirPlayRoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        return picker
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}
