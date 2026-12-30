import XCTest
@testable import VoiceTodo

/// TodoItem.from 的 due_date_basis 白名单 + rawTranscript 兜底过滤测试。
///
/// 8 个用例 = 4 basis 分支 × rawTranscript 非空/nil。
/// 验证方案 2(AI basis 白名单) + 方案 3(transcript 兜底) 的组合矩阵。
final class TodoItemFromBasisFilterTests: XCTestCase {

    // MARK: - .userExplicit 分支

    /// basis=userExplicit + transcript 有 cue → 保留 AI 给的 dueDate(双重确认)。
    func testUserExplicitWithCueKeepsAIDueDate() throws {
        let aiDueDate = try makeDate(year: 2026, month: 7, day: 20)
        let extracted = ExtractedTodo(
            title: "交房租",
            detail: "明天交房租",
            dueDate: aiDueDate,
            dueHint: "明天",
            dueDateBasis: .userExplicit
        )
        let item = TodoItem.from(extracted, rawTranscript: "明天交房租")
        XCTAssertEqual(item.dueDate, aiDueDate)
    }

    /// basis=userExplicit + transcript 无 cue → 清空(AI 错标,方案 3 兜底拦截)。
    /// 关键场景:AI 误把 "prepare for Sunday" 标 user_explicit,客户端兜底清掉。
    func testUserExplicitWithoutCueClearsDueDate() throws {
        let aiDueDate = try makeDate(year: 2026, month: 7, day: 20)
        let extracted = ExtractedTodo(
            title: "Prepare for Sunday",
            detail: "Prepare for Sunday",
            dueDate: aiDueDate,
            dueHint: "for Sunday",
            dueDateBasis: .userExplicit
        )
        let item = TodoItem.from(extracted, rawTranscript: "prepare for Sunday")
        XCTAssertNil(item.dueDate)
        // dueHint 应保留,供 ConfirmSheet 用户参考
        XCTAssertEqual(item.dueHint, "for Sunday")
    }

    /// basis=userExplicit + transcript == nil → 保留(没法校验,信 AI)。
    /// 对应 TodoStore.swift:58/95 单条/批量 add 路径(不传 rawTranscript)。
    func testUserExplicitWithNilTranscriptKeepsAIDueDate() throws {
        let aiDueDate = try makeDate(year: 2026, month: 7, day: 20)
        let extracted = ExtractedTodo(
            title: "交房租",
            detail: "明天交房租",
            dueDate: aiDueDate,
            dueHint: "明天",
            dueDateBasis: .userExplicit
        )
        let item = TodoItem.from(extracted, rawTranscript: nil)
        XCTAssertEqual(item.dueDate, aiDueDate)
    }

    // MARK: - 非 userExplicit 分支(.titleMention / .inferred / nil)

