import Foundation

/// 课表的一周。两个端点都表示当天的起点，查询课程时包含周日这一天。
public struct TimetableWeek {
    public let monday: Date
    public let sunday: Date
    private let calendar: Calendar

    /// offsetWeeks 为 0 表示本周，负数向前翻，正数向后翻。
    public init?(containing date: Date, offsetWeeks: Int = 0, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // 公历的星期编号从周日 1 开始。指定周一为起点，避免受设备地区偏好影响。
        calendar.firstWeekday = 2

        guard let current = calendar.dateInterval(of: .weekOfYear, for: date),
              let monday = calendar.date(byAdding: .weekOfYear, value: offsetWeeks, to: current.start),
              let sunday = calendar.date(byAdding: .day, value: 6, to: monday) else {
            return nil
        }

        self.calendar = calendar
        self.monday = monday
        self.sunday = sunday
    }

    /// 课表选中位置从 1 开始，周一对应偏移量 0。
    public func day(at index: Int) -> Date? {
        guard (1...7).contains(index) else { return nil }
        return calendar.date(byAdding: .day, value: index - 1, to: monday)
    }
}
