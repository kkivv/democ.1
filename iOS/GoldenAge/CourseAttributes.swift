import ActivityKit
import Foundation

struct CourseAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    let course: String
    let room: String
    let start: Date
    let end: Date
    let during: Bool
    let inClass: Bool

    var range: String {
      let f = DateFormatter()
      f.locale = Locale(identifier: "zh_CN")
      f.timeZone = TimeZone(identifier: "Asia/Shanghai")
      f.dateFormat = "HH:mm"
      return f.string(from: start) + " – " + f.string(from: end)
    }
    var link: URL? { URL(string: "goldenage://course/\(Int(start.timeIntervalSince1970))") }
  }
  let planned: Date
}
