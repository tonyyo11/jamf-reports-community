import XCTest
@testable import JamfReports

final class ChangeLogCodecTests: XCTestCase {
    private let day = DayLine(
        d: "2026-12-11", s: .jamfProComputer, st: .compared, why: nil, by: .collect,
        file: "computers_20261211T060512.json", cfile: "device-compliance_20261211T060530.json",
        prior: "2026-12-10", n: 680, rep: 0, joined: 4, left: 1, rekeyed: 0, large: false,
        fvSkipped: nil, lookupUnread: nil, rule: "30d:checkIn")
    private let change = ChangeLine(
        d: "2026-12-11", s: .jamfProComputer, k: "udid:abc", f: .fileVault, a: "on", b: "off")
    private let seen = SeenLine(d: "2026-12-11", s: .jamfSchool, k: "serial:C02")

    private func text(_ line: ChangeLogLine) -> String {
        String(decoding: line.jsonLine(), as: UTF8.self)
    }

    func testEveryLineTypeRoundTrips() {
        let lines: [ChangeLogLine] = [
            .day(day), .change(change), .seen(seen),
            .day(DayLine(d: "2026-12-10", s: .jamfProMobile, st: .notCompared, why: "too_large",
                         by: .build, file: "mobile-device-inventory-details_20261210T060044.json",
                         lookupUnread: 2)),
            .day(DayLine(d: "2026-12-09", s: .jamfSchool, st: .baseline, by: .collect,
                         file: "school-devices_20261209T060000.json")),
        ]
        for line in lines {
            XCTAssertEqual(ChangeLogLine(jsonLine: line.jsonLine()), line)
        }
        XCTAssertEqual(
            text(.change(change)),
            #"{"a":"on","b":"off","d":"2026-12-11","f":"fileVault","k":"udid:abc","#
                + #""s":"jamfProComputer","t":"chg"}"#)
        XCTAssertEqual(
            text(.seen(seen)), #"{"d":"2026-12-11","k":"serial:C02","s":"jamfSchool","t":"seen"}"#)
        XCTAssertTrue(text(.day(day)).hasSuffix(#""st":"compared","t":"day"}"#))
        XCTAssertFalse(text(.day(day)).contains("why"), "an absent field is not written")
    }

    func testUnknownTypeUnknownFactTruncatedLastLineAndNonUTF8AreSkippedAndCounted() {
        let good = text(.change(change))
        var file = Data()
        for line in [
            good,
            #"{"t":"gone","d":"2026-12-11","s":"jamfProComputer","k":"udid:abc"}"#,
            #"{"t":"chg","d":"2026-12-11","s":"jamfProComputer","k":"k","f":"bootRom","#
                + #""a":"1","b":"2"}"#,
            "",
            text(.seen(seen)),
        ] { file.append(Data((line + "\n").utf8)) }
        file.append(Data([0xFF, 0xFE, 0x7B, 0x22, 0x74, 0x22, 0x0A]))
        file.append(Data(good.utf8).prefix(40))
        let read = ChangeLogLine.decode(file: file)
        XCTAssertEqual(read.lines, [.change(change), .seen(seen)])
        XCTAssertEqual(read.skipped, 4, "unknown t, unknown f, non-UTF-8 and the cut last line")
    }

    func testDayLineKeepsAnUnknownWhyAndTheReasonTypeReadsItAsReadError() throws {
        let raw = Data(
            #"{"t":"day","d":"2026-12-11","s":"jamfProMobile","st":"notCompared","#
                .utf8 + Data(#""why":"from_a_later_build","by":"build","file":"f.json"}"#.utf8))
        guard case .day(let line)? = ChangeLogLine(jsonLine: raw) else {
            return XCTFail("a day line with a reason this build does not know must still read")
        }
        XCTAssertEqual(line.why, "from_a_later_build")
        XCTAssertEqual(
            try JSONDecoder().decode(
                ComputerChanges.UnreadableReason.self, from: Data(#""from_a_later_build""#.utf8)),
            .readError)
    }

    func testStoredValuesAreNeverLocalized() {
        func encoded() -> [Data] {
            [ChangeLogLine.day(day), .change(change), .seen(seen)].map { $0.jsonLine() }
        }
        let plain = encoded()
        let pseudo = Localization.$isPseudo.withValue(true) { encoded() }
        XCTAssertEqual(pseudo, plain)
        XCTAssertEqual(plain.count, 3)
        XCTAssertTrue(plain.allSatisfy {
            !$0.isEmpty && !String(decoding: $0, as: UTF8.self).contains("\u{27E6}")
        })
    }

    func testDayStringIsPOSIXLocalDay() throws {
        let calendar = Calendar(identifier: .gregorian)
        let noon = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2026, month: 3, day: 9, hour: 12)))
        XCTAssertEqual(ChangeLogLine.dayString(noon), "2026-03-09")
    }

    func testChangeFactHasTheTwentyStoredValues() {
        XCTAssertEqual(ChangeFact.allCases.count, 20)
        XCTAssertEqual(ChangeFact.bootstrapToken.rawValue, "bootstrapToken")
    }
}
