import Foundation
import Synchronization
import Testing
@testable import CoreEngine

/// Paperless finto: risponde in base al percorso e registra le richieste.
final class FakePaperless: PaperlessTransport {
    let requests = Mutex<[URLRequest]>([])
    let handler: @Sendable (URLRequest) -> (Int, String)

    init(handler: @escaping @Sendable (URLRequest) -> (Int, String)) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.withLock { $0.append(request) }
        let (code, body) = handler(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }
}

final class Counter: Sendable {
    private let value = Mutex(0)
    func next() -> Int { value.withLock { $0 += 1; return $0 } }
}

struct PaperlessTests {
    private let base = URL(string: "http://paperless.local:8000")!

    private func client(_ fake: FakePaperless, auth: PaperlessAuth = .token("abc"), tag: String = "") -> PaperlessClient {
        PaperlessClient(configuration: .init(baseURL: base, auth: auth, tagName: tag), transport: fake,
                        pollInterval: .milliseconds(1), pollTimeout: .seconds(2))
    }

    @Test("Indirizzo: aggiunge http, toglie / e /api finali, rifiuta il resto")
    func normalizeURL() {
        #expect(PaperlessConfiguration.normalizedBaseURL("paperless.local:8000/")?.absoluteString == "http://paperless.local:8000")
        #expect(PaperlessConfiguration.normalizedBaseURL(" https://docs.casa.lan/api/ ")?.absoluteString == "https://docs.casa.lan")
        #expect(PaperlessConfiguration.normalizedBaseURL("") == nil)
        #expect(PaperlessConfiguration.normalizedBaseURL("ftp://x") == nil)
    }

    @Test("Prova di connessione con token o con utente e password")
    func connection() async throws {
        let fake = FakePaperless { _ in (200, #"{"count": 42, "results": []}"#) }
        #expect(try await client(fake).testConnection() == 42)
        _ = try await client(fake, auth: .basic(user: "melo", password: "pw")).testConnection()
        let headers = fake.requests.withLock { $0.map { $0.value(forHTTPHeaderField: "Authorization") } }
        #expect(headers == ["Token abc", "Basic " + Data("melo:pw".utf8).base64EncodedString()])

        let denied = FakePaperless { _ in (401, "{}") }
        await #expect(throws: PaperlessError.unauthorized) { try await client(denied).testConnection() }
    }

    @Test("Invio: tag creato se manca, file caricato, attesa dell'archiviazione")
    func upload() async throws {
        let sandbox = try Sandbox()
        let file = try sandbox.file("Downloads/bolletta.pdf", contents: "%PDF finto")
        let polls = Counter()
        let fake = FakePaperless { request in
            let path = request.url!.path()
            switch (request.httpMethod, path) {
            case ("GET", "/api/tags/"): return (200, #"{"count":0,"results":[]}"#)
            case ("POST", "/api/tags/"): return (201, #"{"id": 7, "name": "Da Orderly"}"#)
            case ("POST", "/api/documents/post_document/"): return (200, #""task-123""#)
            case ("GET", "/api/tasks/"):
                let n = polls.next()
                return n < 2 ? (200, #"[{"status":"STARTED"}]"#) : (200, #"[{"status":"SUCCESS","related_document":"99"}]"#)
            default: return (404, "")
            }
        }
        let result = try await client(fake, tag: "Da Orderly").send(file)
        #expect(result == .init(taskID: "task-123", documentID: 99))

        let upload = try #require(fake.requests.withLock { $0.first { $0.url!.path() == "/api/documents/post_document/" } })
        let body = String(decoding: upload.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains(#"name="tags""#) && body.contains("\r\n\r\n7\r\n"))
        #expect(body.contains(#"filename="bolletta.pdf""#))
        #expect(body.contains("%PDF finto"))
        // Il file locale non si tocca.
        #expect(FileSystem.itemExists(at: file))
    }

    @Test("Un documento rifiutato (es. duplicato) è un errore, non un successo")
    func processingFailure() async throws {
        let sandbox = try Sandbox()
        let file = try sandbox.file("Downloads/doc.pdf")
        let fake = FakePaperless { request in
            switch request.url!.path() {
            case "/api/documents/post_document/": (200, #""t1""#)
            case "/api/tasks/": (200, #"[{"status":"FAILURE","result":"doc.pdf: Not consuming doc.pdf: It is a duplicate."}]"#)
            default: (404, "")
            }
        }
        await #expect(throws: PaperlessError.processingFailed("doc.pdf: Not consuming doc.pdf: It is a duplicate.")) {
            try await client(fake).send(file)
        }
    }

    @Test("Solo i formati che Paperless sa archiviare")
    func supportedFiles() async throws {
        #expect(PaperlessClient.canSend(URL(filePath: "/a/B.PDF")))
        #expect(PaperlessClient.canSend(URL(filePath: "/a/b.docx")))
        #expect(!PaperlessClient.canSend(URL(filePath: "/a/b.zip")))
        let sandbox = try Sandbox()
        let zip = try sandbox.file("Downloads/a.zip")
        let fake = FakePaperless { _ in (200, "{}") }
        await #expect(throws: PaperlessError.unsupportedFile("zip")) { try await client(fake).send(zip) }
        #expect(fake.requests.withLock { $0.isEmpty })
    }
}
