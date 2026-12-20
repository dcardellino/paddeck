import CoreImage
import Foundation
import Testing
@testable import PadDeckAgentCore

@Suite("Hook installer")
struct HookInstallerTests {
    func temporarySettings(_ contents: String?) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("paddeck-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("settings.json")
        if let contents { try contents.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    @Test func installsNextToExistingHooksAndUninstallsCleanly() throws {
        let existing = """
        {"model": "opus", "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "my-guard.sh"}]}]}}
        """
        let url = try temporarySettings(existing)
        let installer = HookInstaller(port: 47824, secret: "s3cret", permissionWait: 60, settingsURL: url)
        #expect(installer.status() == .notInstalled)

        let backup = try installer.install()
        #expect(backup != nil)
        #expect(installer.status() == .installed)

        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(settings["model"] as? String == "opus")
        let hooks = settings["hooks"] as! [String: Any]
        let preToolUse = hooks["PreToolUse"] as! [[String: Any]]
        #expect(preToolUse.count == 2)
        #expect((preToolUse[0]["hooks"] as! [[String: Any]])[0]["command"] as? String == "my-guard.sh")
        let permission = (hooks["PermissionRequest"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]]
        let command = permission[0]["command"] as! String
        #expect(command.contains("X-PadDeck-Secret: s3cret"))
        #expect(command.contains("http://127.0.0.1:47824/hooks/claude"))
        #expect(!command.contains(" >/dev/null"), "The permission hook's answer must reach Claude Code")
        #expect(permission[0]["timeout"] as? Int == 75)

        // Installing twice doesn't duplicate; a new secret shows as outdated until reinstalled.
        try installer.install()
        let again = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        #expect(((again["hooks"] as! [String: Any])["Stop"] as! [[String: Any]]).count == 1)
        #expect(HookInstaller(port: 47824, secret: "other", permissionWait: 60, settingsURL: url).status() == .outdated)

        try installer.uninstall()
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
        let remaining = after["hooks"] as! [String: Any]
        #expect(remaining.keys.sorted() == ["PreToolUse"])
        #expect(installer.status() == .notInstalled)
    }

    @Test func refusesToOverwriteInvalidJSON() throws {
        let url = try temporarySettings("{ not json")
        #expect(throws: HookInstaller.InstallError.self) {
            try HookInstaller(port: 1, secret: "x", permissionWait: 60, settingsURL: url).install()
        }
        #expect(try String(contentsOf: url, encoding: .utf8) == "{ not json")
    }

    @Test func createsTheFileWhenMissing() throws {
        let url = try temporarySettings(nil)
        let installer = HookInstaller(port: 47824, secret: "x", permissionWait: 60, settingsURL: url)
        #expect(try installer.install() == nil)
        #expect(installer.status() == .installed)
    }
}

@Suite("QR code")
struct QRCodeTests {
    /// The image must decode back to the link, which also proves the rows aren't mirrored.
    @Test func imageDecodesToTheLink() throws {
        let link = "paddeck://pair?v=1&id=0B5D&n=Mac&h=192.168.1.20,mac.local&p=50123&o=pair-abc&k=Zm9vYmFy"
        let code = try #require(QRCode(link))
        let image = try #require(code.cgImage(scale: 6))
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        let features = detector.features(in: CIImage(cgImage: image)).compactMap { $0 as? CIQRCodeFeature }
        #expect(features.first?.messageString == link)
        #expect(code.terminalString().contains("▀"))
    }
}
