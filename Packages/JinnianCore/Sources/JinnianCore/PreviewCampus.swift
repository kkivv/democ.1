import Foundation

/// 体验模式只存活于本次会话，绝不调用学校，也不生成能在终端上使用的付款码。
public actor PreviewCampus {
    private var signed = Set<[String]>()
    private var attendance = [Value]()
    private var present = Set<String>()
    private var joined = Set<String>()
    private var reads = Set<String>()
    private var tasks: [Value] = [["id":"old","title":"请假备案","status":"20","configId":"1","isMine":.flag(true),
        "dataMap":["reason":"无课（事假）","destination":"金华","remark":"家庭事务","start_time":"周二 08:00","end_time":"周二 17:00"]]]
    private var reservations = [Value]()
    private var notes = [Value]()
    public init() {}
    public func response(_ endpoint: Endpoint, fields f: [String:String] = [:], body: Value? = nil) throws -> Value {
        let now = Date()
        let today = CampusTime.format(now)
        let id = f["id"] ?? "a"
        let event: Value = ["id":"a","theme":"银杏大道 · 秋日摄影漫步","communityName":"光影社","activityTime":"周五 16:30",
            "activityAddress":"图书馆南门","peopleNums":"30","hasSignNums":.string(joined.isEmpty ? "18":"19"),
            "activityFlow":"带上手机或相机，出发前在图书馆南门集合。","activityTarget":"全校学生","isPublic":.flag(true),
            "isRegister":.flag(!joined.contains("a")),"isApply":.flag(joined.contains("a")),"isCancelRegister":.flag(joined.contains("a"))]
        if let p = Int(f["currentPage"] ?? f["pageNo"] ?? ""), p > 1 { return endpoint == .history ? ["data":["list":[]]] : [] }
        switch endpoint {
        case .profile: return ["name":"小金","days":"368","isInSchool":.flag(true),"isInDorm":.flag(false)]
        case .week:
            let subjects = ["交互设计基础","程序设计","大学英语","设计史","数据结构","校园创作实践","光影实验"]
            return .list((0..<7).map { i in
                let course = subjects[i]
                let first: Value = ["classId":"demo","courseId":.string(course),"courseName":.string(course),"teacherName":"陈老师","classroom":.string("教学楼 \(301+i)"),"jc":"1–2","startTime":"08:00","endTime":"09:35"]
                let second: Value = ["classId":"demo","courseId":"移动应用开发","courseName":"移动应用开发","teacherName":"周老师","classroom":"实训楼 402","jc":"5–6","startTime":"13:30","endTime":"15:05"]
                return ["itemList":.list(i == 1 ? [second] : [first,second])]
            })
        case .calendar: return [["startDate":"2020-01-01","endDate":"2035-12-31","zc":"12"]]
        case .terms: return [["academicYear":"2026–2027","academicTerm":"1"],["academicYear":"2025–2026","academicTerm":"2"]]
        case .scores: return f["xq"] == "1" ? [["courseName":"交互设计基础","cj":"92"],["courseName":"综合实践","cj":"优秀"],["courseName":"大学英语","cj":"86.5"]] : [["courseName":"高等数学","cj":"91"]]
        case .signCourse:
            guard let course = f["courseId"], let day = f["courseDate"], let jc = f["jc"],
                  f["code"]?.isEmpty == false, signed.insert([course, day, jc]).inserted
            else { throw CampusError.refused }
            attendance.insert(["courseName":.string(course), "courseDate":.string(day),
                               "classRoom":.string(jc), "status":"已到"], at:0)
            return .flag(true)
        case .attendance:
            return .list(attendance + [["courseName":"移动应用开发","courseDate":.string(today),"classRoom":"实训楼 402","status":"已到"]])
        case .scanIn:
            guard present.insert(id).inserted else { throw CampusError.refused }
            return "签到成功"
        case .scanOut:
            guard present.remove(id) != nil else { throw CampusError.refused }
            return "签退成功"
        case .withdrawLeave:
            guard let index = tasks.firstIndex(where: { $0.field("id") == id && $0.canWithdraw })
            else { throw CampusError.refused }
            tasks.remove(at:index)
            return .null
        case .wallet: return ["balance":"86.50","accNum":"sample","accStatusNum":"1"]
        case .history:
            let yesterday = CampusTime.format(now.addingTimeInterval(-86400))
            let rows: [Value] = [
                ["businessName":"一食堂","feeName":"消费","monDeal":"-12.50","dealTime":.string(today + " 12:30:00")],
                ["feeName":"充值","monDeal":"50.00","dealTime":.string(yesterday + " 09:00:00")]
            ]
            return ["data":["list":.list(rows.filter {
                $0.field("dealTime") >= (f["startTime"] ?? "") && $0.field("dealTime") <= (f["endTime"] ?? "9999")
            })]]
        case .coupons: return [["couponsName":"食堂午餐券","priceDescribe":"满 10 减 2","endDate":"本学期"]]
        case .notices: return ["messageNotifyMobileVoList":[["appName":"图书馆","msgOverview":"期末延长开放时间","createTime":"10:20","id":"1"]]]
        case .channels: return [["appName":"图书馆","description":"期末延长开放时间","lastTime":"10:20","id":"1","isRead":.number(reads.contains("1") ? 0:1)]]
        case .inbox: return [["id":"1","appName":"图书馆","msgOverview":"期末延长开放时间","createTime":"10:20","contentList":[["key":"开放安排","value":"期末复习期间，三楼阅览室开放至 22:00。"]]]]
        case .read: reads.insert(f["appId"] ?? ""); return .null
        case .events: return [event]
        case .event: return event
        case .join: joined.insert(id); return .null
        case .cancelJoin: joined.remove(id); return .null
        case .mine: return .list(joined.isEmpty ? [] : [event])
        case .clubs: return [["sno":"1","name":"光影社","deptName":"设计学院","category":"摄影","peopleNums":"58"]]
        case .club: return ["name":"光影社","introduction":"记录校园的光与影。","advisor":"李老师","monitorName":"阿禾"]
        case .second: return ["allGrades":"32","voList":[["title":"校园创意节","rewardTime":"本学期","grades":"2"]]]
        case .honors: return [["name":"校园创意大赛","content":"二等奖","grades":"5"]]
        case .points: return ["totalGrades":"42","itemVoList":["records":[["name":"志愿服务","grades":"2"]]]]
        case .sport: return ["allMiles":"42.6","allHours":"6.5","allDays":"16","mouthVoList":[["mouth":"本月","miles":"14.2","allDays":"5"]]]
        case .assessment: return [["term":"2025–2026 学年","totalGrades":"89","classRank":"6","dgrades":"93"]]
        case .exitSchool: return ["bookNums":"0","dorm":"未办理"]
        case .survey: return [["name":"教学体验问卷","description":"课程反馈","formStatus":"进行中"]]
        case .dorm: return [["area":"学生公寓","accessTime":"昨日 21:28","isIn":.flag(true)]]
        case .stay: return [["holidayName":"国庆假期","destination":"金华","startDate":"10-01","endDate":"10-07"]]
        case .agenda:
            var result = notes.filter { $0.field("date").hasPrefix(f["monthStr"] ?? "") }
            if today.hasPrefix(f["monthStr"] ?? "") {
                result.append(["date":.string(today),"dataList":[["title":"小组讨论","content":"图书馆研讨室","reminderTime":"16:30"]]])
            }
            return .list(result)
        case .addAgenda:
            notes.append(["date":.string(String((f["reminderTime"] ?? "").prefix(10))),"dataList":[.map(f.mapValues(Value.string))]])
            return .null
        case .pending: return []
        case .submitted: return .list(tasks.filter { f["configId"] == nil || $0.field("configId") == f["configId"] })
        case .detail: return tasks.first { $0.field("id") == id } ?? .null
        case .apply:
            guard let body else { throw CampusError.malformed }
            let title = ["1":"请假备案","2":"报修","3":"咨询","4":"投诉建议"][body.field("flowTaskId")] ?? "办事申请"
            tasks.insert(["id":.string(UUID().uuidString),"configId":body["flowTaskId"],"isMine":.flag(true),"isCancel":.flag(true),"title":.string(title),"dataMap":body["params"],"createTime":.string(today),"status":"10"],at:0)
            return .null
        case .finishLeave:
            guard let index = tasks.firstIndex(where: { $0.field("id") == id }), case .map(var item) = tasks[index],
                  case .map(var data) = item["dataMap"] else { throw CampusError.refused }
            data["is_remove"] = .flag(true)
            item["dataMap"] = .map(data)
            tasks[index] = .map(item)
            return .null
        case .upload: return "demo.jpg"
        case .addresses: return [["area1":"教学楼","area2":"一楼"]]
        case .library: return .list(reservations)
        case .branches: return ["阅览室"]
        case .dates: return [["date":.string(today)],["date":.string(CampusTime.format(now.addingTimeInterval(86400)))]]
        case .zones: return [["id":"1","name":"三楼东区"]]
        case .desks: return [["deskName":"书桌 A","seats":.list((1...12).map { i in
            ["no":.string("A\(i)"),"status":.string(i % 4 == 0 || reservations.contains(where: { $0.field("position") == "A\(i)" }) ? "busy":"free")]
        })]]
        case .reserve:
            guard let seat = f["seatId"], !seat.isEmpty, !reservations.contains(where: { $0.field("position") == seat }) else { throw CampusError.refused }
            reservations.append(["name":"阅览室","id":.string(UUID().uuidString),"position":.string(f["seatId"] ?? ""),"date":.string(f["orderDate"] ?? ""),"startTime":.string(f["startTime"] ?? ""),"endTime":.string(f["endTime"] ?? ""),"canRelease":.flag(true)])
            return .null
        case .releaseSeat: reservations.removeAll { $0.field("id") == id }; return .null
        case .electric: return [["buildingName":"银杏苑","roomName":"302","price":"50.00","createTime":"上周三"]]
        case .flats,.buildings,.floors,.rooms: return [["id":"1","name":.string(endpoint == .rooms ? "302":"1")]]
        case .power: return ["rest":"43.6"]
        case .dining: return [["name":"第一食堂","id":"1","address":"图书馆东侧"]]
        case .foods: return [["name":"番茄鸡蛋面","price":"9.00"],["name":"菌菇牛肉饭","price":"15.00"]]
        case .drive: return [["name":"设计笔记.pdf","fileType":"PDF","updateTime":"昨天"]]
        case .donation,.menu,.sst: return []
        case .vpnTicket,.renewConfig,.renew,.renewTicket,.login,.sms,.payment,.match,.valid,.logout: throw CampusError.refused
        }
    }
}
