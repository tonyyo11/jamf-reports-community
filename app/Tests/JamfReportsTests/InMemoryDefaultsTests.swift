import XCTest
@testable import JamfReports

/// The test process's preferences live in memory (`InMemoryDefaults`). Each typed form the app
/// and its tests use reads back what was set, a removal shows at once, and nothing reaches the
/// shared domain. These run on every toolchain CI builds with: a typed form Foundation did not
/// route to the overridden object methods would read back empty here.
final class InMemoryDefaultsTests: XCTestCase {
    private let key = "InMemoryDefaultsTests.key"

    private func makePath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-defaults-test-\(UUID().uuidString)").path
    }

    private func make() throws -> InMemoryDefaults {
        try XCTUnwrap(InMemoryDefaults(suiteName: makePath()))
    }

    func testEachTypedSetterReadsBackThroughItsGetter() throws {
        let d = try make()
        d.set(true, forKey: key)
        XCTAssertTrue(d.bool(forKey: key))
        XCTAssertEqual(d.object(forKey: key) as? Bool, true)
        d.set(7, forKey: key)
        XCTAssertEqual(d.integer(forKey: key), 7)
        d.set(2.5, forKey: key)
        XCTAssertEqual(d.double(forKey: key), 2.5)
        d.set(Float(1.5), forKey: key)
        XCTAssertEqual(d.float(forKey: key), 1.5)
        let url = URL(fileURLWithPath: "/tmp/x")
        d.set(url, forKey: key)
        XCTAssertEqual(d.url(forKey: key), url)
        d.set(URL?.none, forKey: key)
        XCTAssertNil(d.object(forKey: key), "a nil URL removes the key")
    }

    func testEachStoredShapeReadsBackThroughItsGetter() throws {
        let d = try make()
        d.set("text", forKey: key)
        XCTAssertEqual(d.string(forKey: key), "text")
        d.set(Data([1, 2, 3]), forKey: key)
        XCTAssertEqual(d.data(forKey: key), Data([1, 2, 3]))
        d.set(["a", "b"], forKey: key)
        XCTAssertEqual(d.stringArray(forKey: key), ["a", "b"])
        XCTAssertEqual(d.array(forKey: key)?.count, 2)
        d.set(["k": 1], forKey: key)
        XCTAssertEqual(d.dictionary(forKey: key)?["k"] as? Int, 1)
        let date = Date(timeIntervalSince1970: 5)
        d.set(date, forKey: key)
        XCTAssertEqual(d.object(forKey: key) as? Date, date)
        XCTAssertFalse(d.bool(forKey: key), "a date is not a Bool")
        XCTAssertNil(d.string(forKey: "InMemoryDefaultsTests.absent"))
    }

    /// The CI failure's shape: a value removed (or changed) reads as removed (or changed) on the
    /// very next call. Many rounds, so a daemon round trip that sometimes lagged would show.
    func testARemovalAndAChangeShowAtOnce() throws {
        let d = try make()
        for round in 0..<2_000 {
            d.set(true, forKey: key)
            XCTAssertTrue(d.bool(forKey: key), "round \(round)")
            d.removeObject(forKey: key)
            XCTAssertFalse(d.bool(forKey: key), "round \(round)")
            XCTAssertNil(d.object(forKey: key), "round \(round)")
        }
    }

    /// A value set on one instance is on no other, nor on the process's own `AppSupport.defaults`.
    /// The shared domain is not read here: a read through it is a site the scan lists.
    func testWhatOneInstanceHoldsIsNotInAnother() throws {
        let one = try make()
        let two = try make()
        one.set("x", forKey: key)
        XCTAssertNil(two.string(forKey: key))
        XCTAssertNil(AppSupport.defaults.object(forKey: key))
    }

    func testTheDictionaryIsExactlyWhatWasSet() throws {
        let d = try make()
        XCTAssertEqual(d.dictionaryRepresentation().count, 0)
        d.set(true, forKey: "a")
        d.set("b", forKey: "b")
        d.removeObject(forKey: "a")
        XCTAssertEqual(Set(d.dictionaryRepresentation().keys), ["b"])
    }

    /// An absent key answers as `UserDefaults` does: 0 for a number, false for a Bool, nil for
    /// the rest. A key of the global domain is absent too: the store holds only what was set.
    func testAnAbsentKeyAnswersAsUserDefaultsDoes() throws {
        let d = try make()
        XCTAssertFalse(d.bool(forKey: key))
        XCTAssertEqual(d.integer(forKey: key), 0)
        XCTAssertEqual(d.float(forKey: key), 0)
        XCTAssertEqual(d.double(forKey: key), 0)
        XCTAssertNil(d.string(forKey: key))
        XCTAssertNil(d.data(forKey: key))
        XCTAssertNil(d.url(forKey: key))
        XCTAssertNil(d.array(forKey: key))
        XCTAssertNil(d.stringArray(forKey: key))
        XCTAssertNil(d.dictionary(forKey: key))
        XCTAssertNil(d.object(forKey: "AppleLanguages"))
    }

    /// A stored string is not read as a number or a Bool: the app keeps each key as one type.
    func testAStringIsNotCoercedToABoolOrANumber() throws {
        let d = try make()
        d.set("1", forKey: key)
        XCTAssertFalse(d.bool(forKey: key))
        XCTAssertEqual(d.integer(forKey: key), 0)
        XCTAssertEqual(d.double(forKey: key), 0)
        XCTAssertEqual(d.string(forKey: key), "1")
    }

    /// The suite the store is bound to is never written: a second instance on the same name,
    /// which reads through the preferences system, sees nothing the first held.
    func testNothingReachesTheSuiteTheStoreIsBoundTo() throws {
        let path = makePath()
        let d = try XCTUnwrap(InMemoryDefaults(suiteName: path))
        d.set("kept", forKey: key)
        XCTAssertNil(try XCTUnwrap(UserDefaults(suiteName: path)).object(forKey: key))
        d.removeObject(forKey: key)
        XCTAssertNil(try XCTUnwrap(UserDefaults(suiteName: path)).object(forKey: key))
    }

    /// Each worker owns a key and writes, reads and removes it while others take a snapshot, so
    /// a lock left off a read or a removal shows as a lost value or a crash.
    func testConcurrentSetReadAndRemoveStayConsistent() throws {
        let d = try make()
        DispatchQueue.concurrentPerform(iterations: 64) { worker in
            let own = "worker\(worker)"
            for round in 0..<300 {
                d.set(round, forKey: own)
                XCTAssertEqual(d.integer(forKey: own), round, own)
                if round % 50 == 0 { _ = d.dictionaryRepresentation() }
                d.removeObject(forKey: own)
                XCTAssertNil(d.object(forKey: own), own)
            }
        }
        XCTAssertEqual(d.dictionaryRepresentation().count, 0)
    }

    /// The type is meant to be used from tests on any thread.
    func testConcurrentWritersLoseNothing() throws {
        let d = try make()
        DispatchQueue.concurrentPerform(iterations: 500) { i in
            d.set(i, forKey: "k\(i)")
        }
        XCTAssertEqual(d.dictionaryRepresentation().count, 500)
        XCTAssertEqual(d.integer(forKey: "k499"), 499)
    }
}
