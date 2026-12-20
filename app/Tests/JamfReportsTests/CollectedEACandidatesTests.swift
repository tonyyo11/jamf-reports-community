import Foundation
import XCTest
@testable import JamfReports

final class CollectedEACandidatesTests: XCTestCase {

    private func rows(_ ea: String, _ values: [String]) -> [EAResultRow] {
        values.enumerated().map { index, value in
            decodeRow(["definition_id": "1", "device": "Mac-\(index)", "ea_name": ea, "value": value])
        }
    }

    private func decodeRow(_ json: [String: String]) -> EAResultRow {
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode(EAResultRow.self, from: data)
    }

    private func definitions(_ items: [(String, String)]) -> [ExtensionAttribute] {
        let json = items.enumerated().map {
            ["id": "\($0.offset)", "name": $0.element.0, "dataType": $0.element.1, "enabled": true]
                as [String: Any]
        }
        let data = try! JSONSerialization.data(withJSONObject: json)
        return try! JSONDecoder().decode([ExtensionAttribute].self, from: data)
    }

    private func candidate(
        _ name: String, rows: [EAResultRow], defs: [(String, String)] = [],
        tracked: Set<String> = []
    ) throws -> CollectedEACandidate {
        let all = CollectedEACandidates.build(
            rows: rows, definitions: definitions(defs), tracked: tracked)
        return try XCTUnwrap(all.first { $0.name == name })
    }

    func test_dateDefinitionIsDateEvenWithoutValues() throws {
        let c = try candidate("Cert Expiry", rows: [], defs: [("Cert Expiry", "DATE")])
        XCTAssertEqual(c.type, "date")
        XCTAssertTrue(c.hasNoValues)
    }

    func test_integerFitsPercentageOrFallsBackToText() throws {
        let pct = try candidate("Disk Used", rows: rows("Disk Used", ["12", "88", "100"]),
                                defs: [("Disk Used", "INTEGER")])
        XCTAssertEqual(pct.type, "percentage")
        let big = try candidate("Uptime", rows: rows("Uptime", ["12", "4000"]),
                                defs: [("Uptime", "INTEGER")])
        XCTAssertEqual(big.type, "text")
    }

    func test_stringGuessesFromValuesNotName() throws {
        let boolean = try candidate("Enrolled Via DEP",
            rows: rows("Enrolled Via DEP", ["Yes", "No", "Yes"]), defs: [("Enrolled Via DEP", "STRING")])
        XCTAssertEqual(boolean.type, "boolean", "the name must not make it a date")
        XCTAssertEqual(boolean.sampleValue, "Yes", "most common value")
        XCTAssertEqual(boolean.distinctValueCount, 2)
        XCTAssertEqual(boolean.valueCount, 3)
        let version = try candidate("Agent", rows: rows("Agent", ["5.7.6", "5.7.6"]))
        XCTAssertEqual(version.type, "version")
        let text = try candidate("Owner", rows: rows("Owner", ["a", "b", "c"]))
        XCTAssertEqual(text.type, "text")
    }

    func test_definitionWithNoRowsIsFlagged() throws {
        let c = try candidate("Unused", rows: rows("Other", ["x"]), defs: [("Unused", "STRING")])
        XCTAssertTrue(c.hasNoValues)
        XCTAssertEqual(c.type, "text")
        XCTAssertEqual(c.proposal.column, "Unused")
    }

    func test_alreadyTrackedIsCaseInsensitive() throws {
        let c = try candidate("FileVault", rows: rows("FileVault", ["Yes"]), tracked: ["filevault"])
        XCTAssertTrue(c.alreadyTracked)
        let other = try candidate("SIP", rows: rows("SIP", ["Yes"]), tracked: ["filevault"])
        XCTAssertFalse(other.alreadyTracked)
    }

    func test_blankValuesDoNotCount() throws {
        let c = try candidate("Mixed", rows: rows("Mixed", ["", "  ", "ok"]))
        XCTAssertEqual(c.valueCount, 1)
        XCTAssertEqual(c.sampleValues, ["ok"])
    }

    func test_noDeviceNameReachesTheCandidate() throws {
        let all = CollectedEACandidates.build(
            rows: rows("FileVault", ["Yes", "No"]), definitions: [], tracked: [])
        let text = String(describing: all)
        XCTAssertFalse(text.contains("Mac-"), "device names must not be carried")
    }

