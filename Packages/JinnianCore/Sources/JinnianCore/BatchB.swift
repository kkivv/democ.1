import Foundation

public struct CourseWindow: Equatable, Sendable {
    public let title, room: String
    public let start, end: Date

    public init?(_ lesson: Lesson) {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = CampusTime.zone
        fmt.dateFormat = "yyyy-MM-dd HH:mm"
        guard let start = fmt.date(from: lesson.day + " " + lesson.start),
              let end = fmt.date(from: lesson.day + " " + lesson.end), start < end else { return nil }
        self.start = start
        self.end = end
        title = lesson.title
        room = lesson.room
    }

    public func isCurrent(_ now: Date) -> Bool { start <= now && now < end }
    public func reminder(minutes: Int) -> Date { start.addingTimeInterval(-60 * Double(minutes)) }

    // 下节课的提示不挤掉正在上的课。调课后以最新课表重新计算。
    public static func schedule(_ lessons: [Lesson], from now: Date, minutes: Int)
        -> [(course: CourseWindow, fire: Date)] {
        let ordered = lessons.compactMap(CourseWindow.init).filter { $0.end > now }
            .sorted { $0.start < $1.start }
        var available = now
        var result = [(CourseWindow, Date)]()
        for course in ordered where course.end > available {
            result.append((course, max(available, course.reminder(minutes: minutes))))
            available = course.end
        }
        return result
    }
}

public enum CampusSky: String, CaseIterable, Sendable {
    case sun = "晴", mixed = "晴间多云", cloudy = "阴", rain = "雨", snow = "雪", storm = "雷雨", fog = "雾"
    public init?(code: Int) {
        switch code {
        case 0: self = .sun
        case 1, 2: self = .mixed
        case 3: self = .cloudy
        case 45, 48: self = .fog
        case 51...57, 61...67, 80...82: self = .rain
        case 71...77, 85, 86: self = .snow
        case 95, 96, 99: self = .storm
        default: return nil
        }
    }
}

public struct Province: Decodable, Sendable {
    public struct City: Decodable, Sendable {
        public let name: String
        public let districts: [String]
    }
    public let name: String
    public let cities: [City]
}
public struct LeaveRegion: Equatable, Sendable {
    public let province, city, district: String
    public init(_ province: String = "浙江省", _ city: String = "金华市", _ district: String = "婺城区") {
        self.province = province
        self.city = city
        self.district = district
    }
    public var text: String {
        let omit = city == province || ["省直辖县", "自治区直辖县级行政区划", "市辖区"].contains(city)
        return province + (omit ? "" : city) + (district == city ? "" : district)
    }
}

public enum ClubSection: String, CaseIterable, Sendable {
    case created = "已创建", joined = "已加入", applied = "已申请", received = "被申请"
}

extension Value {
    public var clubLogo: URL? {
        let logo = self["logoImg"] == .null ? self["organizationLogo"] : self["logoImg"]
        let text = logo.array?.first?.text ?? logo.text
        let raw: String
        if text.hasPrefix("[") {
            guard let paths = try? JSONDecoder().decode([String].self, from: Data(text.utf8)),
                  let first = paths.first else { return nil }
            raw = first
        } else { raw = text }
        guard !raw.isEmpty, raw != "null", !raw.hasPrefix("//"),
              !raw.contains(".."), !raw.contains("\\") else { return nil }
        if URLComponents(string: raw)?.scheme != nil {
            guard let url = SchoolWeb.address(raw), url.scheme == "https",
                  let host = url.host, host == "jhc.cn" || host.hasSuffix(".jhc.cn") else { return nil }
            return url
        }
        let path = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        return SchoolWeb.address("https://xuegong.jhc.cn/" + (path.hasPrefix("cloud/") ? path : "cloud/" + path))
    }

    public var clubStatus: String {
        switch field("status") {
        case "10": return "待审核"
        case "20": return "已通过"
        case "-10": return "已拒绝"
        case "-30": return "已退回"
        default: return field("status")
        }
    }

    public func morePages(after page: Int, size: Int = 20) -> Bool {
        guard let rows = try? rows(), !rows.isEmpty else { return false }
        if let total = Int(field("total")) { return page * size < total }
        if let pages = Int(field("pages")) { return page < pages }
        return rows.count >= size
    }
}

extension Lesson {
    /// 同名课程可能跨班、跨节次。只有一条记录明确匹配时才在签到页展示结果。
    public func attendanceStatus(in response: Value) -> String? {
        guard let records = try? response.rows(), !periods.isEmpty else { return nil }
        let matches = records.filter { row in
            row.field("courseName") == title &&
            String(row.field("courseDate").prefix(10)) == day &&
            row.field("jc") == periods &&
            (group.isEmpty || row.field("className") == group) &&
            (row.field("startTime").isEmpty || String(row.field("startTime").prefix(5)) == start)
        }
        guard matches.count == 1, let status = matches.first?.field("status"), !status.isEmpty else { return nil }
        return status
    }
}
