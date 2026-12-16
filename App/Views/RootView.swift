import AppKit
import Combine
import CoreEngine
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar(selection: $model.selection)
                .navigationSplitViewColumnWidth(min: 220, ideal: 236, max: 260)
        } detail: {
            let section = model.selection ?? .overview
            ZStack(alignment: .top) {
                AmbientGlow(color: section.accent)
                VStack(spacing: 0) {
                    if model.fullDiskAccess == .denied {
                        FullDiskAccessBanner()
                            .padding([.horizontal, .top], 20)
                    }
                    if model.watch.notificationsDenied {
                        NotificationsBanner()
                            .padding([.horizontal, .top], 20)
                    }
                    detail(for: section)
                }
            }
            .navigationTitle(section.title)
        }
        .overlay(alignment: .bottomTrailing) { ToastOverlay() }
        .alert(
            "Alcuni elementi non sono stati spostati",
            isPresented: Binding(get: { model.failureReport != nil }, set: { if !$0 { model.failureReport = nil } }),
            presenting: model.failureReport
        ) { report in
            if report.needsAppManagement {
                Button("Apri Gestione app") { model.openAppManagementSettings() }
            }
            Button("OK", role: .cancel) {}
        } message: { report in
            Text(report.message)
        }
        .alert(
            "Qualcosa non è andato",
            isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.lastError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshFullDiskAccess()
            Task { await model.watch.refreshNotificationStatus() }
        }
    }

    @ViewBuilder
    private func detail(for section: SidebarSection) -> some View {
        switch section {
        case .overview: DashboardView()
        case .organizer: OrganizerView()
        case .cleaner: CleanerView()
        case .uninstaller: UninstallerView()
        case .startup: StartupView()
        case .history: HistoryView()
        }
    }
}

private struct Sidebar: View {
    @Binding var selection: SidebarSection?
    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: $selection) {
            Section("Generale") { row(.overview) }
            Section("Strumenti") {
                row(.organizer, badge: model.filesToOrganize > 0 ? "\(model.filesToOrganize)" : nil, tint: OrderlyTheme.amber)
                row(.cleaner, badge: model.recommendedCleanupBytes > 0 ? ByteCountFormatter.string(fromByteCount: model.recommendedCleanupBytes, countStyle: .file) : nil, tint: OrderlyTheme.green)
                row(.uninstaller, badge: model.orphanCount > 0 ? "\(model.orphanCount)" : nil, tint: OrderlyTheme.coral)
                // Solo i residui (programma mancante): gli altri non sono per forza da togliere.
                row(.startup, badge: model.startup.leftovers.isEmpty ? nil : "\(model.startup.leftovers.count)", tint: OrderlyTheme.blue)
            }
            Section("Sicurezza") {
                // Solo qualcosa da fare: elementi in quarantena da svuotare.
                row(.history, badge: model.quarantinedItems > 0 ? "\(model.quarantinedItems)" : nil, tint: OrderlyTheme.purple)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.title2)
                    .foregroundStyle(OrderlyTheme.blue.gradient)
                Text("Orderly").font(.title3.bold())
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .safeAreaInset(edge: .bottom) { SidebarFooter() }
    }

    /// Il `.tag` deve essere l'ultimo modificatore della riga: se un `.badge`
    /// viene applicato dopo, la List della sidebar non riconosce più la riga
    /// come selezionabile.
    private func row(_ section: SidebarSection, badge: String? = nil, tint: Color = .secondary) -> some View {
        Label(section.title, systemImage: section.systemImage)
            .badge(badge.map { Text($0).foregroundStyle(tint) })
            .tag(section)
    }
}

private struct SidebarFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(model.fullDiskAccess == .granted ? OrderlyTheme.green : OrderlyTheme.amber)
                    .frame(width: 8, height: 8)
                Text(model.fullDiskAccess == .granted ? "Accesso Disco Attivo" : "Accesso Disco Limitato")
                    .font(.callout.weight(.medium))
            }
            Text("Tutto è registrato nella Cronologia")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Versione \(Bundle.main.shortVersion) · Apple Silicon")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }
}

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
    }
}

/// Il monitoraggio è acceso ma macOS non mostra le notifiche di Orderly.
private struct NotificationsBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.slash.fill")
                .font(.title3)
                .foregroundStyle(OrderlyTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Notifiche disattivate").font(.headline)
                Text("Il monitoraggio sposta i file lo stesso, ma senza avvisarti. Attivale per sapere cosa fa Orderly.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Apri Notifiche") { model.watch.openNotificationSettings() }
                .buttonStyle(.glass)
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: OrderlyTheme.cardRadius))
    }
}
