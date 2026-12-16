import Foundation

/// Come Orderly si presenta a Paperless-ngx.
public enum PaperlessAuth: Sendable, Equatable {
    /// Token API (Paperless › Profilo › Token API). Consigliato.
    case token(String)
    /// Utente e password (Basic auth).
    case basic(user: String, password: String)

    var headerValue: String {
        switch self {
        case .token(let token): "Token \(token)"
        case .basic(let user, let password): "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        }
    }
}

public struct PaperlessConfiguration: Sendable, Equatable {
    /// Indirizzo base, es. `http://paperless.local:8000` (senza /api).
    public var baseURL: URL
    public var auth: PaperlessAuth
    /// Tag da aggiungere ai documenti inviati (creato se non esiste). Vuoto = nessuno.
    public var tagName: String

    public init(baseURL: URL, auth: PaperlessAuth, tagName: String = "") {
        self.baseURL = baseURL
        self.auth = auth
        self.tagName = tagName
    }

    /// Normalizza ciò che scrive l'utente: aggiunge http:// se manca, toglie / e /api finali.
    public static func normalizedBaseURL(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        if text.lowercased().hasSuffix("/api") { text.removeLast(4) }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host() != nil
        else { return nil }
        return url
    }
}

public enum PaperlessError: Error, LocalizedError, Equatable {
    case unauthorized
    case http(Int, String)
    case invalidResponse
    case unsupportedFile(String)
    case processingFailed(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Paperless ha rifiutato le credenziali: controlla token o utente e password."
        case .http(let code, let message): "Paperless ha risposto con l'errore \(code)\(message.isEmpty ? "" : ": \(message)")"
        case .invalidResponse: "Risposta di Paperless non riconosciuta: l'indirizzo è quello giusto?"
        case .unsupportedFile(let ext): "Paperless non accetta file .\(ext)."
        case .processingFailed(let message): "Paperless non ha archiviato il documento: \(message)"
        case .timedOut: "Paperless sta ancora elaborando il documento: controlla tra poco nella sua coda."
        }
    }
}

/// Trasporto HTTP: URLSession nell'app, finto nei test.
public protocol PaperlessTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionTransport: PaperlessTransport {
    public init() {}
    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw PaperlessError.invalidResponse }
        return (data, http)
    }
}

/// Invio di singoli documenti a Paperless-ngx (API REST). Non tocca mai i file locali.
public struct PaperlessClient: Sendable {
    /// Estensioni che Paperless sa archiviare (Office e testo richiedono Tika/Gotenberg sul server).
    public static let supportedExtensions: Set<String> = [
        "pdf", "png", "jpg", "jpeg", "tif", "tiff", "gif", "webp", "txt", "rtf", "eml",
        "doc", "docx", "odt", "xls", "xlsx", "ods", "ppt", "pptx", "odp",
    ]

    public static func canSend(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public let configuration: PaperlessConfiguration
    let transport: any PaperlessTransport
    let pollInterval: Duration
    let pollTimeout: Duration

    public init(configuration: PaperlessConfiguration, transport: any PaperlessTransport = URLSessionTransport(),
                pollInterval: Duration = .seconds(2), pollTimeout: Duration = .seconds(120)) {
        self.configuration = configuration
        self.transport = transport
        self.pollInterval = pollInterval
        self.pollTimeout = pollTimeout
    }

    // MARK: - Richieste

    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET") -> URLRequest {
        var components = URLComponents(url: configuration.baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue(configuration.auth.headerValue, forHTTPHeaderField: "Authorization")
        request.setValue("application/json; version=5", forHTTPHeaderField: "Accept")
        return request
    }

    func perform(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport.send(request)
        switch response.statusCode {
        case 200..<300: return data
        case 401, 403: throw PaperlessError.unauthorized
        default:
            let message = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PaperlessError.http(response.statusCode, message)
        }
    }

    func json(_ data: Data) throws -> Any {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw PaperlessError.invalidResponse }
        return object
    }

    // MARK: - Connessione

