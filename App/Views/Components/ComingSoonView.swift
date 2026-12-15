import SwiftUI

struct ComingSoonView: View {
    let section: SidebarSection
    let phase: Int

    var body: some View {
        ContentUnavailableView(
            section.title,
            systemImage: section.systemImage,
            description: Text("Questa sezione arriva con la Fase \(phase).")
        )
    }
}
