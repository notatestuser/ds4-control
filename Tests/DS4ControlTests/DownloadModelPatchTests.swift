import XCTest

final class DownloadModelPatchTests: XCTestCase {
    private func source(_ relativePath: String) throws -> String {
        let testFile = URL(fileURLWithPath: #filePath)
        let root =
            testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testPatchScriptAppliesBothPatches() throws {
        let script = try source("scripts/apply-ds4-patches.sh")
        XCTAssertTrue(script.contains("ds4-think-max.patch"))
        XCTAssertTrue(script.contains("ds4-v41-1214-download.patch"))
    }

    func testDownloadPatchMovesBundledCLITo1214() throws {
        let patch = try source("patches/ds4-v41-1214-download.patch")
        XCTAssertTrue(patch.contains("DeepSeek-V4.1-Flash-1214-IQ2_XXS-Q2_K-imatrix.gguf"))
        XCTAssertTrue(patch.contains("DeepSeek-V4.1-Flash-1214-MXFP4-experts"))
        XCTAssertTrue(
            patch.contains("07a977bdf3306897096716567312682c7fa89a4592b65e292c78a4dce2b08a0e"))

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let scriptURL = tmp.appendingPathComponent("download_model.sh")
        FileManager.default.createFile(atPath: scriptURL.path, contents: nil)
        let showOut = try FileHandle(forWritingTo: scriptURL)
        let show = Process()
        show.currentDirectoryURL = root
        show.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        show.arguments = ["-C", "external/ds4", "show", "HEAD:download_model.sh"]
        show.standardOutput = showOut
        let showErr = Pipe()
        show.standardError = showErr
        try show.run()
        show.waitUntilExit()
        try showOut.close()
        XCTAssertEqual(
            show.terminationStatus, 0,
            String(data: showErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")

        let apply = Process()
        apply.currentDirectoryURL = tmp
        apply.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        apply.arguments = [
            "apply", root.appendingPathComponent("patches/ds4-v41-1214-download.patch").path,
        ]
        let applyErr = Pipe()
        apply.standardError = applyErr
        try apply.run()
        apply.waitUntilExit()
        XCTAssertEqual(
            apply.terminationStatus, 0,
            String(data: applyErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")

        let patched = try String(contentsOf: scriptURL, encoding: .utf8)
        XCTAssertFalse(patched.contains("DeepSeek-V4.1-Flash-1017"))
        XCTAssertTrue(patched.contains("DeepSeek-V4.1-Flash-1214-IQ2_XXS-Q2_K-imatrix.gguf"))
        XCTAssertTrue(patched.contains("DeepSeek-V4.1-Flash-1214-MXFP4-experts"))
        XCTAssertTrue(patched.contains("DeepSeek V4.1 Flash 1214 MXFP4 routed experts"))
        XCTAssertTrue(patched.contains("expected_bytes=49353784352"))
        XCTAssertTrue(
            patched.contains("expected_sha=07a977bdf3306897096716567312682c7fa89a4592b65e292c78a4dce2b08a0e"))
        // Q4 and the original vision encoder stay on their own release.
        XCTAssertTrue(patched.contains("DS41_Q4_FILE=\"DeepSeek-V4.1-Flash-Q4.gguf\""))
        XCTAssertTrue(patched.contains("DS41_VISION_FILE=\"DeepSeek-V4.1-Flash-Vision.gguf\""))
    }
}
