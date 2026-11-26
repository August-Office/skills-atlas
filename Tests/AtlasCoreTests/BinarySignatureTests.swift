import Foundation
import Testing
@testable import AtlasCore

struct BinarySignatureTests {
    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/true")))
    func reportsAppleSignatureWithoutRunningTheBinary() throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.skill()
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                                         to: folder.appending(path: "apple-true"))
        let finding = try #require(fixture.analyze(folder).with(.binaryExecutable).first)
        #expect(finding.severity == .warning)
        #expect(finding.signer != nil)
        #expect(finding.explanation.contains("signed by Apple"))
    }

    @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/codesign")
                   && FileManager.default.isExecutableFile(atPath: "/usr/bin/true")))
    func distinguishesUnsignedAdHocAndTamperedCode() throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.skill()
        let binary = folder.appending(path: "test-program")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: binary)
        try codesign(["--remove-signature", binary.path])
        var finding = try #require(fixture.analyze(folder).with(.binaryExecutable).first)
        #expect(finding.severity == .warning)
        #expect(finding.explanation.contains("unsigned"))

        try codesign(["--force", "--sign", "-", binary.path])
        finding = try #require(fixture.analyze(folder).with(.binaryExecutable).first)
        #expect(finding.severity == .warning)
        #expect(finding.explanation.contains("ad hoc"))

        var data = try Data(contentsOf: binary)
        // Change a signed page in the first Mach-O slice, past the universal header if present.
        let magic = [UInt8](data.prefix(4))
        let slice = magic == [0xca, 0xfe, 0xba, 0xbe]
            ? data[16..<20].reduce(0) { ($0 << 8) | Int($1) }
            : 0
        let byte = slice + 4096
        try #require(data.indices.contains(byte))
        data[byte] ^= 1
        try data.write(to: binary)
        finding = try #require(fixture.analyze(folder).with(.binaryExecutable).first)
        #expect(finding.severity == .critical)
        #expect(finding.explanation.contains("invalid"))
    }

    private func codesign(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
}
