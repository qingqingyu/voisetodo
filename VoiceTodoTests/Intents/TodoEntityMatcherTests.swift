import XCTest
@testable import VoiceTodo

/// `TodoEntityMatcher` —— Siri「完成 [X]」「删除 [X]」按名字找待办的排序规则。
final class TodoEntityMatcherTests: XCTestCase {
    private func todo(_ title: String, completed: Bool = false) -> TodoItemData {
        TodoItemData(title: title, isCompleted: completed)
    }

    func testExactBeatsPrefixBeatsContains() {
        let contains = todo("去超市买菜")
        let prefix = todo("买菜和做饭")
        let exact = todo("买菜")

        let ranked = TodoEntityMatcher.rank([contains, prefix, exact], query: "买菜", limit: 10)

        XCTAssertEqual(ranked.map(\.id), [exact.id, prefix.id, contains.id])
    }

    func testMatchingIgnoresCaseAndWhitespace() {
        let item = todo("Call Dentist")

        XCTAssertEqual(TodoEntityMatcher.rank([item], query: "  call dentist ", limit: 5).map(\.id), [item.id])
    }

    /// 日文输入常见全角英数:「ＡＢＣ会議」要能被「abc会議」找到。
    func testMatchingIgnoresFullWidthCharacters() {
        let item = todo("ＡＢＣ会議")

        XCTAssertEqual(TodoEntityMatcher.rank([item], query: "abc会議", limit: 5).map(\.id), [item.id])
    }

    func testIncompleteRanksBeforeCompletedAtSameStrength() {
        let done = todo("report", completed: true)
        let open = todo("report")

        let ranked = TodoEntityMatcher.rank([done, open], query: "report", limit: 5)

        XCTAssertEqual(ranked.map(\.id), [open.id, done.id])
    }

    /// 用户多说了几个字(「明天买菜」),标题「买菜」仍能被找到;单字符标题不参与反向匹配,
    /// 否则任何一句话都会命中它。
    func testReverseContainsRequiresAtLeastTwoCharacters() {
        let singleCharacter = todo("A")
        let normal = todo("买菜")

        let ranked = TodoEntityMatcher.rank([singleCharacter, normal], query: "明天买菜 a", limit: 5)

        XCTAssertEqual(ranked.map(\.id), [normal.id])
    }

    func testBlankQueryMatchesNothing() {
        XCTAssertTrue(TodoEntityMatcher.rank([todo("买菜")], query: "   ", limit: 5).isEmpty)
    }

    func testLimitKeepsOriginalOrderWithinSameStrength() {
        let items = (0..<5).map { todo("任务\($0)") }

        let ranked = TodoEntityMatcher.rank(items, query: "任务", limit: 3)

        XCTAssertEqual(ranked.map(\.id), items.prefix(3).map(\.id))
    }

    func testNonMatchingTitlesAreDropped() {
        XCTAssertTrue(TodoEntityMatcher.rank([todo("健身")], query: "买菜", limit: 5).isEmpty)
    }
}
