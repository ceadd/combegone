import SwiftUI
import CombegoneCore

/// Thin bar above the drop zone when an update is downloading, ready, or available.
struct UpdateBanner: View {
    @EnvironmentObject var updater: UpdateManager
    @EnvironmentObject var queue: JobQueue

    var body: some View {
        switch updater.state {
        case .ready(let v):
            bar(icon: "arrow.down.circle.fill", text: "ComBeGone \(v) is ready to install.") {
                Button("Restart Now") { updater.restartNow() }
                    .disabled(queue.isBusy)
                    .help(queue.isBusy ? "Wait for the current file to finish" : "Install the update and reopen")
            }
        case .downloading(let v):
            bar(icon: "arrow.down.circle", text: "Downloading ComBeGone \(v)…") { ProgressView().controlSize(.small) }
        case .available(let r):
            bar(icon: "sparkles", text: "ComBeGone \(r.version) is available.") {
                Button("Download") { Task { await updater.download(r) } }
            }
        default:
            EmptyView()
        }
    }

    private func bar<Trailing: View>(icon: String, text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.accentColor)
            Text(text).font(.callout.weight(.medium))
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.1))
    }
}
