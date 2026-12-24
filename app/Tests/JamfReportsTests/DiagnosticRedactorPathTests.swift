import XCTest
@testable import JamfReports

/// A shared log, a bundle and `check` output print folder paths, and a cloud folder's name often
/// holds the organisation.
final class DiagnosticRedactorPathTests: XCTestCase {
    func testACloudFolderNameKeepsItsProviderAndLosesTheRest() {
        let text = DiagnosticRedactor().redactText(
            "data_dir: /Users/jdoe/Library/CloudStorage/OneDrive-Contoso Inc/Jamf/data\n"
                + "also /Users/jdoe/OneDrive - Contoso/Jamf and "
                + "/Users/jdoe/Library/CloudStorage/OneDrive-SharedLibraries-Contoso/Jamf")

        XCTAssertFalse(text.contains("Contoso"), text)
        XCTAssertFalse(text.contains("jdoe"), text)
        XCTAssertTrue(text.contains("/Library/CloudStorage/OneDrive-org-"), text)
        XCTAssertTrue(text.contains("/Jamf/data"), text)
    }

    func testTheWordsAfterACloudFolderNameStay() {
        let text = DiagnosticRedactor().redactText(
            "OneDrive-Contoso is offline, retrying: /Users/jdoe/Library/CloudStorage/OneDrive-Contoso"
                + " is offline\nalso /Users/jdoe/OneDrive - Contoso Corp East/Jamf")

        XCTAssertTrue(text.contains(" is offline\n"), text)
        XCTAssertFalse(text.contains("Corp East"), text)
        XCTAssertFalse(text.contains("CloudStorage/OneDrive-Contoso"), text)
    }

    func testAHomePathWithSomethingInFrontIsNotThisHome() {
        let text = DiagnosticRedactor(home: "/home/jane").redactText("/mnt/x/home/jane/y")

        XCTAssertEqual(text, "/mnt/x/home/jane/y")
    }

    /// A sentence naming a folder someone chose leaves the Mac without the folder's name.
    func testASentenceNamingAChosenFolderLosesTheFolder() {
        let redactor = DiagnosticRedactor()
        let sentences = [
            "[error] “r.xlsx” could not be written in the folder “AcmeReports”: disk full",
            "You don’t have permission to save “r.xlsx” in the folder “AcmeReports”.",
            "[warn] output.output_dir \"/opt/AcmeShare/Out\" is not used: a link",
            "[warn] retention.archive_dir \"AcmeReports\" is not used: a link",
            "[warn] Could not create archive dir AcmeReports: permission denied",
            "Disallowed absolute path: /opt/AcmeShare/Out",
            "World-readable folder: /opt/shared/AcmeReports",
            "Path '../AcmeReports' escapes workspace root ws",
        ]

        for sentence in sentences {
            let text = redactor.redactText(sentence)
            XCTAssertFalse(text.contains("Acme"), text)
            XCTAssertTrue(text.contains("REDACTED_FOLDER"), text)
        }
        XCTAssertTrue(redactor.redactText(sentences[0]).contains("“r.xlsx”"))
        XCTAssertTrue(redactor.redactText(sentences[0]).contains("disk full"))
    }

    /// The failed report write's sentence, from the type that writes it, so a change of its
    /// wording reaches the mask here.
    func testTheFailedReportWriteSentenceLosesItsFolder() {
        let failure = ReportWriteFailure(
            file: "r.xlsx", folder: "AcmeReports", underlying: CocoaError(.fileWriteNoPermission))

        let text = DiagnosticRedactor().redactText(failure.englishDescription)

        XCTAssertFalse(text.contains("AcmeReports"), text)
        XCTAssertTrue(text.contains("in the folder “REDACTED_FOLDER”: "), text)
    }

