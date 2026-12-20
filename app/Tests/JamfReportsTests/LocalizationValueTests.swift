import XCTest
@testable import JamfReports

/// Translated text must never reach a report, a log line, a stored file or a comparison.
final class LocalizationValueTests: XCTestCase {
    private let marker = "\u{27E6}"

    /// A label the GUI reads first must still read English when a report reads it next: a
    /// `static let` froze the first language it was read in.
    func testLabelReadByTheGUIFirstStaysEnglishForAReport() {
        let labels: [() -> String] = [
            { SecurityControlPolicy.hardwareEncryptedFileVaultOffLabel },
            { SecurityControlPolicy.hardwareEncryptedFileVaultOffShortLabel },
            { BinaryMissing.shortLabel },
            { FailureCause.keychainLockedHint },
            { FailureCause.retiredGatewayHint },
            { FailureCause.serverTimeoutHint },
            { CLIBridge.keychainLockedDetail },
            { PlatformScopeLevel.organizationLevelReason },
        ]
        for label in labels {
            let shown = Localization.$isPseudo.withValue(true) { label() }
            XCTAssertTrue(shown.contains(marker), shown)
            let reported = Localization.$isPseudo.withValue(true) {
                Localization.english { label() }
            }
            XCTAssertFalse(reported.contains(marker), reported)
        }
    }

    func testEnglishDescriptionOfATranslatedErrorIsEnglish() {
        let error: Error = CLIBridgeError.tickLockHeld
        let text = Localization.$isPseudo.withValue(true) {
            (error.localizedDescription, error.englishDescription)
        }
        XCTAssertTrue(text.0.contains(marker), text.0)
        XCTAssertFalse(text.1.contains(marker), text.1)
    }

    /// Foundation writes its own errors' text in the process language, which `Localization.english`
    /// cannot change, so those carry their domain and code, which read the same in every
    /// language. The app's own error carries neither.
    func testEnglishDescriptionOfAFoundationErrorNamesItsDomainAndCode() {
        XCTAssertTrue(CocoaError(.fileNoSuchFile).englishDescription
            .hasSuffix(" (NSCocoaErrorDomain 4)"), CocoaError(.fileNoSuchFile).englishDescription)
        XCTAssertTrue(POSIXError(.ENOENT).englishDescription.hasSuffix(" (NSPOSIXErrorDomain 2)"))
        XCTAssertTrue(URLError(.timedOut).englishDescription.hasSuffix(" (NSURLErrorDomain -1001)"))
        let own: Error = CLIBridgeError.tickLockHeld
        XCTAssertEqual(own.englishDescription, Localization.english { own.localizedDescription })
        XCTAssertFalse(own.englishDescription.contains("Domain"))
    }

    /// The refusal text is logged and carried by `wrongProduct`, so it is English.
    func testProRefusalIsEnglish() throws {
        var resolved = ProfileAuthMethod.Resolved(authMethod: "platform", isTenantLevel: false)
        resolved.isOrganizationLevel = true
        let reason = try XCTUnwrap(Localization.$isPseudo.withValue(true) {
            resolved.proRefusal(profile: "Example", operation: "backup")
        })
        XCTAssertFalse(reason.contains(marker), reason)
        XCTAssertFalse(CollectRouter.schoolBackupReason(profile: "Example").contains(marker))
    }

    /// The app's own findings carry translated names, so their jump link goes by category.
    func testAppFindingsRouteByCategoryWhateverTheirName() {
        let names = ["Geräte mit fehlgeschlagenen Befehlen", "Contact gap name", "Mobile name"]
        let categories = ["Command health", "Contact gap", MobileFinding.category]
        let tabs: [Tab] = [.devices, .devices, .devices]
        for (index, category) in categories.enumerated() {
            let finding = AuditFinding(
                name: names[index], affected: 1, category: category,
                recommendation: "", severity: "WARNING")
            XCTAssertEqual(auditActionDestination(for: finding)?.tab, tabs[index], category)
        }
        let category = Localization.$isPseudo.withValue(true) { MobileFinding.category }
        XCTAssertFalse(category.contains(marker), "matched and sent to the AI input")
    }

