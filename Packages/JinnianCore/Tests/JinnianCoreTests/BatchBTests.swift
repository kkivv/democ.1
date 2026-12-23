import Foundation
import XCTest
@testable import JinnianCore

final class BatchBTests: XCTestCase {
    func testSchoolClockAndOverlap() throws {
        let monday = try XCTUnwrap(CampusTime.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        let items: Value = [
            ["courseName":"A", "startTime":"8:00", "endTime":"8:45"],
            ["courseName":"B", "startTime":"08:50", "endTime":"09:35"],
            ["courseName":"C", "startTime":"10:00", "endTime":"11:30"]]
        let lessons = try Lesson.week([["itemList":items]], monday: monday)
        let queue = CourseWindow.schedule(lessons, from: monday, minutes: 15)
        XCTAssertEqual(queue.map { CampusTime.format($0.fire, "HH:mm") }, ["07:45","08:45","09:45"])
        let a = try XCTUnwrap(queue.first?.course)
        XCTAssertFalse(a.isCurrent(a.start.addingTimeInterval(-1)))
        XCTAssertTrue(a.isCurrent(a.start))
        XCTAssertFalse(a.isCurrent(a.end))
        XCTAssertEqual(CourseWindow.schedule(lessons, from: a.end, minutes: 5).first?.course.title, "B")
        XCTAssertTrue(CourseWindow.schedule(lessons, from: monday.addingTimeInterval(86400), minutes: 15).isEmpty)
    }

    func testRegionsAndSubmission() throws {
        var leave = Leave()
        leave.destination = LeaveRegion().text
        XCTAssertEqual(leave.destination, "浙江省金华市婺城区")
        XCTAssertEqual(LeaveRegion("北京市", "北京市", "海淀区").text, "北京市海淀区")
        XCTAssertEqual(LeaveRegion("海南省", "省直辖县", "琼海市").text, "海南省琼海市")
        XCTAssertEqual(LeaveRegion("广东省", "东莞市", "东坑镇").text, "广东省东莞市东坑镇")
    }

    func testClubQueries() throws {
        let expected = ["mineOrgPage", "mineOrgPage", "mineApply", "mineApprove"]
        let mine: [String?] = ["true","false",nil,"true"]
        for (i, tab) in ClubSection.allCases.enumerated() {
            let service = StudentService.clubList(2, tab)
            let request = try service.request(token:"demo",student:"mock")
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.lastPathComponent, expected[i])
            XCTAssertEqual(request.httpMethod, "GET")
            let params = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
            XCTAssertEqual(params.first { $0.name == "isMine" }?.value, mine[i])
            XCTAssertEqual(params.first { $0.name == "currentPage" }?.value, "2")
            XCTAssertFalse(service.changes)
        }
    }

    func testClubMediaAndStatus() {
        let row: Value = ["status":"-10","logoImg":"[\"img/1.jpg\",\"img/2.jpg\"]"]
        XCTAssertEqual(row.clubStatus, "已拒绝")
        XCTAssertEqual(row.clubLogo?.absoluteString, "https://xuegong.jhc.cn/cloud/img/1.jpg")
        let direct: Value = ["logoImg":["https://xuegong.jhc.cn/cloud/logo.jpg"]]
        XCTAssertEqual(direct.clubLogo?.lastPathComponent,"logo.jpg")
        for path in ["https://jhc.cn.example.com/a","file:///private/a","../a","[]","//a",""] {
            let sample: Value = ["logoImg":.string(path)]
            XCTAssertNil(sample.clubLogo)
        }
    }

    func testOnlyOneMatchingAttendanceRecord() throws {
        let monday = try XCTUnwrap(CampusTime.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21)))
        let course: Value = ["courseName":"A","startTime":"08:00","endTime":"09:00","jc":"1-2","className":"B"]
        let lesson = try XCTUnwrap(try Lesson.week([["itemList":[course]]], monday: monday).first)
        let hit: Value = ["courseName":"A","startTime":"08:00:00","courseDate":"2026-12-21","jc":"1-2",
                          "className":"B","status":"迟到"]
        let other: Value = ["courseName":"A","courseDate":"2026-12-21","jc":"3-4","className":"B","status":"已到"]
        XCTAssertNil(lesson.attendanceStatus(in: [other]))
        XCTAssertNil(lesson.attendanceStatus(in: [hit,hit]))
        XCTAssertEqual(lesson.attendanceStatus(in: ["records":[other,hit]]),"迟到")
    }

    func testBalance() {
        XCTAssertEqual(CardHistory.balance("8.5"), "¥8.50 CNY")
        XCTAssertEqual(CardHistory.balance("0"), "¥0.00 CNY")
        XCTAssertEqual(CardHistory.balance("-2.05"), "-¥2.05 CNY")
        XCTAssertEqual(CardHistory.balance(""), "—")
        XCTAssertEqual(CardHistory.amount("50"), "+¥50.00 CNY")
    }

    func testWeatherCodes() {
        XCTAssertEqual([0,1,3,45,61,85,95].compactMap(CampusSky.init(code:)),
                       [.sun,.mixed,.cloudy,.fog,.rain,.snow,.storm])
        XCTAssertNil(CampusSky(code:-1))
    }

    func testPageAndEmptyRank() {
        let page: Value = ["total":"21","records":[["name":"sample"]]]
        XCTAssertTrue(page.morePages(after:1))
        XCTAssertFalse(page.morePages(after:2))
        XCTAssertFalse(Value.null.morePages(after:1))
        XCTAssertEqual(page.field("schoolRank","—"),"—")
    }
}