    /// A folder's name may hold the mark its sentence closes it with, and macOS words the folder
    /// it could not make or list in its own sentences.
    func testAFolderNameCannotEndItsOwnSentence() {
        let redactor = DiagnosticRedactor()
        let sentences = [
            "Path '../O'Brien AcmeReports' escapes workspace root ws",
            "[warn] output.output_dir \"the \"new\" AcmeShare\" is not used: a link",
            "“r.xlsx” could not be written in the folder “6” AcmeReports”: disk full",
            "[warn] Could not create archive dir Q3: AcmeReports: permission denied",
            "[warn] Could not create archive dir AcmeReports: You don’t have permission to save "
                + "the file “AcmeReports” in the folder “AcmeShare”.",
            "[error] refusing to write the report into a sensitive path: /opt/AcmeShare/r.xlsx",
            "You don’t have permission to save the file “AcmeReports” in the folder “AcmeShare”.",
            "The file “AcmeReports” couldn’t be saved in the folder “AcmeShare”.",
            "The folder “AcmeReports” doesn’t exist.",
        ]

        for sentence in sentences {
            let text = redactor.redactText(sentence)
            XCTAssertFalse(text.contains("Acme"), text)
            XCTAssertTrue(text.contains("REDACTED_FOLDER"), text)
        }
        // A file that could not be read keeps its name: it says what to look at.
        let read = "The file “config.yaml” couldn’t be opened because there is no such file."
        XCTAssertEqual(redactor.redactText(read), read)
    }

    func testAHomeOutsideUsersIsHidden() {
        let redactor = DiagnosticRedactor(home: "/var/homes/jdoe")

        let text = redactor.redactText("kept at /var/homes/jdoe/Jamf-Reports/acme")

        XCTAssertFalse(text.contains("jdoe"), text)
        XCTAssertTrue(text.contains("kept at ~/Jamf-Reports/acme"), text)
    }

    /// A seeded organisation name in a sync folder goes whole, whatever words it holds.
    func testASeededNameInASyncFolderIsRemovedWhole() {
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(["Université de la Ville"])

        let text = redactor.redactText(
            "/Users/jdoe/Library/CloudStorage/OneDrive-Université de la Ville/Jamf-Reports")

        XCTAssertFalse(text.contains("de la Ville"), text)
        XCTAssertFalse(text.contains("Universit"), text)
        XCTAssertTrue(text.hasSuffix("/Jamf-Reports"), text)
    }

    /// Punctuation may follow the name in a message; a longer name that starts with a seeded one
    /// is still taken whole by the folder rule.
    func testASeededNameBeforePunctuationIsRemovedAndALongerNameStaysWhole() {
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(["Acme health", "Contoso"])

        let text = redactor.redactText(
            "~/OneDrive - Acme health: denied\n~/OneDrive - Contoso-West/Jamf")

        XCTAssertFalse(text.contains("health"), text)
        XCTAssertFalse(text.contains("West"), text)
        XCTAssertTrue(text.contains(": denied"), text)
    }

    /// Punctuation straight after a seeded name is the folder's, to the end of that component.
    func testASeededNameFollowedByPunctuationTakesTheRestOfTheFolderName() {
        for tail in [", Inc", ", inc", "&Partners", " & sons", "(Europe)", "+West", " + west",
                     "#two", ";Ltd", "@home", "’s Files"] {
            let redactor = DiagnosticRedactor()
            redactor.seedWorkspaceNames(["Acme"])

            let text = redactor.redactText("~/OneDrive - Acme\(tail)/Jamf-Reports")

            let word = tail.filter(\.isLetter)
            XCTAssertFalse(text.contains(word), "\(tail): \(text)")
            XCTAssertTrue(text.contains("/Jamf-Reports"), "\(tail): \(text)")
        }
    }

    /// The rest of the folder name stops where a message goes on.
    func testTheRestOfAFolderNameStopsBeforeTheMessage() {
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(["Acme"])

        let text = redactor.redactText(
            "~/OneDrive - Acme, Inc: denied\nnext line\n(in ~/OneDrive - Acme) is offline")

        XCTAssertFalse(text.contains("Inc"), text)
        XCTAssertTrue(text.contains(": denied\nnext line"), text)
        XCTAssertTrue(text.contains(") is offline"), text)
    }

    /// Of two seeded names where one starts the other, the longer is the one taken.
    func testTheLongerSeededNameInASyncFolderWins() {
        let redactor = DiagnosticRedactor()
        redactor.seedWorkspaceNames(["Université", "Université de la Ville", "Contoso"])

        let text = redactor.redactText(
            "~/OneDrive - Université de la Ville/a\n~/OneDrive - ContosoWest/b")

        XCTAssertFalse(text.contains("de la Ville"), text)
        XCTAssertFalse(text.contains("West"), text)
    }
}
