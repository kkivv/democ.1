import Foundation
import XCTest

@testable import JinnianCore

final class StudentServiceTests: XCTestCase {
  func testSMSAndStatusTypes() throws {
    XCTAssertThrowsError(try StudentService.card(true, "１２３４").request(token: "t", student: ""))
    XCTAssertThrowsError(try StudentService.card(true, "23").request(token: "t", student: ""))
    let request = try StudentService.card(false, "0034").request(token: "t", student: "")
    let data = try XCTUnwrap(request.httpBody)
    let body = try JSONDecoder().decode(Value.self, from: data)
    XCTAssertEqual(body["phoneCode"], "0034")
    XCTAssertEqual(body["isLost"], .flag(false))
    XCTAssertNil(request.url?.query)
    XCTAssertThrowsError(try StudentService.sendCardCode.sample())
  }
  func testOwnerOnly() throws {
    let request = try StudentService.profile.request(token: "t", student: "sample")
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "t")
    let data = try XCTUnwrap(request.httpBody)
    XCTAssertEqual(try JSONDecoder().decode(Value.self, from: data)["studentKey"], "sample")
    XCTAssertThrowsError(try StudentService.photos.request(token: "", student: ""))
  }
  func testServiceInputs() throws {
    XCTAssertThrowsError(
      try StudentService.rating("1", 0, 0, 0, "").request(token: "x", student: ""))
    XCTAssertThrowsError(try StudentService.joinClub("").request(token: "t", student: ""))
    XCTAssertThrowsError(try StudentService.dormNote("  ").request(token: "t", student: ""))
    XCTAssertEqual(
      try StudentService.creditRank(2026).request(token: "x", student: "").url?.query, "year=2026")
    let endpoint = try StudentService.libraryHours("本部图书馆").request(token: "x", student: "")
    XCTAssertEqual(endpoint.url?.scheme, "https")
    XCTAssertEqual(endpoint.url?.host, "xuegong.jhc.cn")
  }
  func testSampleListings() async throws {
    let preview = PreviewCampus()
    for route in [
      Endpoint.events, .clubs, .attendance, .coupons, .channels, .library, .dorm, .dining, .inbox,
      .agenda, .terms, .scores, .submitted, .survey, .stay, .electric, .drive,
    ] {
      let data = try await preview.response(route)
      XCTAssertNoThrow(try data.rows(), "\(route)")
    }
    let data = try await preview.response(.week)
    let when = try XCTUnwrap(TimetableWeek(containing: Date(), timeZone: CampusTime.zone))
    let result = try Lesson.week(data, monday: when.monday)
    XCTAssertEqual(result.count, 13)
  }
}
