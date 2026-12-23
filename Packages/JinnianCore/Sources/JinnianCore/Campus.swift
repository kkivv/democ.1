import Foundation

public enum CampusError: Error, LocalizedError, Equatable, Sendable {
    case expired, refused, malformed, disconnected, unsafe, storage, unknownResult, password, busy
    case timeout, dns
    public var errorDescription: String? {
        switch self {
        case .expired: return "登录已失效，请重新登录。"
        case .refused: return "学校未接受本次请求，请检查信息或使用学校官方渠道。"
        case .malformed: return "返回的数据格式与预期不符，暂时无法显示。"
        case .disconnected: return "暂时连不上学校，请检查网络，部分服务可能需要校园网。"
        case .timeout: return "学校服务响应超时，请检查网络后重试。"
        case .dns: return "无法解析学校服务器地址，请检查当前网络的 DNS。"
        case .unsafe: return "无法安全连接到学校。"
        case .storage: return "无法访问本机钥匙串，请解锁设备后再试。"
        case .unknownResult: return "提交结果尚未确认，请先查学校记录，避免重复提交。"
        case .password: return "无法处理此密码，请核对长度或使用学校官方渠道。"
        case .busy: return "已有操作正在进行，请稍候。"
        }
    }
}

// JSON 数字也可能是业务编号，不能先转为 Double 再拼回字符串。
public enum Value: Codable, Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral {
    case string(String), number(Decimal), flag(Bool), list([Value]), map([String: Value]), null
    public init(stringLiteral value: String) { self = .string(value) }
    public init(dictionaryLiteral elements: (String, Value)...) { self = .map(Dictionary(uniqueKeysWithValues: elements)) }
    public init(arrayLiteral elements: Value...) { self = .list(elements) }
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .flag(b) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let n = try? c.decode(Decimal.self) { self = .number(n) }
        else if let a = try? c.decode([Value].self) { self = .list(a) }
        else { self = .map(try c.decode([String:Value].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .string(let x): try c.encode(x)
        case .flag(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .map(let x): try c.encode(x)
        case .list(let x): try c.encode(x)
        }
    }
    public subscript(_ key: String) -> Value {
        if case let .map(dict) = self { return dict[key] ?? .null }
        return .null
    }
    public var text: String {
        switch self {
        case .string(let s): return s.trimmingCharacters(in: .whitespacesAndNewlines)
        case .number(let n): return n.description
        case .flag(let b): return b ? "true" : "false"
        default: return ""
        }
    }
    public var yes: Bool { ["true","1","是"].contains(text.lowercased()) }
    public func field(_ key: String, _ fallback: String = "") -> String {
        let s = self[key].text
        return s.isEmpty ? fallback : s
    }
    public var array: [Value]? { if case .list(let a) = self { return a }; return nil }
    public func rows() throws -> [Value] {
        guard let items = array ?? self["records"].array else { throw CampusError.malformed }
        return items
    }
    public func require(_ key: String) throws -> String {
        guard !field(key).isEmpty else { throw CampusError.malformed }
        return field(key)
    }
    public static func response(_ bytes: Data, status: Int, endpoint: Endpoint? = nil) throws -> Value {
        if status == 401 { throw CampusError.expired }
        guard (200...299).contains(status) else { throw CampusError.disconnected }
        guard let json = try? JSONDecoder().decode(Value.self, from: bytes),
              case .map(let obj) = json, case .number(let code) = obj["code"] else { throw CampusError.malformed }
        if code == 401 { throw CampusError.expired }
        if let endpoint, endpoint.isAttendanceWrite {
            let message = json.field("message", json.field("msg"))
            if let reason = AttendanceIssue(message) { throw reason }
        }
        guard code == 1 else { throw CampusError.refused }
        let value = obj["data"] ?? json
        if let endpoint, endpoint.changesRecords {
            try value.checkWriteReceipt(for: endpoint, envelope: json)
        }
        return value
    }
}
public enum LoginResult: Equatable, Sendable {
    case session(String), sms(phone: String, challenge: String), changePassword
    public init(_ data: Value) throws {
        let simple = data["isSimplePwd"]
        if simple == .flag(true) { self = .changePassword; return }
        guard simple == .null || simple == .flag(false) else { throw CampusError.malformed }
        if data["token"] != .null {
            guard case let .string(s) = data["token"]["token"], !s.isEmpty,
                  !s.contains(where: { $0.isWhitespace || $0.isNewline }) else { throw CampusError.malformed }
            self = .session(s)
        } else {
            self = .sms(phone: try data.require("mobile"), challenge: try data.require("uuid"))
        }
    }

    // 与 Android 登录协议一致，补充平面字符按两个 UTF-16 单元独立编码。
    public static func passwordBytes(_ input: String) -> Data {
        var out = Data()
        for c in input.utf16 {
            if c < 128 { out.append(UInt8(c)) }
            else {
                if c < 2048 { out.append(UInt8(192 | c >> 6)) }
                else {
                    out.append(UInt8(224 | c >> 12))
                    out.append(UInt8(128 | (c >> 6) & 63))
                }
                out.append(UInt8(128 | (c & 63)))
            }
        }
        return out
    }
}

public enum CampusTime {
    public static let zone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 28800)!
    public static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        c.firstWeekday = 2
        return c
    }
    public static func format(_ date: Date, _ pattern: String = "yyyy-MM-dd") -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.calendar = calendar
        f.timeZone = zone
        f.dateFormat = pattern
        return f.string(from: date)
    }
    public static func validDay(_ text: String) -> Bool {
        let p = text.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, (1...9999).contains(p[0]), (1...12).contains(p[1]), (1...31).contains(p[2]),
              let d = calendar.date(from: DateComponents(year:p[0],month:p[1],day:p[2])) else { return false }
        return format(d) == text
    }
}
public struct Lesson: Sendable, Identifiable {
    public let id: Int
    public let day, start, end, title, room, teacher, group, periods: String
    public let courseID, classID, signDate: String
    public static func week(_ payload: Value, monday: Date) throws -> [Lesson] {
        let calendar = CampusTime.calendar
        guard let days = payload.array ?? payload["data"].array,
              let sunday = calendar.date(byAdding:.day, value:6, to:monday) else { throw CampusError.malformed }
        let from = CampusTime.format(monday), through = CampusTime.format(sunday)
        var result = [Lesson]()
        for (index, bucket) in days.prefix(7).enumerated() {
            if bucket == .null { continue }
            guard case .map = bucket else { throw CampusError.malformed }
            if bucket["itemList"] == .null { continue }
            guard let items = bucket["itemList"].array,
                  let fallback = calendar.date(byAdding:.day, value:index, to:monday) else { throw CampusError.malformed }
            for item in items {
                let raw = item.field("courseDate",item.field("skrq"))
                let day = raw.isEmpty ? CampusTime.format(fallback) : String(raw.prefix(10))
                guard CampusTime.validDay(day) else { throw CampusError.malformed }
                let title = try item.require("courseName")
                let start = try clock(item.field("startTime")), end = try clock(item.field("endTime"))
                if day < from || day > through { continue }
                result.append(Lesson(id:result.count,day:day,start:start,end:end,title:title,
                                     room:item.field("classroom","教室待定"),teacher:item.field("teacherName"),
                                     group:item.field("className"),periods:item.field("jc"),
                                     courseID:item.field("courseId"),classID:item.field("classId"),
                                     signDate:item.field("courseDate",day)))
            }
        }
        return result.sorted { ($0.day,$0.start,$0.title) < ($1.day,$1.start,$1.title) }
    }
    private static func clock(_ raw: String) throws -> String {
        let parts = raw.split(separator:":",omittingEmptySubsequences:false)
        let n = parts.compactMap { Int($0) }
        guard n.count == parts.count, (2...3).contains(n.count), (0...23).contains(n[0]),
              n.dropFirst().allSatisfy({ (0...59).contains($0) }) else { throw CampusError.malformed }
        return String(format:"%02d:%02d",n[0],n[1])
    }
    public static func label(_ payload: Value, monday: Date) -> String? {
        let day = CampusTime.format(monday)
        for row in payload.array ?? payload["data"].array ?? [] {
            let a = String(row.field("startDate").prefix(10)), b = String(row.field("endDate").prefix(10))
            if a <= day, day <= b, CampusTime.validDay(a), CampusTime.validDay(b), !row.field("zc").isEmpty {
                return row.field("zc")
            }
        }
        return nil
    }
}
public struct Grade: Equatable, Sendable {
    public let course, result: String
    public init(_ row: Value) throws {
        course = try row.require("courseName")
        let s = row.field("cj","—")
        result = Double(s)?.isFinite == true ? s + "分" : s
    }
}

public struct Leave: Sendable {
    public static let reasons = ["有课（公假）","有课（事假）","有课（病假）","无课（事假）","无课（病假）"]
    public var reason = reasons[0]
    public var destination = ""
    public var remark = ""
    public var dorm = ""
    public var start = Date()
    public var end = Date().addingTimeInterval(3600)
    public init() {}
    public func issue(hasAttachment: Bool) -> String? {
        if [destination,remark,dorm].contains(where: { $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) { return "请填写去向、说明和住校情况。" }
        if start > end { return "结束时间不能早于开始时间。" }
        if reason.contains("病假") && !hasAttachment { return "病假须上传证明。" }
        return nil
    }
    public func body(files: [String]) -> Value {
        ["flowTaskId":.number(1),"params":["destination":.string(destination),"reason":.string(reason),
        "remark":.string(remark),"is_in_dorm":.string(dorm),
        "start_time":.string(CampusTime.format(start,"yyyy-MM-dd HH:mm:00")),
        "end_time":.string(CampusTime.format(end,"yyyy-MM-dd HH:mm:00")),
        "files":.list(files.map(Value.string))]]
    }
}
