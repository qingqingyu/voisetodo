import XCTest
import Foundation
#if canImport(VoiceTodoProtocols)
@testable import VoiceTodoProtocols
#else
@testable import VoiceTodo
#endif

final class ProtocolsTests: XCTestCase {

    func testPriorityRawValue() {
        XCTAssertEqual(Priority.high.rawValue, "high")
        XCTAssertEqual(Priority.normal.rawValue, "normal")
    }

    func testTodoCategoryEmoji() {
        XCTAssertEqual(TodoCategory.work.emoji, "💼")
        XCTAssertEqual(TodoCategory.study.emoji, "📚")
        XCTAssertEqual(TodoCategory.life.emoji, "🏠")
    }

    func testExtractedTodoCreation() {
        let todo = ExtractedTodo(title: "测试任务")
        XCTAssertEqual(todo.title, "测试任务")
        XCTAssertEqual(todo.priority, .normal)
        XCTAssertEqual(todo.categoryHint, .other)
    }

    func testTodoItemDataCreation() {
        let item = TodoItemData(title: "测试")
        XCTAssertEqual(item.title, "测试")
        XCTAssertFalse(item.isCompleted)
    }

    func testTodoItemDataFromExtracted() {
        let extracted = ExtractedTodo(title: "测试", detail: "详情", timeBucket: .evening)
        let item = TodoItemData(from: extracted)
        XCTAssertEqual(item.title, "测试")
        XCTAssertEqual(item.detail, "详情")
        XCTAssertEqual(item.timeBucket, .evening)
    }