    /// basis=titleMention + transcript 有 cue → 用 TodoDueDateResolver 扫 transcript 兜底算日期。
    func testTitleMentionWithCueFallsBackToTranscriptResolution() throws {
        let aiGivenDate = try makeDate(year: 2026, month: 7, day: 20)
        let extracted = ExtractedTodo(
            title: "交房租",
            detail: "明天交房租",
            dueDate: aiGivenDate,
            dueHint: "明天",
            dueDateBasis: .titleMention
        )
        let item = TodoItem.from(extracted, rawTranscript: "明天交房租")
        // 兜底算出的日期应该是 "明天" = 今天 + 1 天(不是 AI 给的硬编码 2026-07-20)
        let calendar = Calendar.current
        let expectedTomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))!
        XCTAssertEqual(calendar.startOfDay(for: item.dueDate!), calendar.startOfDay(for: expectedTomorrow))
    }

    /// basis=titleMention + transcript 无 cue → 清空。
    func testTitleMentionWithoutCueClearsDueDate() throws {
        let aiDueDate = try makeDate(year: 2026, month: 7, day: 20)
        let extracted = ExtractedTodo(
            title: "Prepare for Sunday",
            detail: "Prepare for Sunday",
            dueDate: aiDueDate,
            dueHint: "for Sunday",
            dueDateBasis: .titleMention
        )
        let item = TodoItem.from(extracted, rawTranscript: "prepare for Sunday")
        XCTAssertNil(item.dueDate)
    }

    /// basis=titleMention + transcript == nil → 清空(保守)。
    func testTitleMentionWithNilTranscriptClearsDueDate() throws {
        let aiDueDate = try makeDate(year: 2026, month: 7, day: 20)
        let extracted = ExtractedTodo(
            title: "Prepare for Sunday",
            dueDate: aiDueDate,
            dueDateBasis: .titleMention
        )
        let item = TodoItem.from(extracted, rawTranscript: nil)
        XCTAssertNil(item.dueDate)
    }

    /// basis=nil(旧 AI 响应兼容) + transcript 有 cue → 兜底算日期。
    /// 关键向后兼容场景:旧 AI 不返回 basis 字段,但有 dueDate + transcript 有时间词。
    func testNilBasisWithCueFallsBackToTranscriptResolution() throws {
        let extracted = ExtractedTodo(
            title: "交房租",
            detail: "明天交房租",
            dueDate: try makeDate(year: 2026, month: 7, day: 20),
            dueHint: "明天",
            dueDateBasis: nil
        )
        let item = TodoItem.from(extracted, rawTranscript: "明天交房租")
        XCTAssertNotNil(item.dueDate)
        let calendar = Calendar.current
        let expectedTomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))!
        XCTAssertEqual(calendar.startOfDay(for: item.dueDate!), calendar.startOfDay(for: expectedTomorrow))
    }

    /// basis=nil + transcript 无 cue → 清空。
    func testNilBasisWithoutCueClearsDueDate() throws {
        let extracted = ExtractedTodo(
            title: "Prepare for Sunday",
            detail: "Prepare for Sunday",
            dueDate: try makeDate(year: 2026, month: 7, day: 20),
            dueDateBasis: nil
        )
        let item = TodoItem.from(extracted, rawTranscript: "prepare for Sunday")
        XCTAssertNil(item.dueDate)
    }

    // MARK: - 边界

    /// dueDate 已经是 nil → 无需过滤(短路返回)。
    func testNilDueDateSkipsFilter() {
        let extracted = ExtractedTodo(
            title: "买菜",
            detail: "",
            dueDate: nil,
            dueDateBasis: nil
        )
        let item = TodoItem.from(extracted, rawTranscript: "买菜")
        XCTAssertNil(item.dueDate)
    }

    // MARK: - ExtractionOutcome stamping

    /// TodoItem.from 工厂显式标 `.parsed`:AI 正常提取出的条目不进「没能识别」组。
    /// 与 `TodoItem.rawTranscript(_:)` 的 `.rawFallback` 形成对照。
    func testFromExtractedStampsParsedOutcome() {
        let extracted = ExtractedTodo(title: "交房租", detail: "明天交房租", dueHint: "明天")
        let item = TodoItem.from(extracted, rawTranscript: "明天交房租")
        XCTAssertEqual(item.extractionOutcome, .parsed)
    }

    // MARK: - dueDateUserEdited(确认页手动编辑保护)

    /// 头号坑回归:确认页 addBatch 不传 rawTranscript,basis=nil 时原本会被清空。
    /// 用户手动选了日期(dueDateUserEdited=true)后,过滤器必须放行。
    func testUserEditedRetainsManualDueDateWhenBasisNilAndNoTranscript() throws {
        let manualDate = try makeDate(year: 2026, month: 8, day: 1)
        var extracted = ExtractedTodo(
            title: "买牛奶",
            dueDate: manualDate,
            dueDateBasis: nil
        )
        extracted.dueDateUserEdited = true
        let item = TodoItem.from(extracted, rawTranscript: nil)
        XCTAssertEqual(item.dueDate, manualDate)
    }

    /// basis=inferred + transcript 有 cue:正常会兜底重算成"明天",
    /// 但用户手选优先于兜底重算(决策点 3)。
    func testUserEditedOverridesInferredBasisTranscriptFallback() throws {
        let manualDate = try makeDate(year: 2026, month: 8, day: 1)
        var extracted = ExtractedTodo(
            title: "买牛奶",
            detail: "明天买牛奶",
            dueDate: manualDate,
            dueHint: "明天",
            dueDateBasis: .inferred
        )
        extracted.dueDateUserEdited = true
        let item = TodoItem.from(extracted, rawTranscript: "明天买牛奶")
        XCTAssertEqual(item.dueDate, manualDate)
    }

    /// basis=titleMention + transcript 无 cue:正常会清空,userEdited 保留。
    func testUserEditedRetainsManualDueDateWhenBasisTitleMentionWithoutCue() throws {
        let manualDate = try makeDate(year: 2026, month: 8, day: 1)
        var extracted = ExtractedTodo(
            title: "Prepare for Sunday",
            dueDate: manualDate,
            dueDateBasis: .titleMention
        )
        extracted.dueDateUserEdited = true
        let item = TodoItem.from(extracted, rawTranscript: "prepare for Sunday")
        XCTAssertEqual(item.dueDate, manualDate)
    }

    /// basis=userExplicit + transcript 无 cue:正常会清空(AI 错标兜底),userEdited 保留。
    func testUserEditedRetainsManualDueDateWhenBasisUserExplicitWithoutCue() throws {
        let manualDate = try makeDate(year: 2026, month: 8, day: 1)
        var extracted = ExtractedTodo(
            title: "Prepare for Sunday",
            detail: "Prepare for Sunday",
            dueDate: manualDate,
            dueHint: "for Sunday",
            dueDateBasis: .userExplicit
        )
        extracted.dueDateUserEdited = true
        let item = TodoItem.from(extracted, rawTranscript: "prepare for Sunday")
        XCTAssertEqual(item.dueDate, manualDate)
    }

    /// 回归保护:dueDateUserEdited 默认 false。现有 8 组测试在此基础上验证原过滤行为不变。
    func testDueDateUserEditedDefaultsToFalse() {
        let extracted = ExtractedTodo(title: "x")
        XCTAssertFalse(extracted.dueDateUserEdited)
    }

    /// 本地字段不参与编码:JSON 序列化后不应出现(与 localeIdentifier 同待遇)。
    func testDueDateUserEditedNotEncoded() throws {
        var extracted = ExtractedTodo(title: "x")
        extracted.dueDateUserEdited = true
        let data = try JSONEncoder().encode(extracted)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(json.contains("dueDateUserEdited"))
    }

    // MARK: - Helpers

    private func makeDate(year: Int, month: Int, day: Int) throws -> Date {
        let calendar = Calendar(identifier: .gregorian)
        return try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day)))
    }

    // MARK: - 日语 user_explicit 保留(任务书 docs/eval-ja-batch2-holidays-task.md §2.2)

    /// 日语「明日の午後3時に会議」+ basis user_explicit → AI 给的日期必须保留。
    /// 这是线上 bug 的核心场景:hasExplicitTimeCue 词表此前零日语覆盖,
    /// 在线确认路径传了原话,日语用户明确说的日期整体被清空。
    func testJapaneseUserExplicitKeepsAIDueDate() throws {
        let aiDueDate = try makeDate(year: 2026, month: 12, day: 28)
        let extracted = ExtractedTodo(
            title: "会議",
            detail: "明日の午後3時に会議",
            dueDate: aiDueDate,
            dueHint: "明日の午後3時",
            dueTime: "15:00",
            dueDateBasis: .userExplicit
        )
        let item = TodoItem.from(extracted, rawTranscript: "明日の午後3時に会議")
        // 比较 startOfDay:dueTime "15:00" 会经 TodoDueTimeResolver.combine 叠加钟点,
        // 精确时刻断言会因时区/钟点组合漂移;这里只验「日期没被清空/没被改日」。
        let calendar = Calendar(identifier: .gregorian)
        XCTAssertEqual(calendar.startOfDay(for: item.dueDate!), calendar.startOfDay(for: aiDueDate), "日语 user_explicit 的日期不得被清空")
        XCTAssertEqual(item.hasDueTime, true)
    }

    /// 日语目标语义(曜日 + 「の準備」)仍按 title_mention 口径拦截:
    /// ja-006「日曜日のパーティーの準備をする」被 AI 错标 user_explicit 时,清空。
    func testJapaneseTargetSemanticsStillClearsWhenMislabeled() throws {
        let extracted = ExtractedTodo(
            title: "日曜日のパーティーの準備をする",
            detail: "日曜日のパーティーの準備をする",
            dueDate: try makeDate(year: 2026, month: 12, day: 27),
            dueHint: "日曜日",
            dueDateBasis: .userExplicit
        )
        let item = TodoItem.from(extracted, rawTranscript: "日曜日のパーティーの準備をする")
        XCTAssertNil(item.dueDate, "目标语义的曜日不是时间状语,错标 user_explicit 仍要拦")
        XCTAssertEqual(item.dueHint, "日曜日", "dueHint 保留供确认页参考")
    }

    // MARK: - 几月几号 / 几号 / 下个月(词表此前不认,日期被清空)

    /// 用户说了具体日期,存下来必须是那天。修复前日期被清空:带钟点的落到**今天**
    /// 同一钟点,不带钟点的变成没有日期。
    func testCalendarDateUserExplicitKeepsAIDueDate() throws {
        let aiDueDate = try makeDate(year: 2030, month: 3, day: 15)
        let calendar = Calendar(identifier: .gregorian)
        let cases: [(transcript: String, hint: String, time: String?)] = [
            ("Dentist appointment on March 15 at 3pm", "on March 15 at 3pm", "15:00"),
            ("Flight to Boston on the 15th at 9am", "on the 15th at 9am", "09:00"),
            ("Pay the invoice by March 15", "by March 15", nil),
            ("Renew my passport next month", "next month", nil),
            ("3月15号下午三点看牙", "3月15号下午三点", "15:00"),
            ("15号之前交报告", "15号之前", nil),
            ("下个月15号体检", "下个月15号", nil),
            ("15日までに家賃を払う", "15日までに", nil),
        ]
        for (transcript, hint, time) in cases {
            let extracted = ExtractedTodo(
                title: transcript,
                detail: transcript,
                dueDate: aiDueDate,
                dueHint: hint,
                dueTime: time,
                dueDateBasis: .userExplicit
            )
            let item = TodoItem.from(extracted, rawTranscript: transcript)
            let saved = try XCTUnwrap(item.dueDate, transcript)
            XCTAssertEqual(calendar.startOfDay(for: saved), aiDueDate, "日期不得被改掉:\(transcript)")
            XCTAssertEqual(item.hasDueTime, time != nil, transcript)
        }
    }

    /// 认得更多日期后,原来的拦截不能松:日期是「准备」的对象、AI 却标了 user_explicit,仍要清空。
    func testCalendarDateAsPreparationTargetStillClears() throws {
        for transcript in ["Get ready for the trip on the 20th", "为3月20号的考试做准备", "20日の会議の準備をする"] {
            let extracted = ExtractedTodo(
                title: transcript,
                detail: transcript,
                dueDate: try makeDate(year: 2030, month: 3, day: 20),
                dueDateBasis: .userExplicit
            )
            let item = TodoItem.from(extracted, rawTranscript: transcript)
            XCTAssertNil(item.dueDate, transcript)
        }
    }

    /// 没说日期的防晒霜不能存成周日(sun 被当成 Sunday)。
    func testSunCreamIsNotSavedAsSunday() throws {
        for basis in [DueDateBasis.titleMention, nil] {
            let extracted = ExtractedTodo(title: "Buy sun cream", detail: "Buy sun cream", dueDateBasis: basis)
            XCTAssertNil(TodoItem.from(extracted, rawTranscript: "Buy sun cream").dueDate)
        }
        // AI 误给了日期、又没说是用户明说的:清空,不能换成周日
        let guessed = ExtractedTodo(
            title: "Buy sun cream",
            detail: "Buy sun cream",
            dueDate: try makeDate(year: 2030, month: 3, day: 15),
            dueDateBasis: .inferred
        )
        XCTAssertNil(TodoItem.from(guessed, rawTranscript: "Buy sun cream").dueDate)
    }

    // MARK: - 每天重复、共 N 天:从今天开始

    /// 这类任务 AI 不给 due_date(时间已经由重复规则表达)。起始日留空 = 从创建那天算;
    /// 曾把「5 days」当成 5 天后存进去,今天的清单里看不到。
    func testDailyForNDaysStartsToday() throws {
        let calendar = Calendar.current
        let today = DayClock.startOfUserDay(for: Date(), calendar: calendar)
        func saved(_ transcript: String, time: String? = nil) -> TodoItem {
            TodoItem.from(
                ExtractedTodo(
                    title: transcript, detail: transcript, dueHint: transcript, dueTime: time,
                    recurrenceRule: RecurrenceRule(frequency: .daily)
                ),
                rawTranscript: transcript
            )
        }

        for transcript in [
            "Take the antibiotics three times a day for the next 5 days", "Run every day for 10 days",
            "Water the plants every 3 days", "未来5天每天吃消炎药",
        ] {
            XCTAssertNil(saved(transcript).dueDate, transcript)
        }
        // 带钟点:落在今天的这个钟点
        let timed = try XCTUnwrap(saved("Take the pills every day at 8pm for the next 5 days", time: "20:00").dueDate)
        XCTAssertTrue(calendar.isDateInToday(timed))
        // 真说了几天后开始的,照旧往后排
        let later = try XCTUnwrap(saved("Start running every day in 3 days").dueDate)
        XCTAssertEqual(calendar.dateComponents([.day], from: today, to: later).day, 3)
    }

    // MARK: - 中英日以外的原话(词表读不懂,保留 AI 给的日期)

    /// 时间词表只有中/英/日。原话是别的语言时扫不到线索,不代表用户没说日期,
    /// AI 标 user_explicit 的日期必须保留。修复前日期被清空、钟点还在,
    /// combine 会把任务落到**今天** 15:00,而确认页显示的是 AI 给的那天。
    func testOtherLanguageUserExplicitKeepsAIDueDate() throws {
        let aiDueDate = try makeDate(year: 2030, month: 3, day: 15)
        let calendar = Calendar(identifier: .gregorian)
        let cases: [(transcript: String, hint: String)] = [
            ("Mañana a las tres de la tarde tengo reunión con el equipo", "Mañana a las tres de la tarde"), // 西
            ("Reunião com a equipe amanhã às três da tarde", "amanhã às três da tarde"),                   // 葡
            ("Rendez-vous chez le dentiste demain à quinze heures", "demain à quinze heures"),             // 法
            ("Morgen um 15 Uhr habe ich eine Besprechung mit dem Team", "Morgen um 15 Uhr"),               // 德
            ("Domani alle tre del pomeriggio riunione con la squadra", "Domani alle tre del pomeriggio"),  // 意
            ("내일 오후 세 시에 팀 회의가 있어요", "내일 오후 세 시"),                                           // 韩
            ("غدا الساعة الثالثة عصرا اجتماع مع الفريق", "غدا الساعة الثالثة عصرا"),                         // 阿
            ("Завтра в три часа дня встреча с командой", "Завтра в три часа дня"),                         // 俄
        ]
        for (transcript, hint) in cases {
            let extracted = ExtractedTodo(
                title: transcript,
                detail: transcript,
                dueDate: aiDueDate,
                dueHint: hint,
                dueTime: "15:00",
                dueDateBasis: .userExplicit
            )
            let item = TodoItem.from(extracted, rawTranscript: transcript)
            let saved = try XCTUnwrap(item.dueDate, transcript)
            XCTAssertEqual(calendar.startOfDay(for: saved), aiDueDate, "日期不得被改掉:\(transcript)")
            XCTAssertTrue(item.hasDueTime, transcript)
        }
    }

    /// 没有钟点时同样保留(修复前会变成无日期,掉进「稍后」)。
    func testOtherLanguageUserExplicitWithoutTimeKeepsAIDueDate() throws {
        let aiDueDate = try makeDate(year: 2030, month: 3, day: 15)
        let extracted = ExtractedTodo(
            title: "Pagar el alquiler",
            detail: "Tengo que pagar el alquiler antes del viernes",
            dueDate: aiDueDate,
            dueHint: "antes del viernes",
            dueDateBasis: .userExplicit
        )
        let item = TodoItem.from(extracted, rawTranscript: "Tengo que pagar el alquiler antes del viernes")
        XCTAssertEqual(item.dueDate, aiDueDate)
    }

    /// 只放行 user_explicit:AI 自己都说日期不是用户明说的,别的语言也照旧清空。
    func testOtherLanguageNonExplicitBasisStillClears() throws {
        for basis in [DueDateBasis.titleMention, .inferred, nil] {
            let extracted = ExtractedTodo(
                title: "Preparar la fiesta del domingo",
                detail: "Quiero preparar la comida para la fiesta del domingo",
                dueDate: try makeDate(year: 2030, month: 3, day: 15),
                dueHint: "domingo",
                dueDateBasis: basis
            )
            let item = TodoItem.from(extracted, rawTranscript: "Quiero preparar la comida para la fiesta del domingo")
            XCTAssertNil(item.dueDate, "basis=\(String(describing: basis))")
        }
    }

    /// 放行不能漏到中英日:原话没有任何时间词、AI 却标了 user_explicit,仍要清空。
    func testCueLanguagesWithoutCueStillClear() throws {
        for transcript in ["Buy groceries and clean the kitchen", "帮我记一下买菜和拿快递", "洗濯物を取り込んで掃除をする"] {
            let extracted = ExtractedTodo(
                title: transcript,
                detail: transcript,
                dueDate: try makeDate(year: 2030, month: 3, day: 15),
                dueDateBasis: .userExplicit
            )
            let item = TodoItem.from(extracted, rawTranscript: transcript)
            XCTAssertNil(item.dueDate, "没说日期的不该留下日期:\(transcript)")
        }
    }
}
