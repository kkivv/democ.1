# JinnianCore · 第一课，计算一周的课表日期

从项目根目录运行 `swift test --package-path Packages/JinnianCore`。在 Windows 上请使用安装 Swift 后新开的终端。需要 Swift 6 或更高版本，无第三方依赖。

## 先猜结果，再看代码

假设在东八区，今天是 2027 年 1 月 3 日星期日。点下一周，再点星期三。先找本周一 12 月 28 日，加一周得到 1 月 4 日，再加两天得到 **1 月 6 日**。

```swift
import Foundation
import JinnianCore

func nextWednesday(from today: Date, in zone: TimeZone) -> Date? {
    let nextWeek = TimetableWeek(containing: today, offsetWeeks: 1, timeZone: zone)
    return nextWeek?.day(at: 3)
}
```

1. [Package.swift](Package.swift) 把业务库和测试分开。App 只需要业务库。
2. [TimetableWeek.swift](Sources/JinnianCore/Timetable/TimetableWeek.swift) 用结构体把周一、周日和选日方法放在一起。let 表示确定以后不再改变。init? 表示如果日历无法计算，就不创建这个值。问号让调用方知道结果可能为空。
3. day(at: 3) 的 3 表示第三天。从第一格走到第三格只走两步，所以代码加 index - 1 天。0 和 8 超过一周范围，返回 nil。
4. [测试](Tests/JinnianCoreTests/TimetableWeekTests.swift) 用循环读取[六组样例](Tests/JinnianCoreTests/Fixtures/weeks.json)，还会查七天的顺序、越界和时区边界。测试资源从项目文档复制，之后在包内独立维护。Windows SwiftPM 可能在包根生成 Info.plist 和 weeks.json 副本，已在此包忽略。

## 规则边界

本包按指定时区的公历计算自然周。Date 表示一个瞬间，显示或传给学校时要用同一时区取出年月日。sunday 是星期日的起点，按日期查询时包含星期日。如果用时间戳过滤整周课程，应以次周一为不包含的结束边界。学校教学周编号需另查校历。

已在 Windows Swift 6.4.4 下通过三项 XCTest。尚未接学校接口、创建 iOS 界面或验证真机。下一步可用合成数据练习按天解析课程，保留没有课的星期二，保证星期三的课不会提前一天。
