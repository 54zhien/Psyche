import SwiftUI

/// A transient message overlaid on the current screen.
struct BackupHUD: View {
    let text: String
    var isError: Bool = true

    var body: some View {
        HStack(spacing: 10) {
            PsycheInlineIcon(isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 8, y: 2)
        .padding(.horizontal, 24)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

extension View {
    /// Show `message` as a floating banner near the top of the screen.
    func backupHUD(_ message: Binding<String?>, isError: Bool = true) -> some View {
        overlay(alignment: .top) {
            if let text = message.wrappedValue {
                BackupHUD(text: text, isError: isError)
                    .padding(.top, 8)
                    .onAppear {
                        Task {
                            try? await Task.sleep(nanoseconds: 4_000_000_000)
                            withAnimation { message.wrappedValue = nil }
                        }
                    }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: message.wrappedValue)
    }
}
