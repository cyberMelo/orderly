import SwiftUI

/// Conferma non invasiva in basso a destra. Gli errori invece restano in un avviso (RootView).
struct ToastOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let message = model.toast {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(OrderlyTheme.green)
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
                }
            }
        }
    }
}
