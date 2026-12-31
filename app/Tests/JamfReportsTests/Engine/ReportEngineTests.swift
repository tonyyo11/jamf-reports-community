import Foundation
import XCTest
import CryptoKit
@testable import JamfReports

final class ReportEngineTests: XCTestCase {

    /// Filename stamp 1h ago for snapshots feeding the DIGEST path: its
    /// cache-age gate reads the FILENAME timestamp (2.6, synced-storage mtimes
    /// lie), so a pinned old stamp reads as expired cache and the summary is
    /// silently suppressed. Sheet-path snapshots (audit, update-status) pass
    /// maxCacheAgeHours 0 and can keep pinned stamps.
    private var recentStamp: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        return f.string(from: Date().addingTimeInterval(-3600))
    }

    // MARK: - resolveOutputURL

    func testResolveOutputURLAddsTimestampWhenEnabled() throws {
        var config = ReportConfig()
        config.output = OutputConfig()
        config.output?.outputDir = "/tmp/reports"
        config.output?.timestampOutputs = true

        let engine = ReportEngine(config: config, dataDir: URL(fileURLWithPath: "/tmp"))
        let url = try engine.resolveOutputURL(stem: "JamfReport")

        XCTAssertTrue(url.lastPathComponent.hasPrefix("JamfReport_"))
        XCTAssertTrue(url.pathExtension == "xlsx")
    }

    func testResolveOutputURLNoTimestampWhenDisabled() throws {
        var config = ReportConfig()
        config.output = OutputConfig()
        config.output?.outputDir = "/tmp/reports"
        config.output?.timestampOutputs = false

        let engine = ReportEngine(config: config, dataDir: URL(fileURLWithPath: "/tmp"))
        let url = try engine.resolveOutputURL(stem: "JamfReport")

        XCTAssertEqual(url.lastPathComponent, "JamfReport.xlsx")
    }

    func testResolveOutputURLUsesDefaultDirWhenUnset() throws {
        let config = ReportConfig()
        let engine = ReportEngine(config: config, dataDir: URL(fileURLWithPath: "/tmp"))
        let url = try engine.resolveOutputURL(stem: "test")

        // Without explicit output_dir, path should contain "Generated Reports".
        XCTAssertTrue(url.path.contains("Generated Reports"))
    }

    // MARK: - PR-10 / threat-model T-11: strict-manifest pre-flight

    /// `jamf_cli.require_manifest: true` + a tampered snapshot must abort
    /// the whole generate run with `snapshotIntegrityViolation`, not just
    /// skip the affected sheet. Closes the GUI false-promise gap where the
    /// "Require snapshot manifest" toggle previously had no effect on the
    /// Swift engine path.
    func testGenerateAbortsOnSnapshotMismatchWhenRequireManifestEnabled() async throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-mismatch-\(UUID().uuidString)")
        let auditDir = dataDir.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let snapshot = auditDir.appendingPathComponent("audit_20260101T000000.json")
        let originalData = Data(#"{"ok":true}"#.utf8)
        try originalData.write(to: snapshot)

        // Manifest pinned to original hash; we then overwrite the snapshot
        // to simulate tampering between collect (manifest write) and generate.
        let originalHash = SHA256.hash(data: originalData)
            .map { String(format: "%02x", $0) }.joined()
        let manifest = auditDir.appendingPathComponent(SnapshotManifest.fileName)
        let manifestPayload: [String: Any] = [
            "algorithm": "sha256",
            "files": [snapshot.lastPathComponent: originalHash],
        ]
        let manifestData = try JSONSerialization.data(
            withJSONObject: manifestPayload, options: [.sortedKeys]
        )
        try manifestData.write(to: manifest)
        try Data(#"{"ok":false}"#.utf8).write(to: snapshot)

        var config = ReportConfig()
        var jamfCLI = JamfCLIConfig()
        jamfCLI.requireManifest = true
        config.jamfCli = jamfCLI

        let engine = ReportEngine(config: config, dataDir: dataDir)
        let outURL = dataDir.appendingPathComponent("out.xlsx")

        do {
            try await engine.generate(outputURL: outURL, locateJamfCLI: { nil })
            XCTFail("Expected snapshotIntegrityViolation, generate returned cleanly")
        } catch let ReportEngineError.snapshotIntegrityViolation(summary, _) {
            XCTAssertEqual(summary.mismatch, 1)
            XCTAssertEqual(summary.corrupt, 0)
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path),
                       "Workbook must not be written when pre-flight aborts")
    }

    /// `.absent` and `.omitted` results must NOT trip strict mode — they
    /// represent legacy snapshots and partial collects that can't be
    /// retroactively verified. Only `.mismatch` and `.corrupt` should abort.
    func testGeneratePermitsAbsentManifestEvenWhenRequireManifestEnabled() async throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-absent-\(UUID().uuidString)")
        let auditDir = dataDir.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // Snapshot with no sibling manifest — `.absent`, the legacy case.
        let snapshot = auditDir.appendingPathComponent("audit_20260101T000000.json")
        try Data(#"{"ok":true}"#.utf8).write(to: snapshot)

        var config = ReportConfig()
        var jamfCLI = JamfCLIConfig()
        jamfCLI.requireManifest = true
        config.jamfCli = jamfCLI

        let engine = ReportEngine(config: config, dataDir: dataDir)
        let outURL = dataDir.appendingPathComponent("out.xlsx")

        // Should NOT throw snapshotIntegrityViolation. May skip sheets due
        // to schema mismatch — the test goal is "didn't pre-flight-abort."
        try await engine.generate(outputURL: outURL, locateJamfCLI: { nil })
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path),
                      "Workbook should be written when only .absent results exist")
    }

    /// HTML generation (a primary GUI entry point) must also enforce the
    /// pre-flight. Catches the security-reviewer 2nd-review M-01 finding
    /// where `generateHTML` was originally exempt from strict-mode checks.
    func testGenerateHTMLAbortsOnSnapshotMismatchWhenRequireManifestEnabled() async throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-html-\(UUID().uuidString)")
        let auditDir = dataDir.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let snapshot = auditDir.appendingPathComponent("audit_20260101T000000.json")
        let originalData = Data(#"{"ok":true}"#.utf8)
        try originalData.write(to: snapshot)
        let originalHash = SHA256.hash(data: originalData)
            .map { String(format: "%02x", $0) }.joined()
        let manifest = auditDir.appendingPathComponent(SnapshotManifest.fileName)
        try JSONSerialization.data(withJSONObject: [
            "algorithm": "sha256",
            "files": [snapshot.lastPathComponent: originalHash],
        ], options: [.sortedKeys]).write(to: manifest)
        try Data(#"{"ok":false}"#.utf8).write(to: snapshot)

        var config = ReportConfig()
        var jamfCLI = JamfCLIConfig()
        jamfCLI.requireManifest = true
        config.jamfCli = jamfCLI

        let outURL = dataDir.appendingPathComponent("out.html")

        do {
            try await ReportEngine.generateHTML(
                config: config, dataDir: dataDir, outputURL: outURL
            )
            XCTFail("Expected snapshotIntegrityViolation, generateHTML returned cleanly")
        } catch ReportEngineError.snapshotIntegrityViolation { /* expected */ }

        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path),
                       "HTML must not be written when pre-flight aborts")
    }

    /// schoolGenerate must enforce strict-mode pre-flight too — school
    /// snapshots share the same workspace data dir and manifest discipline.
    func testGenerateSchoolAbortsOnSnapshotMismatchWhenRequireManifestEnabled() async throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-school-\(UUID().uuidString)")
        let auditDir = dataDir.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let snapshot = auditDir.appendingPathComponent("audit_20260101T000000.json")
        let originalData = Data(#"{"ok":true}"#.utf8)
        try originalData.write(to: snapshot)
        let originalHash = SHA256.hash(data: originalData)
            .map { String(format: "%02x", $0) }.joined()
        let manifest = auditDir.appendingPathComponent(SnapshotManifest.fileName)
        try JSONSerialization.data(withJSONObject: [
            "algorithm": "sha256",
            "files": [snapshot.lastPathComponent: originalHash],
        ], options: [.sortedKeys]).write(to: manifest)
        try Data(#"{"ok":false}"#.utf8).write(to: snapshot)

        var config = ReportConfig()
        var jamfCLI = JamfCLIConfig()
        jamfCLI.requireManifest = true
        config.jamfCli = jamfCLI

        let outURL = dataDir.appendingPathComponent("out.xlsx")

        do {
            _ = try await ReportEngine.schoolGenerate(
                config: config, dataDir: dataDir, outputURL: outURL
            )
            XCTFail("Expected snapshotIntegrityViolation, schoolGenerate returned cleanly")
        } catch ReportEngineError.snapshotIntegrityViolation { /* expected */ }

        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path),
                       "School workbook must not be written when pre-flight aborts")
    }

    /// The stop message lists the folders that failed: five at most, each name on one line.
    func testTheStopMessageListsTheFoldersThatFailed() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-names-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }
        var config = ReportConfig()
        config.jamfCli = JamfCLIConfig()
        config.jamfCli?.requireManifest = true

        func plant(_ kind: String) throws {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("[]".utf8).write(to: folder.appendingPathComponent("a_20260101T000000.json"))
            try Data("{ not json".utf8)
                .write(to: folder.appendingPathComponent(SnapshotManifest.fileName))
        }
        func message() -> String {
            do {
                try ReportEngine.preflightStrictManifestCheck(config: config, dataDir: dataDir)
                return "no stop"
            } catch { return error.englishDescription }
        }

        try plant("computers-list")
        XCTAssertTrue(message().contains(": 1 corrupt manifest (computers-list). "), message())
        XCTAssertTrue(message().hasSuffix(
            " If that does not clear it, move the folder that failed out of the data folder."),
            message())

        for kind in ["k1", "k2", "k3", "k4", "k5", "a\nb"] { try plant(kind) }
        XCTAssertTrue(message().contains(
            ": 7 corrupt manifest (ab, computers-list, k1, k2, k3 and 2 more). "), message())
        XCTAssertFalse(message().contains("\n"), message())
    }

    /// Pre-flight must be a no-op when `require_manifest: false` (the
    /// default). Same tampered setup as the strict-mode test, but
    /// permissive config — generate must complete and write the workbook.
    func testGeneratePermitsMismatchWhenRequireManifestDisabled() async throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("preflight-permissive-\(UUID().uuidString)")
        let auditDir = dataDir.appendingPathComponent("audit", isDirectory: true)
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let snapshot = auditDir.appendingPathComponent("audit_20260101T000000.json")
        let originalData = Data(#"{"ok":true}"#.utf8)
        try originalData.write(to: snapshot)
        let originalHash = SHA256.hash(data: originalData)
            .map { String(format: "%02x", $0) }.joined()
        let manifest = auditDir.appendingPathComponent(SnapshotManifest.fileName)
        let manifestPayload: [String: Any] = [
            "algorithm": "sha256",
            "files": [snapshot.lastPathComponent: originalHash],
        ]
        try JSONSerialization.data(withJSONObject: manifestPayload, options: [.sortedKeys])
            .write(to: manifest)
        try Data(#"{"ok":false}"#.utf8).write(to: snapshot)

        // Default config — require_manifest is false / unset.
        let config = ReportConfig()
        let engine = ReportEngine(config: config, dataDir: dataDir)
        let outURL = dataDir.appendingPathComponent("out.xlsx")

        try await engine.generate(outputURL: outURL, locateJamfCLI: { nil })
        XCTAssertTrue(FileManager.default.fileExists(atPath: outURL.path),
                      "Permissive mode must not abort on mismatch")
    }

    // MARK: - saveSnapshot: manifest write failure must be observable (2.6 Fix 1)

    /// A `SnapshotManifest.record` failure under `require_manifest` must not be
    /// near-invisible: the snapshot itself still saves (collect keeps going),
    /// but the failure now surfaces on the collect stream (Run History), not
    /// just a `.warning`-level Console.app line. Simulated by marking an
    /// existing `manifest.json` user-immutable (uchg) — `replaceItemAt` then
    /// throws even for the owner, while sibling writes in the same folder
    /// (the snapshot itself, the temp manifest file) are unaffected. (A
    /// directory at the manifest path does NOT work: `replaceItemAt` replaces
    /// an empty directory without error.)
    func testSaveSnapshotSurfacesManifestWriteFailureOnCollectStream() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("manifest-write-fail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let kind = "audit"
        let kindDir = dataDir.appendingPathComponent(kind, isDirectory: true)
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let manifestPath = kindDir.appendingPathComponent(SnapshotManifest.fileName)
        try Data("junk".utf8).write(to: manifestPath)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: manifestPath.path)
        defer {
            try? FileManager.default.setAttributes(
                [.immutable: false], ofItemAtPath: manifestPath.path
            )
        }

        let capture = LogCapture()
        try ReportEngine.saveSnapshot(
            data: Data(#"{"ok":true}"#.utf8), kind: kind, dataDir: dataDir,
            recordManifest: true, onLine: { capture.append($0) }
        )

        let savedSnapshots = try FileManager.default.contentsOfDirectory(
            at: kindDir, includingPropertiesForKeys: nil
        ).filter {
            $0.pathExtension == "json" && $0.lastPathComponent != SnapshotManifest.fileName
        }
        XCTAssertEqual(savedSnapshots.count, 1,
                       "The snapshot itself must still be saved despite the manifest failure")

        let lines = capture.snapshot()
        XCTAssertTrue(
            lines.contains {
                $0.level == .warn
                    && $0.text.contains("manifest write failed")
                    && $0.text.contains(kind)
            },
            "Manifest write failure must be observable on the collect stream, not just Console.app"
        )
        XCTAssertTrue(
            lines.contains { $0.text.hasSuffix("this snapshot's checksum was not saved") },
            lines.map(\.text).joined(separator: "\n")
        )
    }

    // MARK: - generate() — no cached data

    func testGenerateRefusesWhenNothingWasCollected() async throws {
        // Changed for 3.0. From 2026-05 the always-on Cover and Compliance Posture sheets were
        // saved as a diagnostic workbook; it ended as a success, held only dashes and became the
        // newest report. 2.2.0 already promised a refusal in place of an empty report.
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        let config = ReportConfig()
        let engine = ReportEngine(config: config, dataDir: emptyDir)
        let outURL = emptyDir.appendingPathComponent("out.xlsx")

        do {
            try await engine.generate(outputURL: outURL, locateJamfCLI: { nil })
            XCTFail("a report of nothing was written")
        } catch ReportEngineError.noCachedData(let dir, let refused) {
            XCTAssertEqual(dir, emptyDir)
            XCTAssertNil(refused)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outURL.path))
    }

    // MARK: - Fix 1: staleCount uses stale_device_days threshold, not the server stale flag

    /// `summary.json` staleCount must agree with StaleDeviceService when using the
    /// configured `stale_device_days`. Devices with `stale: true` but
    /// `days_since_checkin < stale_device_days` must NOT be counted.
    func testSummaryStaleCountUsesThresholdNotServerFlag() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stale-count-threshold-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // Write a minimal security snapshot so buildSummaryFromCLI can derive totalDevices.
        let secDir = dataDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)
        let secPayload = """
        [{"section":"summary","data":{"total_devices":3,"filevault_encrypted":3,
          "sip_enabled":3,"firewall_enabled":3,"gatekeeper_enabled":3}}]
        """
        try Data(secPayload.utf8).write(
            to: secDir.appendingPathComponent("security_\(recentStamp).json"))

        // Write device-compliance with:
        //   - device A: server flag stale=true, but only 10 days since checkin → NOT stale at 30d
        //   - device B: stale=false, but 45 days since checkin → stale at 30d threshold
        //   - device C: stale=true, 50 days since checkin → stale at both definitions
        let compDir = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)
        let compPayload = """
        [
          {"name":"A","serial":"AAA","managed":true,"stale":true,"days_since_checkin":10},
          {"name":"B","serial":"BBB","managed":true,"stale":false,"days_since_checkin":45},
          {"name":"C","serial":"CCC","managed":true,"stale":true,"days_since_checkin":50}
        ]
        """
        try Data(compPayload.utf8).write(
            to: compDir.appendingPathComponent("device-compliance_\(recentStamp).json"))

        // Config with default stale_device_days = 30.
        let config = ReportConfig()
        let engine = ReportEngine(config: config, dataDir: dataDir)

        let summariesDir = dataDir.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        engine.emitSummaryJSON(summariesDir: summariesDir, day: .testNoon)

        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let summaryFile = summariesDir.appendingPathComponent("summary_\(today).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: summaryFile.path),
                      "Summary JSON must be written")

        let data = try Data(contentsOf: summaryFile)
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let staleCount = try XCTUnwrap(obj["staleCount"] as? Int)

        // Only B (45d) and C (50d) exceed the 30-day threshold. A (10d) does not,
        // even though its server-side `stale` flag is true.
        XCTAssertEqual(staleCount, 2,
            "staleCount must be 2 (B+C exceed 30d) — A has stale=true but only 10 days")
    }

    /// Regression for the always-0 staleCount bug: current jamf-cli emits
    /// `days_since_contact` (a String), NOT the legacy `days_since_checkin`, so
    /// the old checkin-only filter read nil for every row and reported 0 stale.
    /// The summary must count real stale devices from the production shape, and
    /// fall back to the `stale` flag only when no day count is present.
    func testSummaryStaleCountUsesDaysSinceContactProdShape() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stale-count-contact-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let secDir = dataDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)
        let secPayload = """
        [{"section":"summary","data":{"total_devices":5,"filevault_encrypted":5,
          "sip_enabled":5,"firewall_enabled":5,"gatekeeper_enabled":5}}]
        """
        try Data(secPayload.utf8).write(
            to: secDir.appendingPathComponent("security_\(recentStamp).json"))

        // Production shape: `days_since_contact` is a STRING; no `days_since_checkin`.
        //   A: "10" fresh, stale flag true  → NOT stale at 30 (day count wins over flag)
        //   B: "45"                          → stale
        //   C: "4160" (real prod value)      → stale
        //   D: no day count, stale=true      → stale via `stale` fallback
        //   E: no day count, stale=false     → NOT stale
        let compDir = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)
        let compPayload = """
        [
          {"name":"A","serial":"","managed":true,"stale":true,"days_since_contact":"10","last_contact":"2026-07-01T00:00:00Z"},
          {"name":"B","serial":"","managed":true,"stale":false,"days_since_contact":"45"},
          {"name":"C","serial":"","managed":true,"stale":true,"days_since_contact":"4160"},
          {"name":"D","serial":"","managed":true,"stale":true},
          {"name":"E","serial":"","managed":true,"stale":false}
        ]
        """
        try Data(compPayload.utf8).write(
            to: compDir.appendingPathComponent("device-compliance_\(recentStamp).json"))

        let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        let summariesDir = dataDir.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        engine.emitSummaryJSON(summariesDir: summariesDir, day: .testNoon)

        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let summaryFile = summariesDir.appendingPathComponent("summary_\(today).json")
        let obj = try XCTUnwrap(
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: summaryFile)) as? [String: Any])
        let staleCount = try XCTUnwrap(obj["staleCount"] as? Int)

        // B (45d) + C (4160d) + D (stale flag, no day count) = 3. The old
        // days_since_checkin-only filter would have reported 0.
        XCTAssertEqual(staleCount, 3,
            "staleCount must count B+C (days_since_contact) and D (stale fallback)")
    }

    /// "More than N days": a Mac at exactly the threshold is not counted, one day later is.
    func testSummaryStaleCountIsMoreThanTheThresholdNotAtIt() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stale-count-boundary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let secDir = dataDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)
        try Data("""
        [{"section":"summary","data":{"total_devices":4,"filevault_encrypted":4,
          "sip_enabled":4,"firewall_enabled":4,"gatekeeper_enabled":4}}]
        """.utf8).write(to: secDir.appendingPathComponent("security_\(recentStamp).json"))

        let compDir = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)
        try Data("""
        [
          {"name":"A","serial":"A1","managed":true,"stale":true,"days_since_contact":"29"},
          {"name":"B","serial":"B1","managed":true,"stale":true,"days_since_contact":"30"},
          {"name":"C","serial":"C1","managed":true,"stale":true,"days_since_contact":"31"},
          {"name":"D","serial":"D1","managed":true,"stale":true,"days_since_contact":"32"}
        ]
        """.utf8).write(to: compDir.appendingPathComponent("device-compliance_\(recentStamp).json"))

        let summariesDir = dataDir.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        ReportEngine(config: ReportConfig(), dataDir: dataDir)
            .emitSummaryJSON(summariesDir: summariesDir, day: .testNoon)

        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let obj = try XCTUnwrap(
            try JSONSerialization.jsonObject(
                with: Data(contentsOf: summariesDir.appendingPathComponent("summary_\(today).json"))
            ) as? [String: Any])
        XCTAssertEqual(obj["staleCount"] as? Int, 2,
            "31 and 32 days are more than 30; 29 and exactly 30 are not")
    }

    /// The summary's staleCount must agree with the record's stale rule, which the Devices list
    /// applies to each Mac.
    func testSummaryStaleCountAgreesWithTheRecordsStaleRule() throws {
        let staleDays = 30
        var buf: [DeviceInventoryRecord] = []
        // 2 devices under the threshold.
        var r1 = DeviceInventoryRecord.empty(id: "r1", source: "test")
        r1.daysSinceContact = 10
        var r2 = DeviceInventoryRecord.empty(id: "r2", source: "test")
        r2.daysSinceContact = 29
        // One at exactly the threshold (not stale) and two past it.
        var r3 = DeviceInventoryRecord.empty(id: "r3", source: "test")
        r3.daysSinceContact = 30
        var r4 = DeviceInventoryRecord.empty(id: "r4", source: "test")
        r4.daysSinceContact = 90
        var r5 = DeviceInventoryRecord.empty(id: "r5", source: "test")
        r5.daysSinceContact = 200
        buf.append(contentsOf: [r1, r2, r3, r4, r5])
        let records = buf

        // The record's stale rule is what the Devices list applies.
        let devSnapshot = DeviceInventorySnapshot(
            devices: records, patchTitles: [], sourceFiles: [], warnings: [],
            generatedDate: nil, isDemo: false)
        let rule = StaleRule(days: staleDays, basis: devSnapshot.staleBasis)
        let uiStaleCount = devSnapshot.devices.filter { $0.isStale(rule, now: Date()) }.count

        // The summary engine counts device-compliance rows through
        // `DeviceComplianceRow.isStale(atDays:)`. Synthesize the matching rows.
        let compRows = records.compactMap { r -> [String: Any]? in
            guard let d = r.daysSinceContact else { return nil }
            return ["name": r.id, "serial": "", "managed": true,
                    "stale": d > staleDays, "days_since_contact": String(d)]
        }
        let decoded = try JSONDecoder().decode(
            [DeviceComplianceRow].self, from: JSONSerialization.data(withJSONObject: compRows))
        let engineStaleCount = decoded.filter { $0.isStale(atDays: staleDays) }.count
        XCTAssertEqual(engineStaleCount, 2, "90 and 200 days are stale; 30 is not")

        XCTAssertEqual(engineStaleCount, uiStaleCount,
            "Engine staleCount (\(engineStaleCount)) must match the Devices list count " +
            "(\(uiStaleCount)) for the same threshold (\(staleDays)d)")
    }

    // MARK: - Fix 2: snapshotSubtitle surfaces data age for stale-risk sheets

    /// When the snapshot file is older than today, the subtitle must contain
    /// "Data as of: " with the snapshot date.
    func testSnapshotSubtitleIncludesDataAsOfWhenStale() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-subtitle-stale-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // Write a snapshot file and backdate its mtime to yesterday.
        let kindDir = dataDir.appendingPathComponent("update-status", isDirectory: true)
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let snapFile = kindDir.appendingPathComponent("update-status_20260101T000000.json")
        try Data("[]".utf8).write(to: snapFile)
        // Set mtime 2 days back so it is definitely not today.
        let twoDaysAgo = Date().calendarDays(ago: 2)
        try FileManager.default.setAttributes(
            [.modificationDate: twoDaysAgo], ofItemAtPath: snapFile.path)

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(
            config: ReportConfig(), dataDir: dataDir, workbook: workbook)
        let ts = ISO8601DateFormatter().string(from: Date())
        let subtitle = dashboard.snapshotSubtitle(names: ["update-status"], generated: ts)

        XCTAssertTrue(subtitle.contains("Data as of:"),
            "Subtitle must contain 'Data as of:' for a stale snapshot; got: \(subtitle)")
    }

    /// When the snapshot file was collected today, the subtitle must NOT contain
    /// a "Data as of" clause (the data is current).
    func testSnapshotSubtitleOmitsDataAsOfWhenFresh() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-subtitle-fresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dataDir) }

        let kindDir = dataDir.appendingPathComponent("update-status", isDirectory: true)
        try FileManager.default.createDirectory(at: kindDir, withIntermediateDirectories: true)
        let snapFile = kindDir.appendingPathComponent("update-status_today.json")
        try Data("[]".utf8).write(to: snapFile)
        // mtime is "now" — no explicit backdate needed.

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(
            config: ReportConfig(), dataDir: dataDir, workbook: workbook)
        let ts = ISO8601DateFormatter().string(from: Date())
        let subtitle = dashboard.snapshotSubtitle(names: ["update-status"], generated: ts)

        XCTAssertFalse(subtitle.contains("Data as of:"),
            "Subtitle must NOT contain 'Data as of:' for a fresh snapshot; got: \(subtitle)")
    }

    /// When no snapshot exists the subtitle falls back to "Generated: <ts>" only.
    func testSnapshotSubtitleFallsBackWhenNoSnapshot() throws {
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("snapshot-subtitle-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }

        let workbook = Workbook(accentColor: "#2D5EA2")
        let dashboard = CoreDashboard(
            config: ReportConfig(), dataDir: emptyDir, workbook: workbook)
        let ts = "2026-06-05T12:00:00Z"
        let subtitle = dashboard.snapshotSubtitle(names: ["update-status"], generated: ts)

        XCTAssertEqual(subtitle, "Generated: \(ts)",
            "Subtitle must be exactly 'Generated: <ts>' when no snapshot exists")
    }

    // MARK: - PR-18: emitSummaryJSON logging surfaces silent early-return paths

    /// When a same-day `summary_*.json` already exists and is valid,
    /// `emitSummaryJSON` correctly leaves it in place — but the prior silent
    /// behavior left operators wondering why Refresh wasn't clearing the
    /// StaleDataBanner. The fix emits a `[info]` line so the reason is visible
    /// in Run logs.
    func testEmitSummaryJSONLogsInfoWhenSameDaySummaryAlreadyExists() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("emit-summary-skip-\(UUID().uuidString)")
        let summariesDir = dataDir.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // Seed today's summary so emit will short-circuit.
        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let existing = summariesDir.appendingPathComponent("summary_\(today).json")
        let payload: [String: Any] = [
            "date": today, "totalDevices": 42, "source": "jamf-cli",
        ]
        try JSONSerialization.data(withJSONObject: payload).write(to: existing)

        let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        let captured = LogCapture()
        engine.emitSummaryJSON(summariesDir: summariesDir, day: .testNoon) { line in
            captured.append(line)
        }

        let lines = captured.snapshot()
        XCTAssertTrue(
            lines.contains { $0.level == .info && $0.text.contains("already exists") },
            "Expected an [info] log line explaining the same-day skip; got: \(lines.map(\.text))"
        )
    }

    /// When no cached jamf-cli snapshots exist, `buildSummaryFromCLI` returns
    /// nil and no summary file is written. PR-18 surfaces a `[warn]` log line
    /// so operators understand why Generate succeeded but didn't refresh
    /// the trend chart or StaleDataBanner.
    func testEmitSummaryJSONLogsWarnWhenNoSnapshotsAvailable() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("emit-summary-empty-\(UUID().uuidString)")
        let summariesDir = dataDir.appendingPathComponent("summaries", isDirectory: true)
        try FileManager.default.createDirectory(at: summariesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // dataDir contains NO jamf-cli snapshot dirs — buildSummaryFromCLI
        // will return nil because every kind comes back empty.
        let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        let captured = LogCapture()
        engine.emitSummaryJSON(summariesDir: summariesDir, day: .testNoon) { line in
            captured.append(line)
        }

        let lines = captured.snapshot()
        XCTAssertTrue(
            lines.contains { $0.level == .warn && $0.text.contains("no jamf-cli snapshots") },
            "Expected a [warn] log line explaining no snapshots to summarize; got: \(lines.map(\.text))"
        )

        // No file should have been written.
        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let summaryFile = summariesDir.appendingPathComponent("summary_\(today).json")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: summaryFile.path),
            "No summary file should be written when there are no snapshots to summarize"
        )
    }

    // MARK: - inventoryCSV formula-injection guard

    /// The inventory CSV escapes cells with `StaleDeviceService.csvField`, so a cell starting
    /// with a tab is neutralised like one starting with `=`, and a clean one passes through.
    func testInventoryCSVNeutralisesFormulaAndTabCells() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-inventory-csv-\(UUID().uuidString)", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        let profile = "testonly-inventory-csv"
        let computers = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: computers, withIntermediateDirectories: true)
        let rows: [[String: String]] = [
            ["a": "\t=cmd|calc", "b": "=1+1", "c": #"=HYPERLINK("http://x")"#, "d": "MacBook Pro"],
        ]
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: computers.appendingPathComponent("computers_20260101T000000.json"))
        let output = root.appendingPathComponent("inventory.csv")

        try await ReportEngine.inventoryCSV(
            profile: profile, workspacePaths: WorkspacePaths.self, outputURL: output)

        let lines = try String(contentsOf: output, encoding: .utf8)
            .components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "a,b,c,d")
        XCTAssertEqual(lines.dropFirst().first,
                       "\t\t=cmd|calc,\t=1+1,\"\t=HYPERLINK(\"\"http://x\"\")\",MacBook Pro")
    }

    /// Sectioned `computers` rows (2.8.0 on) must fill `section.key` columns, with EA columns
    /// last and the EA matched through `general.name`.
    func testInventoryCSVFlattensSectionsAndMergesEAByGeneralName() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-inventory-flat-\(UUID().uuidString)", isDirectory: true)
        let saved = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer {
            if let saved { setenv("JRC_TEST_WORKSPACES_ROOT", saved, 1) }
            else { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
            try? FileManager.default.removeItem(at: root)
        }
        let profile = "testonly-inventory-flat"
        let dataDir = try WorkspacePaths.dataDir(for: profile)
        let computers = dataDir.appendingPathComponent("computers", isDirectory: true)
        let eaDir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
        for dir in [computers, eaDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let rows: [[String: Any]] = [[
            "id": "7", "udid": "U-1",
            "general": ["name": "Lab Mac", "remoteManagement": ["managed": true]],
            "hardware": ["totalRamMegabytes": 16384, "apps": ["a", "b"], "empty": [String: String]()],
        ]]
        try JSONSerialization.data(withJSONObject: rows)
            .write(to: computers.appendingPathComponent("computers_20260101T000000.json"))
        let eas: [[String: Any]] = [["device": "Lab Mac", "ea_name": "Dept", "value": "IT"]]
        try JSONSerialization.data(withJSONObject: eas)
            .write(to: eaDir.appendingPathComponent("ea-results_20260101T000000.json"))
        let output = root.appendingPathComponent("inventory.csv")

        try await ReportEngine.inventoryCSV(
            profile: profile, workspacePaths: WorkspacePaths.self, outputURL: output)

        let lines = try String(contentsOf: output, encoding: .utf8)
            .components(separatedBy: "\n")
        XCTAssertEqual(lines.first,
                       "general.name,general.remoteManagement.managed,hardware.totalRamMegabytes,id,udid,Dept")
        XCTAssertEqual(lines.dropFirst().first, "Lab Mac,true,16384,7,U-1,IT")
    }

    // MARK: - S2: collectPatchReleaseDates rejects an unsafe title id

    /// `titleId` lands in a bare positional argv slot in `collectPatchReleaseDates`;
    /// it must be refused via the same guard `singleDeviceDetail` already applies
    /// to device identifiers. `collectPatchReleaseDates` is a private engine
    /// function that spawns a real jamf-cli process, so it isn't independently
    /// invokable from a unit test — this pins the exact guard vectors the fix
    /// now checks before that argv slot is built.
    func testIsSafeDeviceIdentifierRejectsFlagLikePatchTitleIds() {
        XCTAssertFalse(CLIBridge.isSafeDeviceIdentifier("-p"))
        XCTAssertFalse(CLIBridge.isSafeDeviceIdentifier("--url=x"))
        XCTAssertFalse(CLIBridge.isSafeDeviceIdentifier(""))
        XCTAssertTrue(CLIBridge.isSafeDeviceIdentifier("123"))
    }

    // MARK: - Helpers

    /// Thread-safe collector for `@Sendable` log-line closures so Swift 6
    /// strict concurrency lets us aggregate emitted lines under a single
    /// captured reference.
    private final class LogCapture: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [CLIBridge.LogLine] = []

        func append(_ line: CLIBridge.LogLine) {
            lock.lock(); defer { lock.unlock() }
            lines.append(line)
        }

        func snapshot() -> [CLIBridge.LogLine] {
            lock.lock(); defer { lock.unlock() }
            return lines
        }
    }

    private var fixturesDir: URL { TestFixtures.root }

    // MARK: - Snapshot JSON gate

    /// Cobra prints parent help + exit 0 for unknown subcommands; that output
    /// must never be saved as a snapshot (it poisoned classic-macos-profiles
    /// when the upstream command was renamed).
    func testJSONPayloadRejectsCobraHelpText() {
        let helpText = Data("Commands for interacting with Jamf Pro\n\nUsage:\n  jamf-cli pro [command]\n".utf8)
        XCTAssertNil(ReportEngine.jsonPayload(from: helpText))

        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("[]".utf8)))
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("{\"a\": 1}".utf8)))
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("[{\"id\": 1}]".utf8)))

        // JSON fragments ("null", "0", string literals) must be accepted — parity
        // with Python's json.loads, which also accepts these forms.
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("null".utf8)))
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("0".utf8)))
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("\"text\"".utf8)))
    }

    /// schoolCollect and protectCollect save what the shared `jsonPayload` returns, as the Pro
    /// collect loop does — Cobra's exit-0 help text for a renamed/unsupported `school`/`protect`
    /// subcommand must never poison the cache.
    func testJSONPayloadRejectsCobraHelpTextForSchoolAndProtectCommands() {
        let schoolHelpText = Data(
            "Commands for interacting with Jamf School\n\nUsage:\n  jamf-cli school [command]\n".utf8
        )
        XCTAssertNil(ReportEngine.jsonPayload(from: schoolHelpText),
                       "School Cobra help text must be rejected as a snapshot payload")

        let protectHelpText = Data(
            "Commands for interacting with Jamf Protect\n\nUsage:\n  jamf-cli protect [command]\n".utf8
        )
        XCTAssertNil(ReportEngine.jsonPayload(from: protectHelpText),
                       "Protect Cobra help text must be rejected as a snapshot payload")

        // Valid JSON school/protect payloads must still pass the same gate.
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("[{\"id\": \"1\", \"name\": \"school-class\"}]".utf8)))
        XCTAssertNotNil(ReportEngine.jsonPayload(from: Data("[{\"id\": \"1\", \"type\": \"protect-alert\"}]".utf8)))
    }

    // MARK: - Fix 1: buildLiveKinds only includes actually-saved kinds

    /// A kind with exitCode==0 but a non-JSON body is NOT saved and must NOT
    /// appear in liveKinds. buildLiveKinds takes savedKinds (post-saveSnapshot),
    /// so the Cobra-help case is structurally excluded.
    func testBuildLiveKindsExcludesUnsavedKinds() {
        // "security" saved; "policies" had exit 0 but non-JSON body — not in savedKinds.
        let saved: Set<String> = ["security"]
        let result = ReportEngine.buildLiveKinds(savedKinds: saved, sofaRefreshed: false)
        XCTAssertTrue(result.contains("security"))
        XCTAssertFalse(result.contains("policies"), "Unsaved kind must not appear in liveKinds")
        XCTAssertFalse(result.contains("sofa"), "sofa absent when sofaRefreshed=false")
    }

    func testBuildLiveKindsSofaInsertedWhenRefreshSucceeded() {
        let saved: Set<String> = ["security"]
        let result = ReportEngine.buildLiveKinds(savedKinds: saved, sofaRefreshed: true)
        XCTAssertTrue(result.contains("sofa"), "sofa must be included when sofaRefreshed=true")
        XCTAssertTrue(result.contains("security"))
    }

    // MARK: - Fix 1+2: collectionSources end-to-end via emitSummaryJSON

    /// Verifies the three provenance states written into summary.json:
    ///   - A kind with a snapshot file AND in liveKinds → "live"
    ///   - A kind with a snapshot file NOT in liveKinds → "cache"
    ///   - A kind with no snapshot file → "absent"
    func testCollectionSourcesReflectsLiveCacheAbsent() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("collsrc-\(UUID().uuidString)", isDirectory: true)
        let summariesDir = dataDir.appendingPathComponent("summaries", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dataDir) }

        // Write a security snapshot so buildSummaryFromCLI produces totalDevices > 0.
        let secDir = dataDir.appendingPathComponent("security", isDirectory: true)
        try FileManager.default.createDirectory(at: secDir, withIntermediateDirectories: true)
        let secPayload = """
        [{"section":"summary","data":{"total_devices":10,"filevault_encrypted":8,
          "sip_enabled":10,"firewall_enabled":9,"gatekeeper_enabled":10}}]
        """
        try Data(secPayload.utf8).write(
            to: secDir.appendingPathComponent("security_\(recentStamp).json"))

        // Write a device-compliance snapshot for the "cache" case.
        let compDir = dataDir.appendingPathComponent("device-compliance", isDirectory: true)
        try FileManager.default.createDirectory(at: compDir, withIntermediateDirectories: true)
        try Data("""
        [{"name":"A","serial":"AA","managed":true,"stale":false,"days_since_checkin":5}]
        """.utf8).write(
            to: compDir.appendingPathComponent("device-compliance_\(recentStamp).json"))

        // liveKinds: "security" was fetched live; "device-compliance" was NOT (cache);
        // "patch-status" has no snapshot at all (absent).
        let liveKinds: Set<String> = ["security"]

        let engine = ReportEngine(config: ReportConfig(), dataDir: dataDir)
        engine.emitSummaryJSON(summariesDir: summariesDir, liveKinds: liveKinds, day: .testNoon)

        let today = SummaryJSONParser.dateFormatter.string(from: .testNoon)
        let summaryURL = summariesDir.appendingPathComponent("summary_\(today).json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: summaryURL.path))

        let data = try Data(contentsOf: summaryURL)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sources = try XCTUnwrap(obj["collectionSources"] as? [String: String],
                                    "collectionSources must be present when liveKinds is provided")

        XCTAssertEqual(sources["security"], "live",
                       "security was in liveKinds → must be 'live'")
        XCTAssertEqual(sources["device-compliance"], "cache",
                       "device-compliance has a file but was not in liveKinds → must be 'cache'")
        XCTAssertEqual(sources["patch-status"], "absent",
                       "patch-status has no snapshot → must be 'absent'")
    }

    // MARK: - initializeWorkspace default config

    func testInitializeWorkspaceDefaultConfigHasNoColumnsBlock() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReportEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try ReportEngine.initializeWorkspace(
            profile: "init-default", workspacesRoot: root, onLine: { _ in })

        let configURL = root.appendingPathComponent("init-default/config.yaml")
        let text = try String(contentsOf: configURL, encoding: .utf8)
        XCTAssertFalse(text.contains("columns:"), "columns is retired")
        // No jamf-cli in a test, so the profile's auth is unknown: no block, the old key.
        XCTAssertEqual(text, ScaffoldService.minimalConfigYAML(
            profile: "init-default", eas: [], workspace: .init(unreadable: true)))
        let config = try ConfigLoader.load(from: configURL)
        XCTAssertEqual(config.securityAgents?.count ?? 0, 0, "no example agents")
        XCTAssertEqual(config.customEas?.count ?? 0, 0, "no example EAs")
        XCTAssertFalse(text.contains("compliance:"), "no example compliance columns")
    }
}
