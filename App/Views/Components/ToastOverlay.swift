import SwiftUI

/// Conferma non invasiva in basso a destra.
struct ToastOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let message = model.toast ?? model.lastError {
            HStack(spacing: 8) {
                Image(systemName: model.toast != nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(model.toast != nil ? OrderlyTheme.green : OrderlyTheme.amber)
                Text(message).font(.callout)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
            .padding(20)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: message) {
                try? await Task.sleep(for: .seconds(4))
                withAnimation {
                    model.toast = nil
                    model.lastError = nil
                }
            }
        }
    }
}