    func testUITestLaunchOptionsDecodesPresetTodos() throws {
        let todo = TodoItemData(title: "Preset todo", hasDueTime: true)
        let data = try JSONEncoder().encode([todo])
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))

        let options = UITestLaunchOptions(arguments: ["--ui-testing", "--todos-data=\(json)"])

        XCTAssertNil(options.presetTodosDecodeError)
        XCTAssertEqual(options.presetTodos.map(\.title), ["Preset todo"])
        XCTAssertEqual(options.presetTodos.first?.hasDueTime, true)
    }

    func testUITestLaunchOptionsRecordsPresetTodoDecodeFailure() {
        let options = UITestLaunchOptions(arguments: ["--ui-testing", "--todos-data=not-json"])

        XCTAssertTrue(options.presetTodos.isEmpty)
        XCTAssertNotNil(options.presetTodosDecodeError)
    }

    func testUITestLaunchOptionsRequiresDataWhenPresetTodosRequested() {
        let options = UITestLaunchOptions(arguments: ["--ui-testing", "--preset-todos"])

        XCTAssertTrue(options.presetTodos.isEmpty)
        XCTAssertNotNil(options.presetTodosDecodeError)
    }

    func testExtractionResultDecoding() throws {
        let json = """
        {
            "todos": [{"id": "00000000-0000-0000-0000-000000000001", "title": "任务", "detail": "", "priority": "normal", "categoryHint": "work"}],
            "ignored": ""
        }
        """
        let data = json.data(using: .utf8)!
        let result = try JSONDecoder().decode(ExtractionResult.self, from: data)
        XCTAssertEqual(result.todos.count, 1)
        XCTAssertEqual(result.todos[0].title, "任务")
    }

    // MARK: - P2: 容错解码

    func testPriorityTolerant() {
        XCTAssertEqual(Priority.tolerant("high"), .high)
        XCTAssertEqual(Priority.tolerant("High"), .high)       // 大小写不敏感
        XCTAssertEqual(Priority.tolerant(" NORMAL "), .normal) // 去空格
        XCTAssertEqual(Priority.tolerant("urgent"), .normal)   // 未知回落
        XCTAssertEqual(Priority.tolerant(nil), .normal)        // 缺失回落
    }

    func testTodoCategoryTolerant() {
        XCTAssertEqual(TodoCategory.tolerant("work"), .work)
        XCTAssertEqual(TodoCategory.tolerant("WORK"), .work)   // 大小写不敏感
        XCTAssertEqual(TodoCategory.tolerant("travel"), .other) // 未知回落
        XCTAssertEqual(TodoCategory.tolerant(nil), .other)      // 缺失回落
    }

    /// AI 返回表外的 priority/category 值时，不应让整次解码失败，而是回落默认值。
    func testExtractedTodoDecodesUnknownEnumsToDefaults() throws {
        let json = """
        {
            "todos": [{"id": "00000000-0000-0000-0000-000000000003", "title": "任务", "detail": "", "priority": "urgent", "categoryHint": "travel"}],
            "ignored": ""
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(ExtractionResult.self, from: data)
        XCTAssertEqual(result.todos.count, 1)
        XCTAssertEqual(result.todos[0].priority, .normal)
        XCTAssertEqual(result.todos[0].categoryHint, .other)
    }

    /// reminder_offset_minutes 消毒:合法区间 1...1440 保留,0/负数/超界/缺失一律归 nil(准时)。
    /// 用生产 decoder(convertFromSnakeCase)保持解码路径与线上一致。
    func testExtractedTodoSanitizesReminderOffsetMinutes() throws {
        func decode(_ raw: String) throws -> Int? {
            let json = """
            {"todos":[{"id":"00000000-0000-0000-0000-000000000021","title":"开会","due_time":"15:00","reminder_offset_minutes":\(raw)}],"ignored":""}
            """
            let data = try XCTUnwrap(json.data(using: .utf8))
            return try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: data).todos[0].reminderOffsetMinutes
        }
        try XCTAssertEqual(decode("30"), 30)
        try XCTAssertEqual(decode("1440"), 1440)
        try XCTAssertNil(decode("0"))       // 0 = 准时,用 nil 表达
        try XCTAssertNil(decode("-5"))
        try XCTAssertNil(decode("2000"))    // 超 1 天上限

        // 字段缺失 → nil(AI 没说提前)
        let missing = """
        {"todos":[{"id":"00000000-0000-0000-0000-000000000022","title":"开会","due_time":"15:00"}],"ignored":""}
        """
        let result = try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: XCTUnwrap(missing.data(using: .utf8)))
        XCTAssertNil(result.todos[0].reminderOffsetMinutes)

        // memberwise init 同样过消毒
        XCTAssertEqual(ExtractedTodo(title: "开会", reminderOffsetMinutes: 30).reminderOffsetMinutes, 30)
        XCTAssertNil(ExtractedTodo(title: "开会", reminderOffsetMinutes: 0).reminderOffsetMinutes)
        XCTAssertNil(ExtractedTodo(title: "开会", reminderOffsetMinutes: 9999).reminderOffsetMinutes)
    }

    /// due_date_basis 解码回归:`init(from:)` 曾漏赋值该字段(Optional 存储属性被
    /// Swift 隐式置 nil),生产解码 100% 丢 basis → applyDueDateBasisFilter 的
    /// user_explicit 白名单分支在生产上永不可达,AI 日期在 confirm 落库时被清空。
    /// 用生产 decoder(convertFromSnakeCase)保持解码路径与线上一致。
    func testExtractedTodoDecodesDueDateBasis() throws {
        func decode(_ basisJSON: String) throws -> DueDateBasis? {
            let json = """
            {"todos":[{"id":"00000000-0000-0000-0000-000000000031","title":"取快递","due_date":"2026-10-11","due_date_basis":\(basisJSON)}],"ignored":""}
            """
            let data = try XCTUnwrap(json.data(using: .utf8))
            return try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: data).todos[0].dueDateBasis
        }
        try XCTAssertEqual(decode(#""user_explicit""#), .userExplicit)
        try XCTAssertEqual(decode(#""title_mention""#), .titleMention)
        try XCTAssertEqual(decode(#""inferred""#), .inferred)
        try XCTAssertNil(decode("null"), "显式 null → nil")
        // malformed(prompt 规则 10 警告的"模型本地化枚举")→ 吞成 nil 走保守路径,不炸整条解码
        try XCTAssertNil(decode(#""用户明确""#))

        // 字段缺失(旧 AI 响应)→ nil
        let missing = """
        {"todos":[{"id":"00000000-0000-0000-0000-000000000032","title":"取快递","due_date":"2026-10-11"}],"ignored":""}
        """
        let result = try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: XCTUnwrap(missing.data(using: .utf8)))
        XCTAssertNil(result.todos[0].dueDateBasis)
    }

    // MARK: - 默认提前提醒(全局默认回填)

    /// effectiveDefaultOffset:键缺失/0/负数/超界脏值一律降级为准时(nil)。
    func testEffectiveDefaultOffsetDegradesDirtyValuesToNil() throws {
        let suiteName = "test-default-reminder-offset-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 键缺失 → 准时
        XCTAssertNil(ReminderOffsetConfig.effectiveDefaultOffset(from: defaults))

        for raw in [0, -5, 1441, 9999] {
            defaults.set(raw, forKey: ReminderOffsetConfig.defaultOffsetDefaultsKey)
            XCTAssertNil(
                ReminderOffsetConfig.effectiveDefaultOffset(from: defaults),
                "raw=\(raw) 应降级为准时"
            )
        }

        defaults.set(30, forKey: ReminderOffsetConfig.defaultOffsetDefaultsKey)
        XCTAssertEqual(ReminderOffsetConfig.effectiveDefaultOffset(from: defaults), 30)

        defaults.set(1440, forKey: ReminderOffsetConfig.defaultOffsetDefaultsKey)
        XCTAssertEqual(ReminderOffsetConfig.effectiveDefaultOffset(from: defaults), 1440)
    }

    /// 回填语义:带钟点且无提前量 → 填默认;AI 显式结果/无钟点/无默认 → 原样。
    func testBackfilledDefaultReminderOffset() {
        let withTime = ExtractedTodo(title: "开会", dueTime: "15:00")
        XCTAssertEqual(withTime.backfilledDefaultReminderOffset(30).reminderOffsetMinutes, 30)

        // AI 显式解析出的提前量优先,不被全局默认覆盖
        let explicit = ExtractedTodo(title: "开会", dueTime: "15:00", reminderOffsetMinutes: 60)
        XCTAssertEqual(explicit.backfilledDefaultReminderOffset(30).reminderOffsetMinutes, 60)

        // 无钟点(模糊时段/无时间)不回填——无到点提醒可言
        let noTime = ExtractedTodo(title: "买菜", timeBucket: .evening)
        XCTAssertNil(noTime.backfilledDefaultReminderOffset(30).reminderOffsetMinutes)

        // 全局默认本身是准时(nil)时不回填
        XCTAssertNil(withTime.backfilledDefaultReminderOffset(nil).reminderOffsetMinutes)

        // 默认值过不了消毒(0/超界)同样不回填,脏值按"无默认"处理
        XCTAssertNil(withTime.backfilledDefaultReminderOffset(0).reminderOffsetMinutes)
        XCTAssertNil(withTime.backfilledDefaultReminderOffset(2000).reminderOffsetMinutes)
    }

    func testExtractedTodoDecodesExplicitTimeBucketAndIgnoresUnknownValue() throws {
        let validJSON = """
        {"todos":[{"id":"00000000-0000-0000-0000-000000000011","title":"去健身","time_bucket":"evening"}],"ignored":""}
        """
        let invalidJSON = """
        {"todos":[{"id":"00000000-0000-0000-0000-000000000012","title":"去健身","time_bucket":"night"}],"ignored":""}
        """

        // 生产 decoder(convertFromSnakeCase):曾因 CodingKeys 显式 snake raw 与
        // 策略不匹配,time_bucket 在线上恒解成 nil——此断言守护键名不再回退。
        let valid = try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: try XCTUnwrap(validJSON.data(using: .utf8)))
        let invalid = try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: try XCTUnwrap(invalidJSON.data(using: .utf8)))

        XCTAssertEqual(valid.todos.first?.timeBucket, .evening)
        XCTAssertNil(invalid.todos.first?.timeBucket)
    }

    func testExtractedTodoDiscardsFuzzyTimeBucketWhenClockTimeIsPresent() {
        let extracted = ExtractedTodo(
            title: "开会",
            dueTime: "15:00",
            timeBucket: .evening
        )

        XCTAssertEqual(extracted.dueTime, "15:00")
        XCTAssertNil(extracted.timeBucket)

        let item = TodoItemData(from: extracted)
        XCTAssertTrue(item.hasDueTime)
        XCTAssertNil(item.timeBucket)
    }

    /// 缺失 title 时从 detail 派生，而不是让整批 ExtractionResult 解码失败。
    func testExtractedTodoDerivesTitleFromDetailWhenMissing() throws {
        let json = """
        {
            "todos": [{"id": "00000000-0000-0000-0000-000000000007", "detail": "买牛奶和鸡蛋", "priority": "normal", "categoryHint": "life"}],
            "ignored": ""
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(ExtractionResult.self, from: data)
        XCTAssertEqual(result.todos.count, 1)
        XCTAssertEqual(result.todos[0].title, "买牛奶和鸡蛋", "缺 title 应从 detail 派生")
    }

    /// priority/categoryHint 缺失时回落默认值，不抛错。
    func testExtractedTodoDecodesMissingEnums() throws {
        let json = """
        {
            "todos": [{"id": "00000000-0000-0000-0000-000000000004", "title": "无枚举任务"}],
            "ignored": ""
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(ExtractionResult.self, from: data)
        XCTAssertEqual(result.todos[0].priority, .normal)
        XCTAssertEqual(result.todos[0].categoryHint, .other)
    }

    // MARK: - P5: 统一序列化

    func testResponseDecoderConvertsSnakeCase() throws {
        let json = """
        {"todos":[{"id":"00000000-0000-0000-0000-000000000006","title":"复盘","due_hint":"明天","priority":"normal","category_hint":"work"}],"ignored":""}
        """
        let result = try JSONCoding.makeResponseDecoder().decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))
        XCTAssertEqual(result.todos[0].dueHint, "明天")
        XCTAssertEqual(result.todos[0].categoryHint, .work)
    }

    func testRequestEncoderUsesMillisecondsEpochDateAndCamelCaseKeys() throws {
        struct Box: Codable { let createdAt: Date }
        let data = try JSONCoding.makeRequestEncoder().encode(Box(createdAt: Date(timeIntervalSince1970: 1.5)))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\"createdAt\""), "请求编码应保持 camelCase key，不转 snake_case")
        XCTAssertTrue(text.contains("1500"), "日期应编码为 epoch 毫秒")
    }

    /// 异常超长标题应被截断到合理上限。
    func testExtractedTodoTruncatesLongTitle() throws {
        let longTitle = String(repeating: "字", count: 500)
        let json = """
        {
            "todos": [{"id": "00000000-0000-0000-0000-000000000005", "title": "\(longTitle)", "priority": "normal", "categoryHint": "work"}],
            "ignored": ""
        }
        """
        let data = try XCTUnwrap(json.data(using: .utf8))
        let result = try JSONDecoder().decode(ExtractionResult.self, from: data)
        XCTAssertLessThanOrEqual(result.todos[0].title.count, 200)
    }

    func testExtractionResultDecodesRecurrenceRule() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000001",
                "title": "每周复盘",
                "detail": "每周五复盘",
                "due_hint": "每周五",
                "recurrence_rule": {
                    "frequency": "weekly",
                    "weekdays": [6],
                    "day_of_month": null,
                    "end_date": null
                },
                "priority": "normal",
                "category_hint": "work"
            }],
            "ignored": ""
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertEqual(result.todos[0].recurrenceRule, RecurrenceRule(frequency: .weekly, weekdays: [6]))
    }

    func testExtractionResultHonorsExplicitNullRecurrenceRule() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000002",
                "title": "review",
                "detail": "every Friday review",
                "due_hint": "every Friday",
                "recurrence_rule": null,
                "priority": "normal",
                "category_hint": "work"
            }],
            "ignored": ""
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertNil(result.todos[0].recurrenceRule)
    }

    func testExtractionResultInfersRecurrenceOnlyWhenFieldIsMissing() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000003",
                "title": "review",
                "detail": "every Friday review",
                "due_hint": "every Friday",
                "priority": "normal",
                "category_hint": "work"
            }],
            "ignored": ""
        }
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertEqual(result.todos[0].recurrenceRule, RecurrenceRule(frequency: .weekly, weekdays: [6]))
    }

    func testVoiceTodoErrorEquality() {
        XCTAssertEqual(VoiceTodoError.networkUnavailable, .networkUnavailable)
        XCTAssertEqual(VoiceTodoError.apiTimeout, .apiTimeout)
    }

    func testRecurrenceRuleResolverParsesChineseAndEnglishRules() throws {
        XCTAssertEqual(
            ExtractedTodo(title: "喝水", detail: "每天喝水").recurrenceRule,
            RecurrenceRule(frequency: .daily)
        )
        XCTAssertEqual(
            ExtractedTodo(title: "开会", detail: "每周一开会").recurrenceRule,
            RecurrenceRule(frequency: .weekly, weekdays: [2])
        )
        XCTAssertEqual(
            ExtractedTodo(title: "review", detail: "every Friday review").recurrenceRule,
            RecurrenceRule(frequency: .weekly, weekdays: [6])
        )
        XCTAssertEqual(
            ExtractedTodo(title: "交房租", detail: "每月1号交房租").recurrenceRule,
            RecurrenceRule(frequency: .monthly, dayOfMonth: 1)
        )
    }

    /// displayText 三档:interval=1 / interval>1+有 weekdays / interval>1+无 weekdays。
    /// 不直接断言本地化文本(随系统语言变),改测行为差异:三档输出互不相同,
    /// 且空 weekdays 档不产生尾空格(回归旧 bug:旧 weekly case 拼接"每周 "+空串)。
    func testRecurrenceRuleDisplayTextHasThreeWeeklyBranches() {
        let weeklyMon = RecurrenceRule(frequency: .weekly, weekdays: [2])
        let biweeklyMon = RecurrenceRule(frequency: .weekly, interval: 2, weekdays: [2])
        let biweeklyNoDay = RecurrenceRule(frequency: .weekly, interval: 2, weekdays: [])

        let textWeekly = weeklyMon.displayText
        let textBiweekly = biweeklyMon.displayText
        let textBiweeklyNoDay = biweeklyNoDay.displayText

        XCTAssertNotEqual(textWeekly, textBiweekly, "interval=1 与 interval>1 应走不同分支")
        XCTAssertNotEqual(textBiweekly, textBiweeklyNoDay, "interval>1 时 weekdays 有无应走不同分支")
        XCTAssertEqual(
            textBiweeklyNoDay,
            textBiweeklyNoDay.trimmingCharacters(in: .whitespaces),
            "interval>1 + 空 weekdays 不应产生尾空格"
        )
    }

    func testRecurrenceRuleResolverParsesBoundedDailyDuration() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10)))

        let rule = RecurrenceRuleResolver.resolve(
            dueHint: "未来的 7 天",
            title: "小单元测试",
            detail: "未来的 7 天，每天都要做一个小单元测试",
            referenceDate: reference,
            calendar: calendar
        )

        XCTAssertEqual(rule?.frequency, .daily)
        XCTAssertEqual(rule?.endDate, expectedEnd)
    }

    func testExtractionResultDecodesDateStringEndDate() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000004",
                "title": "小单元测试",
                "detail": "未来的 7 天，每天都要做一个小单元测试",
                "due_hint": "未来的 7 天",
                "recurrence_rule": {
                    "frequency": "daily",
                    "weekdays": [],
                    "day_of_month": null,
                    "end_date": "2026-05-10"
                },
                "priority": "normal",
                "category_hint": "study"
            }],
            "ignored": ""
        }
        """
        let calendar = Calendar(identifier: .gregorian)
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10)))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertEqual(result.todos[0].recurrenceRule?.frequency, .daily)
        XCTAssertEqual(result.todos[0].recurrenceRule?.endDate, expectedEnd)
    }

    func testExtractionResultInfersEndDateWhenDailyRuleHasNullEndDate() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000005",
                "title": "小单元测试",
                "detail": "未来的 7 天，每天都要做一个小单元测试",
                "due_hint": "未来的 7 天",
                "recurrence_rule": {
                    "frequency": "daily",
                    "weekdays": [],
                    "day_of_month": null,
                    "end_date": null
                },
                "priority": "normal",
                "category_hint": "study"
            }],
            "ignored": ""
        }
        """
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10)))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.userInfo[.recurrenceReferenceDate] = reference
        decoder.userInfo[.recurrenceCalendar] = calendar

        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertEqual(result.todos[0].recurrenceRule?.frequency, .daily)
        XCTAssertEqual(result.todos[0].recurrenceRule?.endDate, expectedEnd)
    }

    func testExtractionResultInfersBoundedDailyWhenRecurrenceRuleIsMissing() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000006",
                "title": "小单元测试",
                "detail": "未来的 7 天，每天都要做一个小单元测试",
                "due_hint": "未来的 7 天",
                "priority": "normal",
                "category_hint": "study"
            }],
            "ignored": ""
        }
        """
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 10)))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.userInfo[.recurrenceReferenceDate] = reference
        decoder.userInfo[.recurrenceCalendar] = calendar

        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertEqual(result.todos[0].recurrenceRule?.frequency, .daily)
        XCTAssertEqual(result.todos[0].recurrenceRule?.endDate, expectedEnd)
    }

    func testExtractionResultResolvesStructuredRecurrenceEnd() throws {
        let json = """
        {
            "todos": [{
                "id": "00000000-0000-0000-0000-000000000009",
                "title": "接小孩",
                "detail": "未来7天每天下午5点去幼儿园接小孩",
                "due_hint": "每天下午5点",
                "due_time": "17:00",
                "recurrence_rule": { "frequency": "daily", "weekdays": [], "day_of_month": null, "end_date": null },
                "recurrence_end": { "kind": "after_count", "count": 7, "unit": "day" },
                "priority": "normal",
                "category_hint": "life"
            }],
            "ignored": ""
        }
        """
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 6)))
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 7, day: 12)))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.userInfo[.recurrenceReferenceDate] = reference
        decoder.userInfo[.recurrenceCalendar] = calendar

        let result = try decoder.decode(ExtractionResult.self, from: try XCTUnwrap(json.data(using: .utf8)))

        XCTAssertEqual(result.todos[0].recurrenceRule?.frequency, .daily)
        XCTAssertEqual(result.todos[0].recurrenceRule?.endDate, expectedEnd)
        XCTAssertEqual(result.todos[0].dueTime, "17:00")
    }

    /// 「接下来 5 天」从今天算起共 5 天(5/4–5/8)。曾被当成 5 天后开始,起止都晚 5 天。
    /// AI 给没给 recurrence_end 都一样(没给时从原文里读「5 days」)。
    func testExtractionResultCountsEnglishDayCountFromToday() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))
        let expectedEnd = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 8)))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.userInfo[.recurrenceReferenceDate] = reference
        decoder.userInfo[.recurrenceCalendar] = calendar

        for recurrenceEnd in [#"{ "kind": "after_count", "count": 5, "unit": "day" }"#, "null"] {
            // 字段照抄 AIProxy/eval/dataset.json 的 en-022
            let json = """
            {
                "todos": [{
                    "title": "Take the antibiotics",
                    "detail": "Take the antibiotics three times a day for the next 5 days",
                    "due_date": null,
                    "due_hint": "three times a day for the next 5 days",
                    "recurrence_rule": { "frequency": "daily", "interval": 1, "weekdays": [], "day_of_month": null, "end_date": null },
                    "recurrence_end": \(recurrenceEnd),
                    "priority": "normal",
                    "category_hint": "health"
                }],
                "ignored": ""
            }
            """
            let result = try decoder.decode(ExtractionResult.self, from: Data(json.utf8))
            XCTAssertEqual(result.todos[0].recurrenceRule?.endDate, expectedEnd, "recurrence_end: \(recurrenceEnd)")
        }
    }

    func testDueDateResolverParsesEnglishRelativeDays() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))

        let tomorrow = TodoDueDateResolver.resolve(
            dueHint: "tomorrow",
            referenceDate: reference,
            calendar: calendar
        )
        XCTAssertTrue(calendar.isDate(
            try XCTUnwrap(tomorrow),
            inSameDayAs: try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 5)))
        ))

        let dayAfterTomorrow = TodoDueDateResolver.resolve(
            dueHint: "day after tomorrow",
            referenceDate: reference,
            calendar: calendar
        )
        XCTAssertTrue(calendar.isDate(
            try XCTUnwrap(dayAfterTomorrow),
            inSameDayAs: try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 6)))
        ))
    }

    func testDueDateResolverParsesEnglishWeekdays() throws {
        let calendar = Calendar(identifier: .gregorian)
        let reference = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 4)))

        let thisFriday = TodoDueDateResolver.resolve(
            dueHint: "by Friday",
            referenceDate: reference,
            calendar: calendar
        )
        XCTAssertTrue(calendar.isDate(
            try XCTUnwrap(thisFriday),
            inSameDayAs: try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 8)))
        ))

        let nextFriday = TodoDueDateResolver.resolve(
            dueHint: "by next Friday",
            referenceDate: reference,
            calendar: calendar
        )
        XCTAssertTrue(calendar.isDate(
            try XCTUnwrap(nextFriday),
            inSameDayAs: try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 15)))
        ))
    }

    /// bug2:下周X 的产品口径 = 严格晚于今天的下一个周日 + 偏移(周日起始,
    /// 与 prompt 规则 4 / PR#6 / ExtractDateAuditor 同源)。旧 dateInWeek 是
    /// ISO 周一起始,周日锚/周日目标时差一整周——以下用例钉住修复。
    func testDueDateResolverNextWeekdayUsesSundayStartConvention() throws {
        let calendar = Calendar(identifier: .gregorian)
        func resolve(_ hint: String, on reference: Date) throws -> Date {
            try XCTUnwrap(TodoDueDateResolver.resolve(dueHint: hint, referenceDate: reference, calendar: calendar))
        }
        func day(_ y: Int, _ m: Int, _ d: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: y, month: m, day: d)))
        }

        // 锚 = 周日(2026-11-01):旧算法从"明天周一"起算,"下周三"错算 +3;
        // 产品口径下一个周日是 +7,"下周三"= +10 → 11-11。
        let sunday = try day(2026, 11, 1)
        XCTAssertTrue(calendar.isDate(try resolve("下周三交房租", on: sunday), inSameDayAs: try day(2026, 11, 11)))
        XCTAssertTrue(calendar.isDate(try resolve("next Wednesday", on: sunday), inSameDayAs: try day(2026, 11, 11)))

        // 锚 = 周三(2026-11-04):目标"下周日"= 严格未来的第一个周日(本周日,+4,
        // prompt:"next Sunday … NEVER 7 days further");旧算法错算 +11(落 11-15)。
        // 与评测集 zh-025「下周日给妈妈打电话」golden(锚周三 → +4)同款。
        let wednesday = try day(2026, 11, 4)
        XCTAssertTrue(calendar.isDate(try resolve("下周日给妈妈打电话", on: wednesday), inSameDayAs: try day(2026, 11, 8)))
        XCTAssertTrue(calendar.isDate(try resolve("next Sunday", on: wednesday), inSameDayAs: try day(2026, 11, 8)))

        // 锚 = 周六(2026-11-07):下一个周日 = 明天(+1),"下周三"= +4(新旧口径
        // 同答案,守恒用例,防止修复把非边界场景改偏)。
        let saturday = try day(2026, 11, 7)
        XCTAssertTrue(calendar.isDate(try resolve("下周三交房租", on: saturday), inSameDayAs: try day(2026, 11, 11)))

        // 锚 = 周日,目标也是周日:"下周日"= 严格未来的第一个周日(即"下周"的
        // 第一天,+7)→ 11-08。此场景旧算法恰好同答案,留作边界钉子。
        XCTAssertTrue(calendar.isDate(try resolve("下周日", on: sunday), inSameDayAs: try day(2026, 11, 8)))
    }
}
