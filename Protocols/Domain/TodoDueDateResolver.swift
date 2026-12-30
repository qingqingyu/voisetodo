import Foundation
import NaturalLanguage

/// 待办日期解析工具：把 AI 返回的自然语言时间提示转换成自然日
enum TodoDueDateResolver {
    static func resolve(
        dueHint: String?,
        title: String = "",
        detail: String = "",
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        let text = [dueHint, title, detail]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !text.isEmpty else { return nil }

        let today = DayClock.startOfUserDay(for: referenceDate, calendar: calendar)
        let lowercasedText = text.lowercased()

        if text.contains("今天") || text.contains("今晚") ||
            lowercasedText.containsEnglishPhrase("today") ||
            lowercasedText.containsEnglishPhrase("tonight") {
            return today
        }
        if text.contains("后天") ||
            lowercasedText.containsEnglishPhrase("day after tomorrow") {
            return calendar.date(byAdding: .day, value: 2, to: today)
        }
        if text.contains("明天") || text.contains("明晚") ||
            lowercasedText.containsEnglishPhrase("tomorrow") ||
            lowercasedText.containsEnglishPhrase("tmr") {
            return calendar.date(byAdding: .day, value: 1, to: today)
        }

        if let weekday = weekdayNumber(in: text, hint: dueHint) {
            if text.contains("下周") || text.contains("下星期") || text.contains("下礼拜") ||
                lowercasedText.containsEnglishPhrase("next week") ||
                lowercasedText.containsNextEnglishWeekday(weekday) {
                return dateInWeek(offset: 1, matchingWeekday: weekday, from: today, calendar: calendar)
            }
            return nextDate(matchingWeekday: weekday, from: today, calendar: calendar)
        }

        // N days from now / in N days / N天后
        if let offset = daysOffset(in: lowercasedText, original: text) {
            return calendar.date(byAdding: .day, value: offset, to: today)
        }

        return nil
    }

    // MARK: - Explicit Time Cue Detection (方案 3 兜底)

    /// 扫原始 transcript,判断用户是否**明确表达**了时间意图(用于反校验 AI basis)。
    ///
    /// 设计原则:
    /// - **直接时间词**(今天/明天/后天/N天后/下周X/这周末/月底)命中即 `true`
    /// - **日期说法**(周日 / 3月15号 / on the 20th / 下个月 / 两周后,见 `datePhrases`)
    ///   默认 `true`(用户说"周日去健身"通常是 user_explicit),但它是"准备"的对象、
    ///   不是做事的时间时不算,见 `isPreparationTarget`。
    ///
    /// 关键用例:
    /// - `"prepare for Sunday"` → false(Sunday 是"准备"的目标,不是截止日)
    /// - `"周日去健身"` → true(weekday + 动作)
    /// - `"周五前交报告"` → true(weekday + 截止"前")
    /// - `"15号之前交报告"` → true(几号 + 截止"前")
    /// - `"明天交房租"` → true(直接时间词)
    /// - `nil` / `""` → false
    static func hasExplicitTimeCue(in text: String?) -> Bool {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return false
        }
        let lowercased = trimmed.lowercased()

