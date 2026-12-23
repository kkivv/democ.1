import Foundation

/// 只有旧会话失效且学校仍认可这台设备、明确关闭手势时，才尝试一次绑定续期。
public enum SessionRecovery {
    public typealias Call = @Sendable (Endpoint, String, [String: String]) async throws -> Value

    public static func validate(_ token: String, client: String, call: Call) async throws {
        try requireTrue(await call(.match, token, ["client": client]))
        try requireTrue(await call(.valid, token, [:]))
    }

    private static func requireTrue(_ result: Value) throws {
        guard result == .flag(true) else {
            throw result == .flag(false) ? CampusError.expired : CampusError.malformed
        }
    }

    public static func renew(_ token: String, client: String, call: Call) async throws -> String {
        try requireTrue(await call(.match, token, ["client": client]))
        let config = try await call(.renewConfig, token, [
            "key": "GESTURE", "_t": String(Int64(Date().timeIntervalSince1970 * 1000))
        ])
        guard config["value"] == .string("0") else { throw CampusError.expired }
        let response = try await call(.renew, token, ["clientId": client, "mobileV": "223", "pwd": ""])
        guard case let .string(fresh) = response["token"], !fresh.isEmpty,
              !fresh.contains(where: \.isWhitespace) else { throw CampusError.malformed }
        return fresh
    }
}

public enum CampusScan: Equatable, Sendable {
    case activity(ActivityScan), detail(String), web(URL), text(String), unsupported

    public init(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let activity = ActivityScan(text) { self = .activity(activity); return }
        if let object = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)),
           case .map = object {
            switch object.field("target") {
            case "activity-detail":
                let id = object.field("activityId")
                guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                    self = .unsupported
                    return
                }
                self = .detail(id)
            case "out":
                self = SchoolWeb.address(object.field("value")).map(Self.web) ?? .unsupported
            default:
                self = .unsupported
            }
        } else if let url = SchoolWeb.address(text) {
            self = .web(url)
        } else if text.isEmpty || text.prefix(while: { $0 != "," }).count == 80
                    || ["token", "password", "secret", "otpauth:", "wifi:", "pay:", "://"].contains(where: text.lowercased().contains) {
            self = .unsupported
        } else {
            self = .text(text)
        }
    }
}

public struct ActivityScan: Equatable, Sendable {
    public let id: String
    public let endpoint: Endpoint
    public var action: String { endpoint == .scanIn ? "签到" : "签退" }

    public init?(_ text: String) {
        guard let data = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)),
              data["target"] == "activity-sign" else { return nil }
        switch data["value"] {
        case .number, .string: id = data.field("value")
        default: return nil
        }
        guard !id.isEmpty else { return nil }
        // 只接受已确认的两种类型，缺失 type 不能默认为签退。
        switch data["type"].text {
        case "1": endpoint = .scanIn
        case "0": endpoint = .scanOut
        default: return nil
        }
    }
}

extension Lesson {
    public var canSign: Bool { !classID.isEmpty && !courseID.isEmpty && !periods.isEmpty }
    public func signFields(_ input: String, scanned: Bool) throws -> [String: String] {
        let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSign, !code.isEmpty else { throw CampusError.malformed }
        if scanned {
            guard ActivityScan(code) == nil, !code.lowercased().hasPrefix("http"),
                  code.prefix(while: { $0 != "," }).count != 80 else { throw CampusError.unsafe }
            if let object = try? JSONDecoder().decode(Value.self, from: Data(code.utf8)),
               object["target"] != .null { throw CampusError.unsafe }
        } else if !code.allSatisfy({ $0.isASCII && $0.isNumber }) {
            throw CampusError.malformed
        }
        return ["classId": classID, "courseId": courseID, "courseDate": signDate,
                "jc": periods, "code": code]
    }
}

extension Endpoint {
    var isAttendanceWrite: Bool { self == .signCourse || self == .scanIn || self == .scanOut }
}

// 只向界面传递可识别的原因，避免原始回执含有签到码、人员或位置信息。
enum AttendanceIssue: LocalizedError {
    case location, closed, duplicate, invalidCode

