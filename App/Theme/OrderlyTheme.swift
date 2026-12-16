import SwiftUI

/// Sezioni della sidebar, con il colore del loro bagliore d'ambiente.
enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case overview
    case organizer
    case cleaner
    case uninstaller
    case startup
    case history

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Panoramica"
        case .organizer: "Ordina File"
        case .cleaner: "Pulizia Disco"
        case .uninstaller: "Disinstalla App"
        case .startup: "Avvio"
        case .history: "Cronologia"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "gauge.with.dots.needle.67percent"
        case .organizer: "folder.badge.gearshape"
        case .cleaner: "sparkles"
        case .uninstaller: "trash.square"
        case .startup: "power"
        case .history: "clock.arrow.circlepath"
        }
    }

    var accent: Color {
        switch self {
        case .overview: OrderlyTheme.blue
        case .organizer: OrderlyTheme.amber
        case .cleaner: OrderlyTheme.green
        case .uninstaller: OrderlyTheme.coral
        case .startup: OrderlyTheme.blue
        case .history: OrderlyTheme.purple
        }
    }
}

enum OrderlyTheme {
    static let blue = Color(hex: 0x0A84FF)
    static let amber = Color(hex: 0xFF9F0A)
    static let green = Color(hex: 0x30D158)
    static let coral = Color(hex: 0xFF453A)
    static let purple = Color(hex: 0xBF5AF2)

    static let cardRadius: CGFloat = 16
    static let rowRadius: CGFloat = 12
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}

/// Card dei contenuti: materiale traslucido (il vetro "liquido" è riservato a controlli e navigazione).
struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(20)
            .background(.regularMaterial, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
            .overlay {
                RoundedRectangle(cornerRadius: OrderlyTheme.cardRadius)
                    .strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.25), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
            }
    }
}

extension View {
    func orderlyCard() -> some View { modifier(CardBackground()) }
}
