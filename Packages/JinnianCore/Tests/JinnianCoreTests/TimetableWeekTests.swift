import Foundation
import XCTest
import JinnianCore

final class TimetableWeekTests: XCTestCase {
    private struct Example: Decodable {
        let day: String
        let offsetWeeks: Int
        let monday: String
        let sunday: String
    }

    func testWeekRanges() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "weeks", withExtension: "json"))
        let examples = try JSONDecoder().decode([Example].self, from: Data(contentsOf: url))
        XCTAssertEqual(examples.count, 6)

        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd"

        for example in examples {
            let date = try XCTUnwrap(format.date(from: example.day))
            let week = try XCTUnwrap(TimetableWeek(
                containing: date, offsetWeeks: example.offsetWeeks, timeZone: zone
            ))
            let context = "\(example.day), offset \(example.offsetWeeks)"
            XCTAssertEqual(format.string(from: week.monday), example.monday, context)
            XCTAssertEqual(format.string(from: week.sunday), example.sunday, context)
        }
    }

    func testSelectedDayAcrossNewYear() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let iso = ISO8601DateFormatter()
        let date = try XCTUnwrap(iso.date(from: "2027-01-03T13:30:00Z"))
        let week = try XCTUnwrap(TimetableWeek(containing: date, timeZone: zone))
        let dates = ["2026-12-28", "2026-12-29", "2026-12-30", "2026-12-31",
                     "2027-01-01", "2027-01-02", "2027-01-03"]
        for (position, expected) in dates.enumerated() {
            let selected = try XCTUnwrap(week.day(at: position + 1))
            XCTAssertEqual(iso.string(from: selected), expected + "T00:00:00Z")
        }
        XCTAssertNil(week.day(at: 0))
        XCTAssertNil(week.day(at: 8))
    }

    func testSameInstantCanBelongToDifferentWeeks() throws {
        let iso = ISO8601DateFormatter()
        // 同一瞬间在 UTC 仍是周日，在东八区已是周一。
        let instant = try XCTUnwrap(iso.date(from: "2027-01-03T16:00:00Z"))
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let east = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let previous = try XCTUnwrap(TimetableWeek(containing: instant, timeZone: utc))
        let next = try XCTUnwrap(TimetableWeek(containing: instant, timeZone: east))
        XCTAssertEqual(iso.string(from: previous.monday), "2026-12-28T00:00:00Z")
        XCTAssertEqual(next.monday, instant)
    }
}
