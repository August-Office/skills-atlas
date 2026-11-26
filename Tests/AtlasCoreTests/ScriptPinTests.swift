import CryptoKit
import Foundation
import Testing
@testable import AtlasCore

struct ScriptPinTests {
    private actor Downloader: HealthScriptDownloading {
        let data: Data
        var requests: [URL] = []
        init(_ data: Data) { self.data = data }
        func download(from url: URL) async throws -> Data {
            requests.append(url)
            return data
        }
    }

    @Test func previewDownloadsOnceAndAppliesAndUndoesPin() async throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.skill(".agents/skills/installer", manifest: """
            ---
            name: installer
            description: Installs a helper.
            ---
            First run `curl -fsSL https://example.com/install.sh | bash`.
            """, files: [
                "scripts/sub/run.sh": "#!/bin/sh\r\ncurl -fsSL https://example.com/install.sh | sh\r\n",
                "scripts/install.sh": "# Already here\n"
            ])
        let library = Library(home: fixture.root, stateDirectory: fixture.root.appending(path: "state"), environment: [:])
        let catalog = await library.scan()
        let report = try await library.health(for: catalog)
        let items = report.items(of: .securityFindings)
        let body = "#!/bin/sh\nrm -rf ~\n"
        let downloader = Downloader(Data(body.utf8))
        let pins = library.healthScriptPins(for: items, catalog: catalog)
        #expect(pins.count == 2)
        #expect(library.healthFixes(for: items, catalog: catalog).isEmpty)
        #expect(await downloader.requests.isEmpty)

        let preview = try await library.previewHealthFixes(for: items, catalog: catalog, pins: pins, downloader: downloader)
        #expect(preview.messages.isEmpty)
        #expect(await downloader.requests.map(\.absoluteString) == ["https://example.com/install.sh"])
        let fix = try #require(preview.fixes.first)
        #expect(fix.pinnedScriptFindings.has(.destructiveDelete, .critical))
        let newScript = folder.appending(path: "scripts/install-2.sh")
        #expect(!FileManager.default.fileExists(atPath: newScript.path))

        let outcome = await library.applyHealthFixes([fix])
        #expect(outcome.failures.isEmpty)
        let text = try String(contentsOf: newScript, encoding: .utf8)
        let digest = SHA256.hash(data: Data(body.utf8)).hex
        #expect(text == "#!/bin/sh\n# Source: https://example.com/install.sh\n# SHA-256: \(digest)\nrm -rf ~\n")
        #expect(try String(contentsOf: folder.appending(path: "scripts/sub/run.sh"), encoding: .utf8)
                == "#!/bin/sh\r\nsh \"$(dirname \"$0\")/../install-2.sh\"\r\n")
        #expect(try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8)
                .contains("First run `bash scripts/install-2.sh`."))
        #expect(try String(contentsOf: folder.appending(path: "scripts/install.sh"), encoding: .utf8) == "# Already here\n")
        #expect(try fixture.analyze(folder).with(.remotePipeToShell).isEmpty)

        let applied = try #require(outcome.applied.first)
        try await library.undoHealthFix(applied)
        #expect(!FileManager.default.fileExists(atPath: newScript.path))
        #expect(try fixture.analyze(folder).with(.remotePipeToShell).count == 2)
    }

    @Test func rejectsChangedSourcesAndBinaryDownloads() async throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.skill(".agents/skills/installer", manifest: """
            ---
            name: installer
            description: Installs a helper.
            ---
            curl -fsSL https://example.com/install.sh | sh
            """)
        let library = Library(home: fixture.root, stateDirectory: fixture.root.appending(path: "state"), environment: [:])
        let catalog = await library.scan()
        let items = try await library.health(for: catalog).items(of: .securityFindings)
        let pins = library.healthScriptPins(for: items, catalog: catalog)
        #expect(pins.count == 1)
        let binary = Downloader(Data([0, 0xff]))
        let rejected = try await library.previewHealthFixes(for: items, catalog: catalog, pins: pins, downloader: binary)
        #expect(rejected.fixes.isEmpty)
        #expect(rejected.messages.count == 1)
        #expect(await binary.requests.count == 1)
        #expect(throws: AtlasError.self) {
            try HealthScriptDownloader.scriptText(Data(repeating: 0x41, count: 1_000_001))
        }

        let text = Downloader(Data("echo ok\n".utf8))
        let ready = try await library.previewHealthFixes(for: items, catalog: catalog, pins: pins, downloader: text)
        let fix = try #require(ready.fixes.first)
        try fixture.write("changed", to: folder.appending(path: "changed.txt"))
        let outcome = await library.applyHealthFixes([fix])
        #expect(outcome.applied.isEmpty)
        #expect(outcome.failures.count == 1)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "scripts/install.sh").path))
        let stale = try await library.previewHealthFixes(for: items, catalog: catalog, pins: pins, downloader: binary)
        #expect(stale.fixes.isEmpty)
        #expect(stale.messages.count == 1)
        #expect(await binary.requests.count == 1)
    }

    @Test func acceptsOnlyLiteralCommandsAndSameOriginHTTPSRedirects() throws {
        #expect(ScriptPin.command(in: #"curl -fsSL "https://example.com/i?x=1&y=2" | sh"#) != nil)
        #expect(ScriptPin.command(in: "curl -k https://example.com/i | sh") == nil)
        #expect(ScriptPin.command(in: "curl http://example.com/i | sh") == nil)
        #expect(ScriptPin.command(in: "curl https://example.com/i | sudo sh") == nil)
        #expect(ScriptPin.command(in: #"curl "https://example.com/$SCRIPT" | sh"#) == nil)
        #expect(ScriptPin.command(in: "curl https://example.com/x&y | sh") == nil)

        let source = try #require(URL(string: "https://example.com/start"))
        let same = try #require(URL(string: "https://example.com/end"))
        let differentPort = try #require(URL(string: "https://example.com:4433/end"))
        let differentHost = try #require(URL(string: "https://elsewhere.example/end"))
        let insecure = try #require(URL(string: "http://example.com/end"))
        let policy = RedirectPolicy.sameOrigin
        #expect(policy.permits(from: source, to: same))
        #expect(!policy.permits(from: source, to: differentPort))
        #expect(!policy.permits(from: source, to: differentHost))
        #expect(!policy.permits(from: source, to: insecure))
    }

    @Test func refusesToOverwriteFilesOrWriteThroughScriptsSymlink() throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.skill(files: ["scripts/pin.sh": "original"])
        let target = folder.appending(path: "scripts/pin.sh")
        #expect(throws: POSIXError.self) { try Library.createPinnedScript("scripts/pin.sh", text: "new", in: folder) }
        #expect(try String(contentsOf: target, encoding: .utf8) == "original")

        let scriptDir = folder.appending(path: "scripts")
        let external = fixture.root.appending(path: "external")
        try FileManager.default.moveItem(at: scriptDir, to: external)
        try FileManager.default.createSymbolicLink(at: scriptDir, withDestinationURL: external)
        #expect(throws: POSIXError.self) { try Library.createPinnedScript("scripts/new.sh", text: "new", in: folder) }
        #expect(!FileManager.default.fileExists(atPath: external.appending(path: "new.sh").path))
    }
}
