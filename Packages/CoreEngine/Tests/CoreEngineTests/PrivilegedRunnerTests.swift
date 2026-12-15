import Foundation
import Testing
@testable import CoreEngine

@Suite("PrivilegedRunner")
struct PrivilegedRunnerTests {
    @Test("Gli apici singoli non permettono di uscire dalla stringa")
    func quotesSingleQuotes() throws {
        #expect(try PrivilegedRunner.shellQuote("it's") == "'it'\\''s'")
        #expect(try PrivilegedRunner.shellQuote("a; rm -rf / #") == "'a; rm -rf / #'")
        #expect(try PrivilegedRunner.shellQuote("$(whoami) `id`") == "'$(whoami) `id`'")
    }

    @Test("Rifiuta a capo e caratteri nulli")
    func rejectsControlCharacters() {
        #expect(throws: PrivilegedError.self) { try PrivilegedRunner.shellQuote("a\nb") }
        #expect(throws: PrivilegedError.self) { try PrivilegedRunner.shellQuote("") }
    }

    @Test("Genera uno script senza sovrascritture")
    func rendersNoClobberMove() throws {
        let script = try PrivilegedRunner.renderShellScript([
            .makeDirectory(URL(filePath: "/tmp/q")),
            .move(from: URL(filePath: "/Library/Application Support/Foo \"bar\""), to: URL(filePath: "/tmp/q/1-Foo")),
        ])
        #expect(script == "/bin/mkdir -p -- '/tmp/q' && /bin/test ! -e '/tmp/q/1-Foo' && /bin/mv -n -- '/Library/Application Support/Foo \"bar\"' '/tmp/q/1-Foo'")
    }

    @Test("Eliminazione con rm -rf solo su percorsi quotati")
    func rendersRemoveTree() throws {
        let script = try PrivilegedRunner.renderShellScript([.removeTree(URL(filePath: "/tmp/q/it's"))])
        #expect(script == "/bin/rm -rf -- '/tmp/q/it'\\''s'")
    }

    @Test("Escape corretto per AppleScript")
    func escapesAppleScript() {
        let script = PrivilegedRunner.renderAppleScript(shellScript: #"echo "a\b""#, prompt: "ok")
        #expect(script == #"do shell script "echo \"a\\b\"" with prompt "ok" with administrator privileges"#)
    }
}