    func test_loadReadsTheNewestSnapshotByFilenameStamp() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("collected-ea-\(UUID().uuidString)", isDirectory: true)
        let results = dir.appendingPathComponent("ea-results", isDirectory: true)
        let defs = dir.appendingPathComponent("computer-extension-attributes", isDirectory: true)
        try FileManager.default.createDirectory(at: results, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: defs, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }

        func write(_ name: String, _ ea: String, in folder: URL) throws {
            let row = #"[{"definition_id":"1","device":"Mac-1","ea_name":"\#(ea)","value":"Yes"}]"#
            try row.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        try write("ea-results_20260101T000000.json", "Old EA", in: results)
        try write("ea-results_20260301T000000.json", "New EA", in: results)
        // A sync conflict copy of the older file must not win on its fresh mtime.
        try write("ea-results_20260101T000000 2.json", "Conflict EA", in: results)
        try #"[{"id":"9","name":"Declared","dataType":"STRING","enabled":true}]"#.write(
            to: defs.appendingPathComponent("computer-extension-attributes_20260301T000000.json"),
            atomically: true, encoding: .utf8)

        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertEqual(read.candidates.map(\.name), ["Declared", "New EA"])
        XCTAssertEqual(read.unreadable, [], "both files read")
    }

    func test_anUnreadableSnapshotIsNamedAndTheOtherKindStillOffers() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("collected-ea-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let results = dir.appendingPathComponent("ea-results", isDirectory: true)
        let defs = dir.appendingPathComponent("computer-extension-attributes", isDirectory: true)
        for folder in [results, defs] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try "{".write(to: results.appendingPathComponent("ea-results_20260301T000000.json"),
                      atomically: true, encoding: .utf8)
        try #"[{"id":"9","name":"Declared","dataType":"STRING","enabled":true}]"#.write(
            to: defs.appendingPathComponent("computer-extension-attributes_20260301T000000.json"),
            atomically: true, encoding: .utf8)
        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertEqual(read.unreadable, ["ea-results"])
        XCTAssertEqual(read.candidates.map(\.name), ["Declared"])
    }

    func test_noSnapshotsIsNotUnreadable() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("collected-ea-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertTrue(read.candidates.isEmpty)
        XCTAssertEqual(read.unreadable, [])
    }

    // MARK: What the walkthrough says when a file could not be read

    /// A data folder holding `ea-results` and `computer-extension-attributes` files as given
    /// (nil: no file for that kind).
    private func dataFolder(values: String?, definitions: String?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("collected-ea-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for (kind, text) in [("ea-results", values), ("computer-extension-attributes", definitions)] {
            guard let text else { continue }
            let folder = dir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(
                to: folder.appendingPathComponent("\(kind)_20260301T000000.json"),
                atomically: true, encoding: .utf8)
        }
        return dir
    }

    private static let definedOnce =
        #"[{"id":"9","name":"Declared","dataType":"STRING","enabled":true}]"#
    private static let oneValue =
        #"[{"definition_id":"1","device":"Mac-1","ea_name":"Falcon","value":"Yes"}]"#

    /// The values file reads as `{`: every defined Extension Attribute shows with no value, which
    /// is not "no values collected yet", and the banner says what could not be read.
    @MainActor
    func test_unreadableValuesAreNotNoValuesCollectedYet() throws {
        let dir = try dataFolder(values: "{", definitions: Self.definedOnce)
        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertEqual(read.candidates.map(\.name), ["Declared"])
        XCTAssertTrue(read.candidates.allSatisfy(\.hasNoValues))
        XCTAssertTrue(read.valuesIncomplete)
        XCTAssertEqual(read.noValuesNote, "Defined in Jamf Pro; no values could be read")
        XCTAssertEqual(
            read.warning, "The collected values file could not be read, so no values are shown.")
    }

    @MainActor
    func test_withNothingReadableTheEmptyStateSaysItCouldNotBeRead() throws {
        let dir = try dataFolder(values: "{", definitions: "{")
        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertTrue(read.candidates.isEmpty)
        let text = CSVEAWalkthroughSheet.emptyState(read: read, alreadyTracked: 0)
        XCTAssertEqual(text.title, "Collected Extension Attributes could not be read.")
        XCTAssertEqual(
            read.warning,
            "The collected values and the Extension Attribute definitions could not be read.",
            "one sentence, not two about the same empty list")
    }

    @MainActor
    func test_noFilesAtAllStillSaysNothingWasCollected() throws {
        let read = CollectedEACandidates.load(
            dataDir: try dataFolder(values: nil, definitions: nil), tracked: [])
        XCTAssertNil(read.warning)
        XCTAssertFalse(read.valuesIncomplete)
        XCTAssertEqual(
            CSVEAWalkthroughSheet.emptyState(read: read, alreadyTracked: 0).title,
            "No Extension Attributes collected yet.")
        XCTAssertEqual(read.noValuesNote, "Defined in Jamf Pro; no values collected yet")
    }

    @MainActor
    func test_everythingTrackedWinsOverTheUnreadableEmptyState() {
        let read = CollectedEARead(candidates: [], unreadable: ["ea-results"])
        XCTAssertEqual(
            CSVEAWalkthroughSheet.emptyState(read: read, alreadyTracked: 3).title,
            "Every collected EA is already tracked.")
    }

    func test_unreadableDefinitionsAloneSayTypesAreGuessed() throws {
        let dir = try dataFolder(values: Self.oneValue, definitions: "{")
        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertEqual(read.candidates.map(\.name), ["Falcon"])
        XCTAssertFalse(read.valuesIncomplete, "the values read whole")
        XCTAssertEqual(
            read.warning,
            "The Extension Attribute definitions could not be read, so types are guessed from the "
                + "values and any Extension Attribute with no values is left out.")
    }

    /// With the definitions unreadable a row with no value came from the values file alone, so
    /// its note does not say "Defined in Jamf Pro".
    func test_aRowWithNoValueDoesNotClaimADefinitionWhenDefinitionsCouldNotBeRead() throws {
        let empty = #"[{"definition_id":"1","device":"Mac-1","ea_name":"Falcon","value":""}]"#
        let read = CollectedEACandidates.load(
            dataDir: try dataFolder(values: empty, definitions: "{"), tracked: [])
        XCTAssertEqual(read.candidates.map(\.name), ["Falcon"])
        XCTAssertTrue(read.candidates.allSatisfy(\.hasNoValues))
        XCTAssertEqual(read.noValuesNote, "No values collected yet")
        XCTAssertEqual(
            CollectedEARead(
                candidates: [], unreadable: ["computer-extension-attributes", "ea-results"]
            ).noValuesNote, "No values could be read")
    }

    /// What the sheet shows for a read: tracked ones counted not listed, a value-less one noted and
    /// not preselected, one with a value preselected, and the warning carried through.
    func test_theSheetStateOffersOpenCandidatesAndNotesTheOnesWithNoValue() throws {
        let dir = try dataFolder(values: Self.oneValue, definitions: Self.definedOnce)
        let open = CollectedEACandidates.load(dataDir: dir, tracked: []).sheetState
        XCTAssertEqual(open.proposals.map(\.name), ["Declared", "Falcon"])
        XCTAssertEqual(open.rowNotes, ["Declared": "Defined in Jamf Pro; no values collected yet"])
        XCTAssertEqual(open.selected, ["Falcon"])
        XCTAssertEqual(open.alreadyTracked, 0)
        XCTAssertNil(open.warning)
        let tracked = CollectedEACandidates.load(dataDir: dir, tracked: ["falcon"]).sheetState
        XCTAssertEqual(tracked.proposals.map(\.name), ["Declared"])
        XCTAssertEqual(tracked.alreadyTracked, 1)
        XCTAssertEqual(tracked.valueSamples.keys.sorted(), ["Declared"])
        let cut = try dataFolder(values: "{", definitions: Self.definedOnce)
        XCTAssertEqual(
            CollectedEACandidates.load(dataDir: cut, tracked: []).sheetState.warning,
            "The collected values file could not be read, so no values are shown.")
    }

    /// Free text has no type to adopt, so a text candidate with values is offered and not
    /// preselected, beside one that guesses a type and is.
    func test_aTextCandidateWithValuesIsOfferedButNotPreselected() throws {
        let values = #"""
            [{"definition_id":"1","device":"Mac-1","ea_name":"Falcon","value":"Yes"},
             {"definition_id":"2","device":"Mac-1","ea_name":"Owner","value":"alice"},
             {"definition_id":"2","device":"Mac-2","ea_name":"Owner","value":"bob"}]
            """#
        let dir = try dataFolder(values: values, definitions: Self.definedOnce)
        let state = CollectedEACandidates.load(dataDir: dir, tracked: []).sheetState
        XCTAssertEqual(state.proposals.map(\.name), ["Declared", "Falcon", "Owner"])
        XCTAssertEqual(state.proposals.first { $0.name == "Owner" }?.type, "text")
        XCTAssertEqual(state.selected, ["Falcon"], "Owner is free text; Declared has no value")
    }

    /// A refused data folder reads nothing: the empty state and the notice say so, not "collected
    /// yet".
    @MainActor
    func test_aRefusedDataFolderIsNotNothingCollectedYet() {
        let read = CollectedEARead.noDataFolder
        XCTAssertEqual(
            read.warning,
            "The collected values and the Extension Attribute definitions could not be read.")
        XCTAssertEqual(
            CSVEAWalkthroughSheet.emptyState(read: read, alreadyTracked: 0).title,
            "Collected Extension Attributes could not be read.")
    }

    /// jamf-cli writes `null` for a list with nothing in it: nothing collected, not unreadable.
    func test_aNullFileIsAnEmptyListNotAnUnreadableOne() throws {
        let read = CollectedEACandidates.load(
            dataDir: try dataFolder(values: "null\n", definitions: " null "), tracked: [])
        XCTAssertEqual(read.unreadable, [])
        XCTAssertTrue(read.candidates.isEmpty)
        XCTAssertNil(read.warning)
        let other = try dataFolder(values: Self.oneValue, definitions: "null")
        XCTAssertEqual(
            CollectedEACandidates.load(dataDir: other, tracked: []).candidates.map(\.name), ["Falcon"])
    }

    /// A cut-short file whose rows give no candidate is still not "collected yet".
    @MainActor
    func test_aSalvagedFileWithNoCandidateDoesNotSayNothingWasCollected() {
        let read = CollectedEARead(candidates: [], unreadable: [], valuesSalvaged: true)
        XCTAssertEqual(
            CSVEAWalkthroughSheet.emptyState(read: read, alreadyTracked: 0).title,
            "Collected Extension Attributes could not be read.")
    }

    /// A kind folder that is a link, and a newest entry that is not a regular file, are there
    /// and cannot be read: not "none collected".
    func test_aLinkedKindFolderOrANewestEntryThatIsNotAFileIsUnreadable() throws {
        let dir = try dataFolder(values: nil, definitions: Self.definedOnce)
        let elsewhere = dir.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: dir.appendingPathComponent("ea-results", isDirectory: true),
            withDestinationURL: elsewhere)
        var read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertEqual(read.unreadable, ["ea-results"], "the linked folder is named")
        XCTAssertEqual(read.candidates.map(\.name), ["Declared"], "the other kind still offers")

        let planted = try dataFolder(values: Self.oneValue, definitions: Self.definedOnce)
        try FileManager.default.createSymbolicLink(
            at: planted.appendingPathComponent(
                "computer-extension-attributes/computer-extension-attributes_20260401T000000.json"),
            withDestinationURL: elsewhere)
        read = CollectedEACandidates.load(dataDir: planted, tracked: [])
        XCTAssertEqual(read.unreadable, ["computer-extension-attributes"])
    }

    /// A truncated values file decodes the rows before the cut. The list keeps them and says the
    /// file was cut short, and a defined Extension Attribute with no value is not called empty.
    func test_aValuesFileCutShortIsSalvagedAndNamed() throws {
        let cut = #"[{"definition_id":"1","device":"Mac-1","ea_name":"Falcon","value":"Yes"},"#
            + #"{"definition_id":"1","device":"Mac-2","ea_na"#
        let dir = try dataFolder(values: cut, definitions: Self.definedOnce)
        let read = CollectedEACandidates.load(dataDir: dir, tracked: [])
        XCTAssertTrue(read.valuesSalvaged)
        XCTAssertEqual(read.unreadable, [], "part of it read")
        XCTAssertEqual(read.candidates.map(\.name), ["Declared", "Falcon"])
        XCTAssertEqual(read.candidates.first { $0.name == "Falcon" }?.valueCount, 1)
        XCTAssertTrue(try XCTUnwrap(read.warning).contains("was cut short"))
        XCTAssertEqual(read.noValuesNote, "Defined in Jamf Pro; no values could be read")
    }

    func test_aWholeValuesFileIsNotSalvaged() throws {
        let read = CollectedEACandidates.load(
            dataDir: try dataFolder(values: Self.oneValue, definitions: Self.definedOnce), tracked: [])
        XCTAssertFalse(read.valuesSalvaged)
        XCTAssertNil(read.warning)
    }
}
