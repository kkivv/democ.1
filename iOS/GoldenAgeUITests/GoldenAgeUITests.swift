import XCTest

final class GoldenAgeUITests: XCTestCase {
  @MainActor private func launchDemo() -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "--sample-campus", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
    ]
    app.launch()
    XCTAssertTrue(
      app.staticTexts["离线体验 · 示例数据"].waitForExistence(timeout: 8) || app.buttons["退出体验"].exists)
    return app
  }

  @MainActor private func capture(_ name: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  @MainActor func testTabAndCourse() {
    let app = launchDemo()
    XCTAssertTrue(app.descendants(matching: .any)["home.header"].waitForExistence(timeout: 5))
    let course = app.buttons["课表"].firstMatch
    XCTAssertTrue(course.waitForExistence(timeout: 4))
    capture("Home")
    course.tap()
    XCTAssertTrue(app.buttons["下一周"].waitForExistence(timeout: 4))
    app.buttons["下一周"].tap()
    app.buttons["上一周"].tap()
    app.buttons["今天"].firstMatch.tap()
    for name in ["服务", "消息", "我的"] {
      app.tabBars.buttons[name].tap()
      XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 4))
    }
  }

  @MainActor func testDemoCourseSignAndHistory() {
    let app = launchDemo()
    app.buttons["课表"].firstMatch.tap()
    let lesson = app.buttons["timetable.lesson"].firstMatch
    XCTAssertTrue(lesson.waitForExistence(timeout: 6))
    lesson.tap()
    app.buttons["签到"].firstMatch.tap()
    let field = app.secureTextFields["签到码"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("0012")
    app.buttons["模拟签到"].tap()
    XCTAssertTrue(app.staticTexts["本地模拟签到成功"].waitForExistence(timeout: 4))
    app.buttons["返回课程详情"].tap()
    app.buttons["考勤历史"].tap()
    XCTAssertTrue(app.navigationBars["考勤"].waitForExistence(timeout: 5))
  }

  @MainActor func testDemoCardHistoryFilter() {
    let app = launchDemo()
    app.buttons["一卡通"].firstMatch.tap()
    XCTAssertTrue(app.buttons["交易记录"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["刷新付款码"].exists)
    app.buttons["交易记录"].tap()
    app.buttons["按日期筛选"].tap()
    app.buttons["查询"].tap()
    let expense = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "-¥12.50 CNY"))
    XCTAssertTrue(expense.firstMatch.waitForExistence(timeout: 5))
    app.buttons["清除筛选"].tap()
    let credit = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "+¥50.00 CNY"))
    XCTAssertTrue(credit.firstMatch.waitForExistence(timeout: 5))
  }

  @MainActor func testHistoryFromWeek() {
    let app = launchDemo()
    app.buttons["课表"].firstMatch.tap()
    let link = app.buttons["timetable.history"]
    XCTAssertTrue(link.waitForExistence(timeout: 5))
    capture("Timetable")
    link.tap()
    XCTAssertTrue(app.navigationBars["考勤"].waitForExistence(timeout: 5))
  }

  @MainActor func testHomeModesAndLinks() {
    let app = launchDemo()
    app.buttons["home.edit"].firstMatch.tap()
    XCTAssertTrue(app.segmentedControls.buttons["丰富"].waitForExistence(timeout: 5))
    app.segmentedControls.buttons["丰富"].tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(app.buttons["座位预约"].waitForExistence(timeout: 6))
    capture("Rich")
    app.buttons["座位预约"].tap()
    XCTAssertTrue(app.navigationBars["座位预约"].waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["home.edit"].tap()
    app.segmentedControls.buttons["精简"].tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["home.expand"].tap()
    XCTAssertTrue(app.buttons["考勤历史"].waitForExistence(timeout: 4))
  }

  @MainActor func testClubAndCredits() {
    let app = launchDemo()
    let expand = app.buttons["home.expand"]
    if expand.exists { expand.tap() }
    app.buttons["社团活动"].firstMatch.tap()
    app.buttons["我的社团"].firstMatch.tap()
    let joined = app.segmentedControls.buttons["已加入"]
    XCTAssertTrue(joined.waitForExistence(timeout: 5))
    joined.tap()
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "青禾志愿社")).firstMatch.waitForExistence(timeout: 5))
    capture("Clubs")
    app.tabBars.buttons["我的"].tap()
    app.buttons["我参加的活动"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["学校排名"].waitForExistence(timeout: 5) ||
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "学校排名")).firstMatch.exists)
    capture("Credits")
  }

  @MainActor func testLeaveRegion() {
    let app = launchDemo()
    app.buttons["请假"].firstMatch.tap()
    app.buttons["新建请假"].tap()
    let region = app.buttons["leave.region"].firstMatch
    XCTAssertTrue(region.waitForExistence(timeout: 5))
    region.tap()
    XCTAssertTrue(app.staticTexts["浙江省金华市婺城区"].waitForExistence(timeout: 5))
    capture("Regions")
    app.buttons["取消"].firstMatch.tap()
    XCTAssertTrue(region.exists)
  }

  @MainActor func testGradeAndExit() {
    let app = launchDemo()
    app.buttons["成绩"].firstMatch.tap()
    XCTAssertTrue(
      app.staticTexts["课程成绩"].waitForExistence(timeout: 5) || app.navigationBars["成绩"].exists)
    let score = app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS %@", "92分")
    ).firstMatch
    XCTAssertTrue(score.waitForExistence(timeout: 6))
    app.buttons["退出体验"].tap()
    XCTAssertTrue(app.buttons["离线体验"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.tabBars.buttons["我的"].exists)
  }
}