    /// Verifica indirizzo e credenziali. Restituisce quanti documenti ci sono in archivio.
    public func testConnection() async throws -> Int {
        let data = try await perform(request("api/documents/", query: [URLQueryItem(name: "page_size", value: "1")]))
        guard let page = try json(data) as? [String: Any], let count = page["count"] as? Int else {
            throw PaperlessError.invalidResponse
        }
        return count
    }

    // MARK: - Tag

    /// ID del tag con quel nome; se non esiste lo crea.
    public func tagID(named name: String) async throws -> Int? {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let data = try await perform(request("api/tags/", query: [URLQueryItem(name: "name__iexact", value: name)]))
        if let page = try json(data) as? [String: Any], let results = page["results"] as? [[String: Any]],
           let id = results.first?["id"] as? Int {
            return id
        }
        var create = request("api/tags/", method: "POST")
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        create.httpBody = try JSONSerialization.data(withJSONObject: ["name": name])
        guard let tag = try json(try await perform(create)) as? [String: Any], let id = tag["id"] as? Int else {
            throw PaperlessError.invalidResponse
        }
        return id
    }

    // MARK: - Invio

    public struct UploadResult: Sendable, Equatable {
        public let taskID: String
        /// ID del documento archiviato, se Paperless l'ha già comunicato.
        public let documentID: Int?
    }

    /// Carica il file e attende che Paperless lo archivi davvero (la coda è asincrona).
    /// Solo con esito positivo si può pensare di togliere il file dal Mac.
    public func send(_ file: URL, title: String? = nil) async throws -> UploadResult {
        let ext = file.pathExtension.lowercased()
        guard Self.canSend(file) else { throw PaperlessError.unsupportedFile(ext) }
        let tag = try await tagID(named: configuration.tagName)
        let contents = try Data(contentsOf: file)
        var fields: [(String, String)] = []
        if let title, !title.isEmpty { fields.append(("title", title)) }
        if let tag { fields.append(("tags", String(tag))) }
        let boundary = "OrderlyBoundary-\(UUID().uuidString)"
        var upload = request("api/documents/post_document/", method: "POST")
        upload.timeoutInterval = 300
        upload.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        upload.httpBody = Self.multipartBody(boundary: boundary, fields: fields, fileName: file.lastPathComponent, fileData: contents)
        Log.paperless.notice("Invio di un documento .\(ext, privacy: .public) a Paperless")
        let data = try await perform(upload)
        // La risposta è l'UUID del task, come stringa JSON.
        guard let taskID = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) as? String, !taskID.isEmpty else {
            throw PaperlessError.invalidResponse
        }
        return try await waitForTask(taskID)
    }

    func waitForTask(_ taskID: String) async throws -> UploadResult {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: pollTimeout)
        while clock.now < deadline {
            let data = try await perform(request("api/tasks/", query: [URLQueryItem(name: "task_id", value: taskID)]))
            if let status = Self.taskStatus(from: data) {
                switch status {
                case .success(let documentID):
                    Log.paperless.notice("Documento archiviato in Paperless")
                    return UploadResult(taskID: taskID, documentID: documentID)
                case .failure(let message):
                    Log.paperless.error("Paperless ha rifiutato il documento: \(message, privacy: .private)")
                    throw PaperlessError.processingFailed(message)
                case .pending:
                    break
                }
            }
            try await Task.sleep(for: pollInterval)
        }
        throw PaperlessError.timedOut
    }

    enum TaskStatus: Equatable {
        case pending
        case success(documentID: Int?)
        case failure(String)
    }

    static func taskStatus(from data: Data) -> TaskStatus? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]], let task = list.first else { return nil }
        let status = (task["status"] as? String)?.uppercased() ?? ""
        switch status {
        case "SUCCESS":
            let id = (task["related_document"] as? Int) ?? Int(task["related_document"] as? String ?? "")
            return .success(documentID: id)
        case "FAILURE", "REVOKED":
            return .failure((task["result"] as? String) ?? "errore sconosciuto")
        default:
            return .pending
        }
    }

    static func multipartBody(boundary: String, fields: [(String, String)], fileName: String, fileData: Data) -> Data {
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        for (name, value) in fields {
            append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        let safeName = fileName.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        append("--\(boundary)\r\nContent-Disposition: form-data; name=\"document\"; filename=\"\(safeName)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n")
        return body
    }
}
