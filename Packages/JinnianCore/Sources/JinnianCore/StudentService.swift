import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// 需按当前学生或当前对象构造的服务。标识由已登录会话和上一页结果提供。
public enum StudentService: Sendable, Hashable {
  case profile, photos
  case libraryHours(String)
  case clubList(Int, ClubSection = .created)
  case joinClub(String)
  case credit(Int, Int)
  case creditRank(Int)
  case dorm
  case dormNote(String)
  case sendCardCode
  case card(Bool, String)
  case reservation(String)
  case coupon(String)
  case rating(String, Int, Int, Int, String)

  public var changes: Bool {
    switch self {
    case .joinClub, .dormNote, .sendCardCode, .card, .rating: return true
    default: return false
    }
  }
  public func request(token: String, student: String) throws -> URLRequest {
    guard !token.isEmpty else { throw CampusError.expired }
    var c = URLComponents()
    c.host = "xuegong.jhc.cn"
    c.scheme = "https"
    var params = [String: String]()
    var body: Value?
    switch self {
    case .profile:
      c.path = "/cloud/portrait/student-info/getStudentInfo"
      body = ["studentKey": .string(student)]
    case .photos: c.path = "/cloud/permission/permission-id-photo/recentPhoto"
    case .libraryHours(let type):
      c.path = "/cloud/reserve/reserve-lib-config/byType"
      params = ["type": type]
    case .reservation(let id):
      c.path = "/cloud/reserve/reserve-lib-order/details"
      params = ["id": id]
    case .coupon(let id):
      c.path = "/cloud/ykt/ykt-consumption-coupons-details/couponsDetails"
      params = ["id": id]
    case .clubList(let page, let section):
      guard page > 0 else { throw CampusError.malformed }
      params = ["currentPage": String(page), "pageSize": "20"]
      switch section {
      case .created, .joined:
        c.path = "/cloud/activity/activity-org-user/mineOrgPage"
        params["isMine"] = section == .created ? "true" : "false"
      case .applied:
        c.path = "/cloud/activity/activity-org-apply/mineApply"
      case .received:
        c.path = "/cloud/activity/activity-org-apply/mineApprove"
        params["isMine"] = "true"
      }
    case .joinClub(let sno):
      guard !sno.isEmpty else { throw CampusError.malformed }
      c.path = "/cloud/activity/activity-org-apply/apply"
      body = ["organizationSno": .string(sno), "applyRemark": ""]
    case .credit(let year, let page):
      c.path = "/cloud/activity/activity-grades/mineHistory"
      params = ["year": String(year), "currentPage": String(page), "pageSize": "20"]
    case .creditRank(let year):
      c.path = "/cloud/activity/activity-grades/mineStatistics"
      params = ["year": String(year)]
    case .dorm: c.path = "/cloud/dorm/dorm-night/mineStatus"
    case .dormNote(let remark):
      guard !remark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw CampusError.malformed
      }
      c.path = "/cloud/dorm/dorm-night/optionMineAbnormal"
      body = ["remark": .string(remark)]
    case .sendCardCode:
      c.path = "/cloud/permission/wx/sendOrderValidCode"
      body = [:]
    case .card(let lost, let code):
      guard code.utf8.count == 4, code.utf8.allSatisfy({ (48...57).contains($0) }) else {
        throw CampusError.malformed
      }
      c.path = "/dc/mobile/lost-card-history"
      body = ["phoneCode": .string(code), "isLost": .flag(lost)]
    case .rating(let id, let a, let b, let d, let remark):
      guard !id.isEmpty, [a, b, d].allSatisfy({ (1...5).contains($0) }) else {
        throw CampusError.malformed
      }
      c.path = "/cloud/activity/activity-appraise"
      body = [
        "activityId": .string(id), "answer1": .string(String(a)), "answer2": .string(String(b)),
        "answer3": .string(String(d)), "remark": .string(remark),
      ]
    }
    if !params.isEmpty {
      c.queryItems = params.keys.sorted().map { URLQueryItem(name: $0, value: params[$0]) }
    }
    guard let url = c.url else { throw CampusError.unsafe }
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.setValue(token, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpMethod = "POST"
      request.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(body)
    }
    return request
  }
  public func sample() throws -> Value {
    switch self {
    case .profile:
      return [
        "name": "小金", "collegeName": "设计学院", "className": "交互 01", "subjectName": "数字媒体",
        "classTeacherName": "陈老师",
      ]
    case .photos: return []
    case .credit:
      return [
        "totalGrades": "42",
        "itemVoList": ["records": [["activityName": "志愿服务", "grades": "2", "type": "公益"]]],
      ]
    case .creditRank: return ["classRank": "6", "collegeRank": "86", "schoolRank": "780"]
    case .dorm: return ["status": "正常"]
    case .libraryHours: return ["startTime": "08:00", "endTime": "22:00"]
    case .reservation: return ["status": "模拟预约"]
    case .coupon: return ["data": ["usableDate": "工作日", "usableRange": "校内食堂"]]
    case .clubList(_, let section):
      switch section {
      case .created: return [["name":"光影社", "category":"摄影", "leaderName":"阿禾"]]
      case .joined: return [["name":"青禾志愿社", "teacher":"周老师"]]
      case .applied: return [["organizationName":"书法社", "status":"10", "createTime":"周三"]]
      case .received: return [["name":"小林", "organizationName":"光影社", "status":"10"]]
      }
    default: throw CampusError.refused
    }
  }
}

private final class ActionPolicy: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
public final class Actions: Sendable {
  private let transport: URLSession
  public init() {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    transport = URLSession(configuration: config, delegate: ActionPolicy(), delegateQueue: nil)
  }
  deinit { transport.invalidateAndCancel() }
  public func cancel() { transport.invalidateAndCancel() }
  public func perform(_ service: StudentService, token: String, student: String) async throws
    -> Value
  {
    let r = try service.request(token: token, student: student)
    try Task.checkCancellation()
    do {
      let (data, response) = try await transport.data(for: r)
      guard let http = response as? HTTPURLResponse, data.count <= 8_388_608 else {
        throw CampusError.malformed
      }
      return try Value.response(data, status: http.statusCode)
    } catch CampusError.expired { throw CampusError.expired } catch CampusError.refused {
      throw CampusError.refused
    } catch {
      if service.changes { throw CampusError.unknownResult }
      throw error as? CampusError ?? CampusError.disconnected
    }
  }
}
