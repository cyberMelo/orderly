import OSLog

/// Logger strutturati di Orderly. Mai `print()` nel codice di produzione.
public enum Log {
    public static let subsystem = "local.orderly"

    public static let safety = Logger(subsystem: subsystem, category: "safety")
    public static let audit = Logger(subsystem: subsystem, category: "audit")
    public static let permissions = Logger(subsystem: subsystem, category: "permissions")
    public static let privileged = Logger(subsystem: subsystem, category: "privileged")
    public static let watcher = Logger(subsystem: subsystem, category: "watcher")
    public static let paperless = Logger(subsystem: subsystem, category: "paperless")
}