        if hasDirectTimeWord(trimmed, lowercased: lowercased) {
            return true
        }
        return datePhrases.contains { phrase in
            lowercased.matches(of: phrase).contains { !isPreparationTarget($0.range, in: lowercased) }
        }
    }

    /// 词表读不读得懂这段原话(中/英/日)。
    ///
    /// `hasExplicitTimeCue` 只收了中英日的时间词。原话是别的语言时返回 false 只说明
    /// **词表不认识**,不说明用户没说日期,调用方不能据此判定 AI 错标、清掉日期。
    ///
    /// - 认出了日期说法就一定读得懂(「prepare for Sunday」是目标语义,不是不认识),
    ///   直接返回,不交给语言识别,避免短句判错而放过错标。
    /// - 语言识别给不出结论(纯数字 / emoji 等)时按读得懂处理,行为与原来一致。
    static func canReadTimeCue(in text: String) -> Bool {
        let lowercased = text.lowercased()
        if datePhrases.contains(where: { lowercased.contains($0) }) {
            return true
        }
        guard let language = NLLanguageRecognizer.dominantLanguage(for: text) else { return true }
        return cueLanguages.contains(language)
    }

    private static let cueLanguages: Set<NLLanguage> = [
        .english, .simplifiedChinese, .traditionalChinese, .japanese, .undetermined,
    ]

    /// 直接时间词检测(高置信度):今天/明天/后天/N天后/下周X/这周末/月底等。
    /// 注意:`下周X` 带"下周/下星期"前缀的不算"目标语义"——在这里提前返回 true,
    /// 不再走 `isPreparationTarget`。
    private static func hasDirectTimeWord(_ text: String, lowercased: String) -> Bool {
        // 相对今天/明天/后天
        if text.contains("今天") || text.contains("今晚") ||
            lowercased.containsEnglishPhrase("today") ||
            lowercased.containsEnglishPhrase("tonight") {
            return true
        }
        if text.contains("明天") || text.contains("明晚") ||
            lowercased.containsEnglishPhrase("tomorrow") ||
            lowercased.containsEnglishPhrase("tmr") ||
            lowercased.containsEnglishPhrase("tmrw") {
            return true
        }
        if text.contains("后天") ||
            lowercased.containsEnglishPhrase("day after tomorrow") {
            return true
        }
        // N 天后 / in N days / N days from now(复用 daysOffset)
        if daysOffset(in: lowercased, original: text) != nil {
            return true
        }
        // 下周/下星期/下礼拜 + weekday(这种结构意图明确,weekday 不可能是"目标")
        if text.contains("下周") || text.contains("下星期") || text.contains("下礼拜") ||
            lowercased.containsEnglishPhrase("next week") {
            return true
        }
        // 这周末/本周末/下周末/this weekend/next weekend
        if text.contains("这周末") || text.contains("本周末") || text.contains("下周末") ||
            lowercased.containsEnglishPhrase("this weekend") ||
            lowercased.containsEnglishPhrase("next weekend") {
            return true
        }
        // 月底/月初/月中/end of month
        if text.contains("月底") || text.contains("月初") || text.contains("月中") ||
            lowercased.containsEnglishPhrase("end of month") ||
            lowercased.containsEnglishPhrase("end of this month") {
            return true
        }
        // 中文补词(任务书 Part A):「晚上」此前只有「今晚」;「这周内」系此前无线索;
        // 「工作日」是日期规则说法(与日语 営業日 平行)。
        if text.contains("晚上") ||
            text.contains("这周内") || text.contains("本周内") ||
            text.contains("这周之内") || text.contains("本周之内") ||
            text.contains("工作日") {
            return true
        }
        // 英文补词(任务书 Part A):en-010 "this evening"、en-013 "end of the month"
        // 曾被清空;"this week / end of the week" 是拍板的「本周五」说法;
        // "business day(s)" 与「工作日」平行。注意 containsEnglishPhrase 有词边界
        // ((?![A-Za-z]) 否定前瞻),单数 "business day" 匹配不到复数 "business days",
        // 两条都要写、缺一即漏,勿当冗余删。
        if lowercased.containsEnglishPhrase("end of the month") ||
            lowercased.containsEnglishPhrase("this evening") ||
            lowercased.containsEnglishPhrase("this week") ||
            lowercased.containsEnglishPhrase("end of the week") ||
            lowercased.containsEnglishPhrase("business day") ||
            lowercased.containsEnglishPhrase("business days") {
            return true
        }
        // 日语(任务书 Part A):词表此前零日语覆盖,连「明日」都不认 —— 在线保存路径
        // 传了原话时,user_explicit 的日语日期整体被 applyDueDateBasisFilter 清空。
        // 三语关键词/日语相对偏移/时段复用 ParseExpressionClassifier 的既有表
        // (今日/明日/明後日/今夜/今晩、月初/月中/月末/月半ば、正月/お盆/勤労感謝 等、
        // N日後/あと、午前/午後/朝/夕方/N時),不另抄一份;这里只补它没有的口语/
        // 商务词与 X月X日。
        if ParseExpressionClassifier.containsTimeCueKeyword(lowercased) ||
            ParseExpressionClassifier.isJapaneseRelativeOffset(text) ||
            ParseExpressionClassifier.isJapaneseDayPart(text) ||
            containsJapaneseSupplementWord(text) {
            return true
        }
        return false
    }

    /// 日语补充词(任务书 Part A 列举):口语相对日、周/商务节奏词、年号与具体日期、
    /// 时段「昼/夜」。两类来源:一是 classifier 直连词表确实没有的(あさって/週明け/
    /// 営業日/令和/昼/夜 等);二是「来週/再来週/今週」—— 它们虽在 `weekdayPhrase`
    /// 里,但任务书把周前缀定为**直接时间词**,必须在这里命中以**绕开**
    /// `isPreparationTarget` 的排除,属刻意重复、勿去重。
    private static func containsJapaneseSupplementWord(_ text: String) -> Bool {
        let words = [
            "あさって", "しあさって", "明々後日",
            "来週", "再来週", "今週", "週明け", "営業日",
            "来月", "年内", "年度末", "令和",
            "昼", "夜",
        ]
        if words.contains(where: { text.contains($0) }) {
            return true
        }
        // X月X日(令和X年Y月Z日 里的 Y月Z日 也命中;数字含汉字与全角)。
        // 用编译期校验的 Regex 字面量(与 ParseExpressionClassifier 词表同法),
        // 不用 NSRegularExpression 运行期构造 —— 模式非法在编译期就该报错,
        // 运行期 `try?` 静默吞掉会退化成「日语日期被清空」,正是本修复要堵的方向。
        if ((try? Self.japaneseAbsoluteDateRegex.firstMatch(in: text)) ?? nil) != nil {
            return true
        }
        return false
    }

    /// X月X日 形态(数字含阿拉伯/汉字/全角)。字面量在编译期已校验合法性,
    /// `firstMatch` 的 throwing 签名实际不会抛(同 classifier `matches` 的口径)。
    private static let japaneseAbsoluteDateRegex = #/[0-9０-９一二三四五六七八九十]+月[0-9０-９一二三四五六七八九十]+日/#

    // MARK: - 日期说法(星期 / 几月几号 / 下个月 / 两周后)

    /// `hasDirectTimeWord` 之外的日期说法,在小写后的原话里找。
    ///
    /// 只用来核对 AI 已经标成「用户明说」的日期:漏认会删掉用户说过的日期,多认只是少拦一次
    /// AI 误标,所以拿不准的都算。不复用 `ParseExpressionClassifier` 的同类规则 —— 那套只看
    /// AI 摘出的短语,拿来扫整句会把「market 5」也当成日期。
    private static let datePhrases = [
        weekdayPhrase, cjkDatePhrase, englishMonthPhrase, englishDayPhrase, englishSpanPhrase, numericDatePhrase,
    ]

    private static let weekdayPhrase = #/
        (?: [周週] | 星期 | 礼拜 | 禮拜 ) [一二三四五六日天末]
      | [月火水木金土日] 曜日? | [今来先] 週 | weekend
      | (?: \b | [.:'’_\d] )                                                     # 漏了空格的「trip.sunday」也认
        (?: sun(?:day)? | mon(?:day)? | tue(?:s(?:day)?)? | wed(?:nesday)?
          | thu(?:r(?:s(?:day)?)?)? | fri(?:day)? | sat(?:urday)? )
        (?! [a-z] )
    /#

    /// 中日文。排除 5号电池 / 1号线 / 3号楼(「15号线上开会」照算)、3日间 / 3日游 / 50日元;
    /// 「下个月的会议」「今月の会議」说的是会议,不是做事的时间,也不算。
    private static let cjkDatePhrase = #/
        (?: \b \d{1,2} | 十[一二]? | [一二三四五六七八九正腊] ) \s* 月                 # 3月15号、三月前
      | (?: \b (?: \d{1,2} \. )? \d{1,2} | [二三]? 十 [一二三四五六七八九]? | [一二三四五六七八九] ) \s*
        (?: [号號] (?! 电池 | [线楼] (?! [上下] ) ) | 日 (?! [间間游元] ) )           # 15号前、15日までに
      | (?: [这這本下今] [个個]? 月 | [今明后後来來] 年 | [一二三四] 季度
          | [这這本下] [个個]? (?: [周週] | 星期 | 礼拜 | 禮拜 | 季度 ) ) (?! [的の] )   # 下个月、明年、这周
      | 月 [内內] | [上中下] 旬 | 年 [初中底末前后後]                               # 本月内、三月中旬、年前
      | [今明] [早晨儿兒] | [上中下] 午 | 早上 | [早清凌] 晨 | 傍晚 | [这這] [两兩几幾] 天   # 明早、下午、这两天
      | [过過] \s* [\d一二两兩三四五六七八九十半几幾]{1,3} \s* [个個]? \s*
        (?: 分钟 | 小时 | 天 | [周週] | 星期 | 礼拜 | 月 | 年 )                       # 过两天
      | [\d一二两兩三四五六七八九十百半几幾数數] \s* [个個]? \s*
        (?: 分[钟鐘]? | 小[时時] | 時間 | 天 | 日 | [周週]間? | 星期 | 礼拜 | 禮拜 | [ヶヵケカか箇]? 月 | 年 )
        [之以]? [后後内內]                                                      # 两周后、一个月内
    /#

    /// 月份名单独出现就算;may / march 也是普通单词,要带几号或年份,或前面有 in / by / next 这类词。
    private static let englishMonthPhrase = #/
        \b (?: jan(?:uary)? | feb(?:ruary)? | apr(?:il)? | june? | july? | aug(?:ust)?
             | sept?(?:ember)? | oct(?:ober)? | nov(?:ember)? | dec(?:ember)? ) \b
      | \b (?: may | mar(?:ch)? ) \.? \s+ (?: the \s+ )?
        (?: \d{1,4} (?: st | nd | rd | th )?
          | (?: twenty [\s\-] | thirty [\s\-] )? (?: first | second | third
              | (?: four | fif | six | seven | eigh | nin | ten | eleven | twelf | [a-z]+teen | twentie | thirtie ) th ) ) \b   # march 15th
      | \b (?: \d{1,2} (?: st | nd | rd | th )? (?: \s+ of )?
             | in | by | before | until | till | after | for | around | early | mid | late | this | next | of ) [\s\-]+
        (?: may | mar(?:ch)? ) \b                                                # 15 march、by may
    /#

    /// 「on the 5th floor」不是几号。try / draft 这类也能当动词的词不能排除:
    /// 「on the 5th try the new gym」说的是 5 号。
    private static let englishDayPhrase = #/
        \b (?: on | by | before | until | till | due | from | after | for | around ) \s+
        (?: (?: the \s+ )? \d{1,2} (?: st | nd | rd | th )
          | the \s+ (?: twenty [\s\-] | thirty [\s\-] )? (?: first | second | third
              | (?: four | fif | six | seven | eigh | nin | ten | eleven | twelf | [a-z]+teen | twentie | thirtie ) th ) ) \b
        (?! \s+ (?: floor | street | avenue ) \b )
      | \b \d{1,2} (?: st | nd | rd | th ) \b (?= \s* (?: $ | [,.;!?\n] | \d | at \b | of \b ) )   # dentist the 20th at 9
    /#

    private static let englishSpanPhrase = #/
        \b (?: in | within ) \s+ (?: [a-z\d\-]+ \s+ ){1,5}?
        (?: minutes? | mins? | hours? | hrs? | days? | weeks? | months? | years? ) \b    # in about two weeks
      | \b (?: minutes? | hours? | days? | weeks? | months? | years? ) \s+ (?: later | from \s+ (?: now | today | tomorrow ) ) \b
      | \b (?: \d+ | one | two | three | four | five | six | seven | eight | nine | ten | eleven | twelve
          | [a-z]+teen | twenty | thirty ) \s+ days? \b                          # 「I have 3 days to finish」
      | \b (?: this | next | in \s+ the ) \s+ (?: morning | afternoon | evening ) \b
      | \b (?: this | next ) \s+ (?: month | quarter | year ) \b (?! ['’] s )             # 「next month's rent」不算
      | \b (?: start | beginning | middle | end ) \s+ of \s+ (?: the \s+ )? (?: day | week | month | quarter | year | business ) \b
      | \b (?: month | year ) [\s\-]? end \b | \b (?: eod | eow | eom | eoy | q[1-4] | by \s+ cob ) \b
    /#

    private static let numericDatePhrase = #/
        \b \d{4} [\-/.] \d{1,2} [\-/.] \d{1,2} \b                                  # 2027-03-15
      | \b (?! 24/7 \b ) [0-3]? \d / [0-3]? \d (?: / \d{2,4} )? \b                  # 3/15
    /#

    /// 日期是「准备」的对象、不是做事的时间:「prepare for Sunday」「为周日聚会做准备」
    /// 「日曜日のパーティーの準備」。
    ///
    /// 只看日期所在的分句和先后顺序,所以「prepare for the exam by Friday」「因为要做手术,
    /// 周五去医院」「为妈妈周五做蛋糕」「15日までに会議の準備をする」里的日期都照算。
    private static func isPreparationTarget(_ date: Range<String.Index>, in text: String) -> Bool {
        let before = text[..<date.lowerBound].split(separator: clauseBreak, omittingEmptySubsequences: false).last ?? ""
        let after = text[date.upperBound...].split(separator: clauseBreak, omittingEmptySubsequences: false).first ?? ""

        if text[before.startIndex..<date.upperBound].contains(englishPreparation) {
            return true
        }
        // 「为」紧挨着日期(为周日聚会…),或日期后面是「的」(为妈妈周日的生日…)
        if let target = before.firstMatch(of: chineseFor)?.range.upperBound,
           target == before.endIndex || after.hasPrefix("的"),
           ["准备", "準備", "做", "打算", "筹办", "筹划"].contains(where: { before.contains($0) || after.contains($0) }) {
            return true
        }
        return (after.hasPrefix("の") || after.hasPrefix("用の"))
            && ["の準備", "のため", "用の"].contains { after.contains($0) }
    }

    private static let clauseBreak = #/[,.;!?，。；！？、\n]|\b(?:and|then|also)\b|然后|还有|顺便|另外/#

    /// 后面跟着 by / before 的是截止日,不是准备的对象。
    private static let englishPreparation = #/\b(?:prepare|prep|ready) for\b(?!.*\b(?:by|before|until|till)\b)/#

    /// 介词「为 / 为了」;因为 / 认为 / 改为 这些词里的「为」不是。
    private static let chineseFor = #/(?:^|[^因认認以成作改定])[为為](?!什)了?/#

    // MARK: - Relative Days Offset

    /// 英文数字词映射（"three" → 3），用于解析 "three days from now"
    private static let englishNumberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20, "thirty": 30
    ]

    /// 中文数字单字映射（"三" → 3），用于解析 "三天后"
    private static let chineseNumerals: [Character: Int] = [
        "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
        "六": 6, "七": 7, "八": 8, "九": 9, "十": 10, "两": 2
    ]

    /// 「in 3 days」「in about 2-3 days」「three days from now」「3 days later」:N 天后。
    ///
    /// 光有「N days」是时长或频率(for the next 5 days / every 3 days / a 5 day trip),不算:
    /// 曾把「接下来 5 天每天吃药」存成 5 天后才开始(en-022)。
    private static let englishDaysOffset = #/
        \b in \s+ (?: (?: about | around | like | just | only | exactly | roughly | maybe | another | less \s+ than ) \s+ )?
        (?: [a-z\d]+ (?: - | \s+ (?: to | or ) \s+ ) )? (\d+ | [a-z]+) \s+ days? \b
      | \b (\d+ | [a-z]+) \s+ days? \s+ (?: later | from \s+ now ) \b
    /#

    /// 「in the next 5 days」「within / after 5 days」「I have 5 days to…」「5 days left」:
    /// 一次性的事是 5 天后到期;每天做的事说的是做几天(「every day, stop after 5 days」),不算。
    private static let englishDaysLimit = #/
        \b (?: (?: in | within ) \s+ (?: the \s+ )? next | within | after | wait | have (?= \s+ \w+ \s+ days? \s+ to \b ) ) \s+
        (?: about \s+ )? (?: [a-z\d]+ (?: - | \s+ (?: to | or ) \s+ ) )? (\d+ | [a-z]+) \s+ days? \b
      | \b (\d+ | [a-z]+) \s+ days? \s+ left \b
    /#
    private static let englishRepeats = #/
        \b (?: every | everyday | daily | nightly | each \s+ (?: day | morning | evening | night ) | (?: a | per ) \s+ day ) \b
    /#

    /// 从文本中提取 "N days from now" / "in N days" / "N天后" 的天数偏移。
    /// 支持阿拉伯数字和英文/中文拼写数字。
    private static func daysOffset(in lowercased: String, original: String) -> Int? {
        let limits = lowercased.contains(englishRepeats) ? [] : lowercased.matches(of: englishDaysLimit)
        for match in lowercased.matches(of: englishDaysOffset) + limits {
            if let number = match.output.1 ?? match.output.2,
               let days = Int(number) ?? englishNumberWords[String(number)] {
                return days
            }
        }

        // 中文数字："三天后", "五天之后"
        if let idx = original.range(of: "天") {
            let before = original[..<idx.lowerBound]
            if let lastChar = before.last, let value = chineseNumerals[lastChar] {
                let after = original[idx.upperBound...]
                if after.hasPrefix("后") || after.hasPrefix("後") ||
                   after.hasPrefix("之后") || after.hasPrefix("之後") ||
                   after.hasPrefix("以后") || after.hasPrefix("以後") {
                    return value
                }
            }
        }

        // 中文阿拉伯数字："3天后", "5天之后"
        if let regex = try? NSRegularExpression(pattern: #"(\d+)天"#, options: []) {
            let nsRange = NSRange(location: 0, length: original.utf16.count)
            if let match = regex.firstMatch(in: original, options: [], range: nsRange), match.numberOfRanges > 1,
               let captureRange = Range(match.range(at: 1), in: original),
               let n = Int(original[captureRange]) {
                // 确认后面跟着 后/之后/以后
                let after = original[Range(match.range, in: original)!.upperBound...]
                if after.hasPrefix("后") || after.hasPrefix("後") ||
                   after.hasPrefix("之后") || after.hasPrefix("之後") ||
                   after.hasPrefix("以后") || after.hasPrefix("以後") {
                    return n
                }
            }
        }

        return nil
    }

    /// 同时是普通单词的星期缩写(sun cream、SAT 考试、法语的 mon)。
    private static let lookalikeWeekdays: Set<String> = ["sun", "mon", "wed", "sat"]

    /// - Parameter hint: AI 摘出的时间短语;`lookalikeWeekdays` 只在这里出现才当星期。
    private static func weekdayNumber(in text: String, hint: String?) -> Int? {
        let weekdays: [(tokens: [String], value: Int)] = [
            (["周日", "星期日", "礼拜日", "周天", "星期天", "礼拜天"], 1),
            (["周一", "星期一", "礼拜一"], 2),
            (["周二", "星期二", "礼拜二"], 3),
            (["周三", "星期三", "礼拜三"], 4),
            (["周四", "星期四", "礼拜四"], 5),
            (["周五", "星期五", "礼拜五"], 6),
            (["周六", "星期六", "礼拜六"], 7)
        ]

        if let chineseWeekday = weekdays.first(where: { entry in
            entry.tokens.contains { text.contains($0) }
        })?.value {
            return chineseWeekday
        }

        let lowercasedText = text.lowercased()
        let lowercasedHint = hint?.lowercased() ?? ""
        return englishWeekdays.first { entry in
            entry.tokens.contains { token in
                let source = lookalikeWeekdays.contains(token) ? lowercasedHint : lowercasedText
                return source.containsEnglishPhrase(token)
            }
        }?.value
    }

    static let englishWeekdays: [(tokens: [String], value: Int)] = [
        (["sunday", "sun"], 1),
        (["monday", "mon"], 2),
        (["tuesday", "tue", "tues"], 3),
        (["wednesday", "wed"], 4),
        (["thursday", "thu", "thur", "thurs"], 5),
        (["friday", "fri"], 6),
        (["saturday", "sat"], 7)
    ]

    private static func nextDate(matchingWeekday weekday: Int, from today: Date, calendar: Calendar) -> Date? {
        let currentWeekday = calendar.component(.weekday, from: today)
        let daysAhead = (weekday - currentWeekday + 7) % 7
        let offset = daysAhead == 0 ? 7 : daysAhead
        return calendar.date(byAdding: .day, value: offset, to: today)
    }

    private static func dateInWeek(offset: Int, matchingWeekday weekday: Int, from today: Date, calendar: Calendar) -> Date? {
        // 产品口径(prompt 规则 4 / PR#6 机械算法 / ExtractDateAuditor 同源):周日起始,
        // "下周X" = 严格晚于今天的第 offset 个周日 + 偏移(weekday 按 Apple 约定
        // 1=周日…7=周六,偏移 = weekday - 1;offset=1 即最近的未来周日所在周)。
        // 旧实现是 ISO 周一起始(以"本周一 + offset*7 周"为基):今天为周日或目标为
        // 周日时与产品口径差一整周(周日说"下周三"算成 +3 而非 +10、周三说"下周日"
        // 算成 +11 而非 +4)——2026-11 bug2 修复,与审计器 nextWeekWeekday 分支对齐。
        let currentWeekday = calendar.component(.weekday, from: today)
        let daysToNextSunday = 8 - currentWeekday // 1(周日)→7 … 7(周六)→1,恒为严格未来
        guard let nextSunday = calendar.date(byAdding: .day, value: daysToNextSunday, to: today) else {
            return nil
        }
        return calendar.date(byAdding: .day, value: (offset - 1) * 7 + weekday - 1, to: nextSunday)
    }
}

extension String {
    func containsEnglishPhrase(_ phrase: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: phrase)
            .replacingOccurrences(of: "\\ ", with: "\\s+")
        return range(
            of: "(?<![A-Za-z])\(escaped)(?![A-Za-z])",
            options: .regularExpression
        ) != nil
    }

    func containsNextEnglishWeekday(_ weekday: Int) -> Bool {
        guard let tokens = TodoDueDateResolver.englishWeekdays.first(where: { $0.value == weekday })?.tokens else {
            return false
        }
        return tokens.contains { containsEnglishPhrase("next \($0)") }
    }
}
