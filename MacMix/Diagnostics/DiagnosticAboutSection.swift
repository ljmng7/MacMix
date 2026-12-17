import SwiftUI

struct DiagnosticAboutSection: View {
    @Environment(\.openWindow) private var openWindow
    @State private var confirmsClear = false
    private let model = DiagnosticFeedbackModel.shared

    var body: some View {
        Section {
            Button { openWindow(id: DiagnosticFeedbackView.windowID) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Logs and Feedback")
                            .foregroundStyle(Color.primary)
                        Text("Logs and diagnostic recordings stay on this Mac for up to 7 days and contain no audio, media titles or license information.")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 5) {
                        Text("Feedback")
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .medium))
                            .imageScale(.medium)
                            .accessibilityHidden(true)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.link)
            .disabled(model.isWorking)

            HStack(spacing: 12) {
                Button("Show in Finder") { Task { await model.showLogsInFinder() } }
                Spacer()
                Button("Clear Logs (\(storageDescription))", role: .destructive) { confirmsClear = true }
            }
            .buttonStyle(.bordered)
            .tint(nil)
            .foregroundStyle(.primary)
            .disabled(model.isWorking)
        } header: {
            Text("Feedback")
        }
        .modifier(DiagnosticClearLogsConfirmation(isPresented: $confirmsClear, model: model))
        .task {
            while !Task.isCancelled {
                await model.refreshStorageUsage()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private var storageDescription: String {
        model.storageBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
    }
}

struct DiagnosticClearLogsConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let model: DiagnosticFeedbackModel

    func body(content: Content) -> some View {
        content.alert("Clear All Logs?", isPresented: $isPresented) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) {
                Task { await model.clear() }
            }
        } message: {
            if model.startedAt != nil {
                Text("This stops the current recording and deletes all logs and saved diagnostic recordings.")
            } else {
                Text("This deletes all logs and saved diagnostic recordings. New events will continue to be logged.")
            }
        }
    }
}
