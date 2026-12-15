import SwiftUI

/// Panoramica (prima versione): spazio disco reale. Le azioni consigliate arrivano con i moduli.
struct DashboardView: View {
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
                        Text("Lo spazio recuperabile comparirà qui quando i moduli di pulizia saranno pronti.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .orderlyCard()

                Label("Tutto passa prima nel Cestino ed è ripristinabile dalla Cronologia.", systemImage: "arrow.uturn.backward.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
        }
        .onAppear { disk = DiskSnapshot.current() }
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