    init?(_ text: String) {
        if ["超出范围", "不在签到范围", "距离过远", "定位失败", "请开启定位", "获取位置失败"].contains(where: text.contains) {
            self = .location
        } else if ["未开始", "已结束", "未开放", "已关闭"].contains(where: text.contains) {
            self = .closed
        } else if ["重复签到", "重复签退", "已签到", "已签退"].contains(where: text.contains) {
            self = .duplicate
        } else if ["签到码错误", "验证码错误", "码已过期", "码无效"].contains(where: text.contains) {
            self = .invalidCode
        } else { return nil }
    }
    var errorDescription: String? {
        switch self {
        case .location: return "未通过位置核验，请在现场使用学校官方端核实定位和范围。"
        case .closed: return "当前未开放，请核对签到或签退时间。"
        case .duplicate: return "学校提示已有记录，请先核对，勿重复提交。"
        case .invalidCode: return "码有误或已失效，请核对最新的码。"
        }
    }
}

extension Value {
    // 与安卓详情页一致，撤回权限由学校返回的 isCancel 决定。
    public var canWithdraw: Bool { self["isCancel"].yes }

    // 外层 code 已由 Value.response 校验。拒绝业务失败及与所提交动作不符的回执。
    func checkWriteReceipt(for endpoint: Endpoint, envelope: Value = .null) throws {
        guard endpoint.isAttendanceWrite || endpoint == .reserve || endpoint == .withdrawLeave else { return }
        if self == .flag(false) || self["success"] == .flag(false) || envelope["success"] == .flag(false) {
            throw CampusError.refused
        }
        let message = field("message", field("msg", text))
        let outer = envelope.field("message", envelope.field("msg"))
        for note in [outer, message] {
            if endpoint.isAttendanceWrite, let issue = AttendanceIssue(note) { throw issue }
            if ["失败", "错误", "无效", "已过期", "已结束", "未开始", "不在", "重复", "超出",
                "未成功", "已占用", "不可", "不允许", "false"].contains(where: note.contains) {
                throw CampusError.refused
            }
        }
        guard endpoint.isAttendanceWrite else { return }
        let expected = endpoint == .scanOut ? "签退成功" : "签到成功"
        let note = (message.isEmpty ? outer : message)
            .trimmingCharacters(in: CharacterSet(charactersIn: "！!。")).lowercased()
        if note.isEmpty {
            guard self["success"] == .flag(true) || envelope["success"] == .flag(true)
            else { throw CampusError.unknownResult }
        } else if ![expected, "成功", "操作成功", "true", "ok", "success"].contains(note) {
            throw CampusError.unknownResult
        }
    }
}

public enum CardHistory {
    public static func query(account: String, page: Int, range: ClosedRange<Date>?) throws -> [String: String] {
        var fields = ["pageNo": String(page), "pageSize": "20"]
        if !account.isEmpty { fields["accNum"] = account }
        if let range {
            let cal = CampusTime.calendar
            let first = cal.startOfDay(for: range.lowerBound)
            let last = cal.startOfDay(for: range.upperBound)
            guard let days = cal.dateComponents([.day], from: first, to: last).day, days <= 31
            else { throw CampusError.refused }
            fields["startTime"] = CampusTime.format(first) + " 00:00:00"
            fields["endTime"] = CampusTime.format(last) + " 23:59:59"
        }
        return fields
    }

    public static func amount(_ raw: String) -> String { format(raw, signed: true) }
    public static func balance(_ raw: String) -> String { format(raw, signed: false) }

    private static func format(_ raw: String, signed: Bool) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        guard raw.range(of: #"^[+-]?[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
              var n = Decimal(string: raw, locale: posix) else { return "—" }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &n, 2, .plain)
        let sign = rounded < 0 ? "-" : (signed ? "+" : "")
        let parts = abs(rounded).description.split(separator: ".")
        let cents = parts.count > 1 ? String(parts[1]) : ""
        return sign + "¥" + String(parts[0]) + "." + (cents + "00").prefix(2) + " CNY"
    }

    public static func rows(_ response: Value) throws -> [Value] {
        if response == .null { return [] }
        guard case .map = response else { throw CampusError.malformed }
        let data = response["data"]
        if data == .null { return [] }
        guard case .map = data else { throw CampusError.malformed }
        if data["list"] == .null { return [] }
        guard let values = data["list"].array, values.allSatisfy({
            if case .map = $0 { return true }
            return false
        }) else { throw CampusError.malformed }
        return values
    }
}
