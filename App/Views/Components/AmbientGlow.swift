import SwiftUI

/// Bagliore radiale molto soffuso in alto a destra, che cambia colore con la sezione.
struct AmbientGlow: View {
    let color: Color
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            Circle()
                .fill(color)
                .frame(width: proxy.size.width * 0.55, height: proxy.size.width * 0.55)
                .blur(radius: 120)
                .opacity(colorScheme == .dark ? 0.22 : 0.16)
                .position(x: proxy.size.width * 0.95, y: proxy.size.height * 0.02)
                .animation(.easeInOut(duration: 0.6), value: color)
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}
