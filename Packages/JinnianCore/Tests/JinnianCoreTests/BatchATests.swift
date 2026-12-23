import Foundation
import XCTest
@testable import JinnianCore

final class BatchATests: XCTestCase {
    func testSharedActivityAndOtherQRs() {
        XCTAssertEqual(CampusScan(#"{"target":"activity-detail","activityId":"2135212483748519938"}"#),
                       .detail("2135212483748519938"))
        XCTAssertEqual(CampusScan(#"{"target":"activity-detail","activityId":2135212483748519938}"#),
                       .detail("2135212483748519938"))
        XCTAssertEqual(CampusScan(#"{"target":"activity-detail","activityId":"0021"}"#), .detail("0021"))
        for bad in [#"{"target":"activity-detail","value":"A"}"#,
                    #"{"target":"activity-detail","activityId":"../bad"}"#,
                    #"{"target":"activity-sign","type":2,"value":"A"}"#,
                    #"{"target":"pcLogin","value":"private"}"#, "WIFI:T:WPA;P:1234;;"] {
            XCTAssertEqual(CampusScan(bad), .unsupported)
        }
        for link in ["https://jhc.cn/?token=x", "https://other.example/", "http://other.example:8080/"] {
            XCTAssertEqual(CampusScan(link), .web(URL(string: link)!))
        }
        for kind in ["0", "1"] {
            let raw = #"{"target":"activity-sign","value":"A","type":"\#(kind)"}"#
            guard case .activity(let scan) = CampusScan(raw) else { return XCTFail() }
            XCTAssertEqual(scan.endpoint, kind == "1" ? .scanIn : .scanOut)
        }
        let url = URL(string: "https://jhc.cn/course")!
        XCTAssertEqual(CampusScan(url.absoluteString), .web(url))
        XCTAssertEqual(CampusScan(#"{"target":"out","value":"https://jhc.cn/course"}"#), .web(url))
        XCTAssertEqual(CampusScan("你好"), .text("你好"))
    }

    private let monday = Date(timeIntervalSince1970: 1609718400)

    func testRecoveryOrderAndProtocol() async throws {
        actor Recorder {
            var calls: [Endpoint] = []
            func note(_ op: Endpoint) { calls.append(op) }
        }
        let recorder = Recorder()
        let call: SessionRecovery.Call = { op, token, fields in
            XCTAssertEqual(token, "old")
            await recorder.note(op)
            switch op {
            case .match:
                XCTAssertEqual(fields, ["client":"device"])
                return .flag(true)
            case .valid: return .flag(true)
            case .renewConfig:
                XCTAssertEqual(fields["key"], "GESTURE")
                XCTAssertNotNil(Int64(fields["_t"] ?? ""))
                return ["value":"0"]
            case .renew:
                XCTAssertEqual(fields, ["clientId":"device", "mobileV":"223", "pwd":""])
                return ["token":"refreshed"]
            default: XCTFail("unexpected call"); throw CampusError.refused
            }
        }
        try await SessionRecovery.validate("old", client: "device", call: call)
        let token = try await SessionRecovery.renew("old", client: "device", call: call)
        let calls = await recorder.calls
        XCTAssertEqual(token, "refreshed")
        XCTAssertEqual(calls, [.match,.valid,.match,.renewConfig,.renew])
    }

    func testRenewalRequiresMatchingDeviceAndExplicitConfig() async {
        for setting: Value in [.null, .number(0), .flag(false), "1"] {
            do {
                _ = try await SessionRecovery.renew("old", client: "device") { op, _, _ in
                    if op == .match { return .flag(true) }
                    XCTAssertEqual(op, .renewConfig)
                    return ["value":setting]
                }
                XCTFail("unexpected renewal")
            } catch { XCTAssertEqual(error as? CampusError, .expired) }
        }
        do {
            _ = try await SessionRecovery.renew("old", client: "device") { op, _, _ in
                XCTAssertEqual(op, .match)
                return .flag(false)
            }
            XCTFail("device mismatch")
        } catch { XCTAssertEqual(error as? CampusError, .expired) }
    }

    func testOfflineIsNotExpiry() async {
        do {
            try await SessionRecovery.validate("old", client: "device") { _, _, _ in throw CampusError.disconnected }
            XCTFail("offline")
        } catch { XCTAssertEqual(error as? CampusError, .disconnected) }
    }

    func testCourseKeepsServerIdentityAndLeadingZeros() throws {
        let item: Value = ["courseName":"A","startTime":"08:00","endTime":"09:00","classId":"B",
                           "courseId":.number(123),"jc":"1-2","courseDate":"2021-01-05 00:00:00"]
        let course = try XCTUnwrap(Lesson.week([["itemList":[item]]], monday:monday).first)
        XCTAssertTrue(course.canSign)
        XCTAssertEqual(try course.signFields(" 0012 ", scanned:false),
                       ["classId":"B","courseId":"123","courseDate":"2021-01-05 00:00:00","jc":"1-2","code":"0012"])
        XCTAssertEqual(try course.signFields("demo-course", scanned:true)["code"], "demo-course")
        for bad in ["", "https://example.org", #"{"target":"activity-sign","type":"1","value":"A"}"#] {
            XCTAssertThrowsError(try course.signFields(bad, scanned:true))
        }
        XCTAssertThrowsError(try course.signFields("12a", scanned:false))
    }

    func testMissingIDsAndFallbackDay() throws {
        let item: Value = ["courseName":"A","startTime":"08:00","endTime":"09:00"]
        let course = try XCTUnwrap(Lesson.week([.null,["itemList":[item]]], monday:monday).first)
        XCTAssertEqual(course.signDate, "2021-01-05")
        XCTAssertFalse(course.canSign)
        XCTAssertThrowsError(try course.signFields("1234", scanned:false))
    }

    func testScanDispatch() throws {
        let enter = try XCTUnwrap(ActivityScan(#"{"target":"activity-sign","type":1,"value":"A"}"#))
        XCTAssertEqual(enter.endpoint, .scanIn)
        XCTAssertEqual(enter.id, "A")
        let exit = try XCTUnwrap(ActivityScan(#"{"target":"activity-sign","type":"0","value":42}"#))
        XCTAssertEqual(exit.endpoint, .scanOut)
        XCTAssertEqual(exit.id, "42")
        for text in ["", "1234", "https://jhc.cn", #"{"target":"activity-sign","value":"A"}"#,
                     #"{"target":"activity-sign","value":" ","type":0}"#,
                     #"{"target":"activity-sign","type":2,"value":"A"}"#] {
            XCTAssertNil(ActivityScan(text))
        }
    }

    func testMutationsAndReceipt() throws {
        for op: Endpoint in [.scanIn,.scanOut,.signCourse,.withdrawLeave,.reserve] {
            XCTAssertTrue(op.changesRecords)
            let request = try op.request(token:"sample", fields:["id":"abc"])
            XCTAssertEqual(request.httpMethod, op == .withdrawLeave ? "DELETE" : "POST")
            XCTAssertEqual(try JSONDecoder().decode(Value.self, from:XCTUnwrap(request.httpBody)), ["id":"abc"])
            XCTAssertNil(request.url?.query)
            XCTAssertThrowsError(try Value.flag(false).checkWriteReceipt(for:op))
        }
        try Value.string("签到成功！").checkWriteReceipt(for:.scanIn)
        try Value.string("签退成功").checkWriteReceipt(for:.scanOut)
        for message in ["未开始","签到码错误","超出范围","已签到","签退成功","未知回执"] {
            XCTAssertThrowsError(try Value.string(message).checkWriteReceipt(for:.signCourse))
        }
    }

    func testAmbiguousOrNegativeReceiptNeverReportsSuccess() throws {
        func parse(_ raw: String) throws -> Value {
            try Value.response(Data(raw.utf8), status:200, endpoint:.signCourse)
        }
        XCTAssertThrowsError(try parse(#"{"code":1,"data":null}"#)) {
            XCTAssertEqual($0 as? CampusError, .unknownResult)
        }
        XCTAssertThrowsError(try parse(#"{"code":1,"message":"已结束","data":true}"#))
        XCTAssertThrowsError(try parse(#"{"code":0,"msg":"请开启定位"}"#)) {
            XCTAssertTrue($0.localizedDescription.contains("位置"))
        }
        XCTAssertThrowsError(try parse(#"{"code":1,"data":{"success":false,"message":"签到成功"}}"#))
        XCTAssertEqual(try parse(#"{"code":1,"data":"签到成功"}"#), "签到成功")
    }

    func testWithdrawalUsesServerPermission() {
        let pending: Value = ["status":"10","isCancel":.flag(true)]
        let other: Value = ["configId":"2","isMine":"0","isCancel":"1"]
        let changed: Value = ["isCancel":.flag(false)]
        let missing: Value = ["id":"L","configId":"1","isMine":"1"]
        XCTAssertTrue(pending.canWithdraw)
        XCTAssertTrue(other.canWithdraw)
        XCTAssertFalse(changed.canWithdraw)
        XCTAssertFalse(missing.canWithdraw)
    }

    func testTransactionDirectionAndScale() {
        for (raw, expected) in [("-8.5","-¥8.50 CNY"),("100","+¥100.00 CNY"),("+1.02","+¥1.02 CNY"),
                                ("0","+¥0.00 CNY"),("-1.235","-¥1.24 CNY"),("","—"),("2元","—")] {
            XCTAssertEqual(CardHistory.amount(raw), expected)
        }
    }

    func testHistoryRangeAcrossMonths() throws {
        let last = monday.addingTimeInterval(31 * 86400)
        let query = try CardHistory.query(account:"card",page:2,range:monday...last)
        XCTAssertEqual(query["startTime"],"2021-01-04 00:00:00")
        XCTAssertEqual(query["endTime"],"2021-02-04 23:59:59")
        XCTAssertEqual(query["pageNo"],"2")
        XCTAssertEqual(query["accNum"],"card")
        XCTAssertThrowsError(try CardHistory.query(account:"",page:1,range:monday...last.addingTimeInterval(86400)))
        XCTAssertNil(try CardHistory.query(account:"",page:1,range:nil)["startTime"])
        XCTAssertEqual(try CardHistory.query(account:"",page:1,range:last...last)["startTime"],"2021-02-04 00:00:00")
        XCTAssertThrowsError(try CardHistory.rows(["data":["list":"bad"]]))
        XCTAssertEqual(try CardHistory.rows(["data":["list":.null]]), [])
    }

    func testDemoScanCourseAndAccountIsolation() async throws {
        let demo = PreviewCampus()
        let other = PreviewCampus()
        let course = ["courseId":"test","courseDate":"2021-01-04","jc":"1","code":"0012"]
        _ = try await demo.response(.signCourse,fields:course)
        do { _ = try await demo.response(.signCourse,fields:course); XCTFail("duplicate") }
        catch { XCTAssertEqual(error as? CampusError,.refused) }
        let own = try await demo.response(.attendance)
        let fresh = try await other.response(.attendance)
        XCTAssertEqual(own.array?.count, 2)
        XCTAssertEqual(fresh.array?.count, 1)
        _ = try await demo.response(.scanIn,fields:["id":"test"])
        _ = try await demo.response(.scanOut,fields:["id":"test"])
        do { _ = try await demo.response(.payment); XCTFail("demo payment") }
        catch { XCTAssertEqual(error as? CampusError,.refused) }
    }

    func testDemoReservationAndWithdrawal() async throws {
        let demo = PreviewCampus()
        _ = try await demo.response(.reserve,fields:["seatId":"A2"])
        do { _ = try await demo.response(.reserve,fields:["seatId":"A2"]); XCTFail("duplicate") }
        catch { XCTAssertEqual(error as? CampusError,.refused) }
        let orders = try await demo.response(.library)
        XCTAssertEqual(orders.array?.first?.field("position"), "A2")
        _ = try await demo.response(.apply,body:["flowTaskId":"1","params":["destination":"金华"]])
        let list = try await demo.response(.submitted)
        let id = try XCTUnwrap(list.array?.first?.field("id"))
        _ = try await demo.response(.withdrawLeave,fields:["id":id])
        let detail = try await demo.response(.detail,fields:["id":id])
        XCTAssertEqual(detail,.null)
    }

    func testDemoSingleDay() async throws {
        let today = Date()
        let query = try CardHistory.query(account:"sample",page:1,range:today...today)
        let response = try await PreviewCampus().response(.history, fields:query)
        let rows = try CardHistory.rows(response)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.field("monDeal"),"-12.50")
    }
}
