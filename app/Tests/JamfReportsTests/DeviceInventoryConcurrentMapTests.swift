import Foundation
import XCTest
@testable import JamfReports

/// The inventory loader converts computers across the cores; its output must equal a plain
/// in-order conversion.
final class DeviceInventoryConcurrentMapTests: XCTestCase {
    func testKeepsOrderAtEveryCount() {
        for count in [0, 1, 7, 1_001] {
            let items = Array(0..<count)
            XCTAssertEqual(DeviceInventoryService.concurrentMap(items) { $0 * 3 },
                           items.map { $0 * 3 }, "count \(count)")
        }
    }

    func testConvertsComputersLikeTheSequentialLoop() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows: [[String: Any]] = (0..<500).map { index in
            var general: [String: Any] = ["id": "\(index)", "name": "Mac-\(index)"]
            if index % 3 != 0 { general["lastCheckIn"] = "2026-11-\(10 + index % 18)T08:00:00Z" }
            if index % 4 != 0 { general["reportDate"] = "2026-10-\(10 + index % 18)T08:00:00.5Z" }
            if index % 5 == 0 { general["remoteManagement"] = ["managed": index % 10 == 0] }
            var row: [String: Any] = [
                "general": general,
                "hardware": ["serialNumber": "C02X\(index)", "model": "MacBook Pro"],
            ]
            if index % 2 == 0 {
                row["security"] = ["sipStatus": index % 4 == 0 ? "ENABLED" : "DISABLED",
                                   "firewallEnabled": index % 6 != 0]
            }
            if index % 7 == 0 { row["userAndLocation"] = ["username": "user\(index)@example.com"] }
            return row
        }
        let convert = { (row: [String: Any]) in
            DeviceInventoryService.recordFromComputer(
                row, source: "computers.json", staleThresholdDays: 30, now: now)
        }
        XCTAssertEqual(DeviceInventoryService.concurrentMap(rows, convert), rows.map(convert))
    }
}
