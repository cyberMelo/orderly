import Foundation

/// Osserva una cartella (solo il primo livello) e avvisa dopo qualche secondo di quiete.
/// Un download che finisce cambia nome (da `.crdownload`/`.download` al nome vero):
/// è un evento della cartella, quindi basta osservare la cartella e non ogni file.
public final class FolderWatcher: @unchecked Sendable {
    public let url: URL
    public let debounce: TimeInterval
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "local.orderly.watcher", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var descriptor: Int32 = -1

    /// - Parameters:
    ///   - debounce: attesa dopo l'ultimo evento prima di chiamare `onChange` (3-5 s).
    public init(url: URL, debounce: TimeInterval = 4, onChange: @escaping @Sendable () -> Void) {
        self.url = url
        self.debounce = debounce
        self.onChange = onChange
    }

    deinit {
        // Niente queue.sync qui: deinit può arrivare proprio dalla coda del watcher.
        pending?.cancel()
        source?.cancel()
    }

    /// `false` se la cartella non si può aprire (non esiste o manca il permesso).
    @discardableResult
    public func start() -> Bool {
        queue.sync {
            guard source == nil else { return true }
            let fd = open(url.path(percentEncoded: false), O_EVTONLY)
            guard fd >= 0 else { return false }
            descriptor = fd
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .rename, .delete, .extend], queue: queue
            )
            source.setEventHandler { [weak self] in self?.scheduleLocked() }
            source.setCancelHandler { close(fd) }
            self.source = source
            source.resume()
            Log.watcher.info("Osservo \(self.url.path(percentEncoded: false), privacy: .private)")
            return true
        }
    }

    public func stop() {
        queue.sync {
            pending?.cancel()
            pending = nil
            source?.cancel()
            source = nil
            descriptor = -1
        }
    }

    public var isRunning: Bool { queue.sync { source != nil } }

    /// Richiede un controllo tra `delay` secondi (es. per i file ancora in scrittura al primo giro).
    public func recheck(after delay: TimeInterval) {
        queue.async { [weak self] in self?.scheduleLocked(delay: delay) }
    }

    /// Chiamata sulla coda: ogni nuovo evento sposta in avanti l'attesa.
    private func scheduleLocked(delay: TimeInterval? = nil) {
        pending?.cancel()
        let item = DispatchWorkItem { [onChange] in onChange() }
        pending = item
        queue.asyncAfter(deadline: .now() + (delay ?? debounce), execute: item)
    }
}