    /// No `static let` holds text from `L`: it would keep the first language it was read in.
    func testNoStaticLetHoldsTranslatedText() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports")
        let pattern = try NSRegularExpression(
            pattern: #"static let \w+[^=\n]*=[ \t]*\n?[ \t]*\[?[ \t]*\n?[ \t]*\w*\(?(?<![\w.])L\("#)
        let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var hits: [String] = []
        for case let url as URL in files where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            if pattern.firstMatch(in: text, range: range) != nil { hits.append(url.lastPathComponent) }
        }
        XCTAssertEqual(hits, [])
    }

    /// A joined list carries "and", so it follows the app's language, not the system locale.
    func testJoinedListReadsEnglishForAReport() {
        XCTAssertEqual(Localization.english { Localization.joined(["A", "B", "C"]) }, "A, B, and C")
        XCTAssertEqual(Localization.english { Localization.joined(["A", "B"]) }, "A and B")
        XCTAssertEqual(Localization.english { Localization.joined([]) }, "")
    }
}

/// Words inside an `L` sentence follow `L`'s language, not the system locale.
final class LocalizationSentenceWordsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRelativeTimeAndListReadEnglishWhereTextLeavesTheApp() {
        Localization.english {
            XCTAssertEqual(Localization.relative(now.addingTimeInterval(-2 * 86_400), to: now), "2 days ago")
            XCTAssertEqual(Localization.relative(now.addingTimeInterval(-86_400), to: now), "yesterday")
            XCTAssertEqual(Localization.joined(["Patch", "Updates"]), "Patch and Updates")
            XCTAssertEqual(Localization.approximateAge(until: now.addingTimeInterval(1_200), now: now),
                           "in 20 minutes")
            XCTAssertEqual(Localization.approximateAge(since: now.addingTimeInterval(-1_200), now: now),
                           "20 minutes ago")
            // The second call reads a cached formatter and must say the same.
            XCTAssertEqual(Localization.approximateAge(since: now.addingTimeInterval(-1_200), now: now),
                           "20 minutes ago")
        }
    }

    /// The list and relative-time formatters are shared between threads (a sheet builds its text
    /// off the main actor while a screen draws), so one instance is never called twice at once.
    func testTheCachedFormattersAgreeWhenSeveralThreadsFormatAtOnce() {
        let date = now.addingTimeInterval(-3 * 3_600)
        let reference = now
        let (list, ago) = Localization.english {
            (Localization.joined(["Patch", "Updates", "Groups"]),
             Localization.relative(date, to: reference, named: false))
        }
        XCTAssertEqual(list, "Patch, Updates, and Groups")
        XCTAssertEqual(ago, "3 hours ago")
        let mismatches = NSLock()
        nonisolated(unsafe) var wrong = 0
        DispatchQueue.concurrentPerform(iterations: 400) { _ in
            let (gotList, gotAgo) = Localization.english {
                (Localization.joined(["Patch", "Updates", "Groups"]),
                 Localization.relative(date, to: reference, named: false))
            }
            if gotList != list || gotAgo != ago {
                mismatches.lock()
                wrong += 1
                mismatches.unlock()
            }
        }
        XCTAssertEqual(wrong, 0)
    }

    func testClaimExpiringWithinAMinuteReadsShortly() {
        Localization.english {
            XCTAssertEqual(Localization.approximateAge(until: now.addingTimeInterval(30), now: now), "shortly")
        }
    }

    func testRelativeTimeIsMarkedAsLTextWhenNotEnglishOnly() {
        let shown = Localization.$isPseudo.withValue(true) {
            Localization.approximateAge(until: now.addingTimeInterval(30), now: now)
        }
        XCTAssertTrue(shown.contains("\u{27E6}"), shown)
    }
}
