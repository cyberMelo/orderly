import SwiftUI

/// Panoramica: spazio disco, azioni consigliate di oggi e protezione Cestino/Cronologia.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var disk = DiskSnapshot.current()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 28) {
                    StorageRing(fraction: disk.usedFraction)
                        .frame(width: 140, height: 140)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Macintosh HD").font(.title2.bold())
                        Label {
                            Text("\(disk.available) disponibili su \(disk.total)").monospacedDigit()
                        } icon: {
                            Image(systemName: "internaldrive")
                        }
                        .foregroundStyle(.secondary)
                        if model.freedThisWeek > 0 {
                            Label {
                                Text("\(ByteCountFormatter.string(fromByteCount: model.freedThisWeek, countStyle: .file)) tolti questa settimana")
                                    .monospacedDigit()
                            } icon: {
                                Image(systemName: "leaf")
                            }
                            .foregroundStyle(OrderlyTheme.green)
                        }
                    }
                    Spacer()
                }
                .orderlyCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("Azioni consigliate oggi").font(.title3.bold())
                    VStack(spacing: 0) {
                        ActionRow(
                            icon: "folder.badge.gearshape", color: OrderlyTheme.amber,
                            title: organizeTitle, buttonTitle: "Rivedi e ordina",
                            busy: model.organizer.isScanning, enabled: model.filesToOrganize > 0
                        ) { model.selection = .organizer }
                        Divider()
                        ActionRow(
                            icon: "sparkles", color: OrderlyTheme.green,
                            title: cleanTitle, buttonTitle: "Scegli cosa pulire",
                            busy: model.cleaner.isScanning, enabled: model.recommendedCleanupBytes > 0
                        ) { model.selection = .cleaner }
                        Divider()
                        ActionRow(
                            icon: "trash.square", color: OrderlyTheme.coral,
                            title: orphanTitle, buttonTitle: "Ispeziona residui",
                            busy: model.uninstaller.isScanningOrphans, enabled: model.orphanCount > 0
                        ) {
                            model.uninstaller.tab = .orphans
                            model.selection = .uninstaller
                        }
                    }
                    .orderlyCard()
                }

                HStack {
                    Label("Ogni azione è registrata nella Cronologia. Quello che va nel Cestino o in quarantena si può ripristinare; snapshot e quarantena svuotata sono definitivi.",
                          systemImage: "arrow.uturn.backward.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Apri Cronologia →") { model.selection = .history }
                        .buttonStyle(.borderless)
                }
                .padding(.horizontal, 4)
            }
            .padding(24)
        }
        .onAppear { disk = DiskSnapshot.current() }
    }

    private var organizeTitle: String {
        if !model.organizer.rulesLoaded && model.organizer.rulesError != nil { return "rules.json non è valido: le regole non sono state applicate" }
        if model.organizer.isScanning && model.filesToOrganize == 0 { return "Controllo Download e Scrivania…" }
        switch model.filesToOrganize {
        case 0: return "Download e Scrivania sono in ordine"
        case 1: return "1 file da sistemare in Download e Scrivania"
        default: return "\(model.filesToOrganize) file da sistemare in Download e Scrivania"
        }
    }

    private var cleanTitle: String {
        if model.cleaner.isScanning && model.recommendedCleanupBytes == 0 { return "Calcolo dello spazio recuperabile…" }
        let bytes = model.recommendedCleanupBytes
        return bytes > 0
            ? "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) di file inutili sicuri da liberare"
            : "Niente di sicuro da pulire per ora"
    }

    private var orphanTitle: String {
        if model.uninstaller.isScanningOrphans && model.orphanCount == 0 { return "Cerco residui di app rimosse…" }
        switch model.orphanCount {
        case 0: return "Nessun residuo di app già rimosse"
        case 1: return "1 cartella dimenticata da un'app già rimossa"
        default: return "\(model.orphanCount) cartelle dimenticate da app già rimosse"
        }
    }
}

private struct ActionRow: View {
    let icon: String
    let color: Color
    let title: String
    let buttonTitle: String
    let busy: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(color)
                .frame(width: 28)
                .accessibilityHidden(true)
            Text(title).font(.body)
            if busy { ProgressView().controlSize(.small) }
            Spacer()
            Button(buttonTitle, action: action)
                .buttonStyle(.glass)
                .disabled(!enabled)
        }
        .padding(.vertical, 10)
    }
}

struct StorageRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.quaternary, lineWidth: 14)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(OrderlyTheme.blue.gradient, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.spring(duration: 0.8), value: fraction)
            VStack(spacing: 0) {
                Text(fraction, format: .percent.precision(.fractionLength(0)))
                    .font(.title.bold())
                    .monospacedDigit()
                Text("usato").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct DiskSnapshot {
    var totalBytes: Int64
    var availableBytes: Int64

    var usedFraction: Double {
        totalBytes > 0 ? Double(totalBytes - availableBytes) / Double(totalBytes) : 0
    }
    var total: String { ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file) }
    var available: String { ByteCountFormatter.string(fromByteCount: availableBytes, countStyle: .file) }

    static func current() -> DiskSnapshot {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let values = try? URL(filePath: "/").resourceValues(forKeys: keys)
        return DiskSnapshot(
            totalBytes: Int64(values?.volumeTotalCapacity ?? 0),
            availableBytes: values?.volumeAvailableCapacityForImportantUsage ?? 0
        )
    }
}
