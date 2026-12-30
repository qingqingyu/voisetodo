import Foundation

/// Siri / 快捷指令按名字找待办时的排序规则(纯函数,单测覆盖)。
///
/// Siri 交给 `entities(matching:)` 的是用户说出的那一段(如「完成买菜」里的「买菜」),
/// 经常和标题不完全一致:大小写、全角/半角、多说了几个字。规则:
/// 1. 匹配强度:完全相同 > 前缀 > 包含 > 反向包含(用户说的比标题长,且标题至少 2 个字符);
/// 2. 同强度下未完成排在已完成前(「完成 X」「删除 X」大多指还没做的那条);
/// 3. 再按调用方给的原始顺序(即 App 列表顺序)。
///
/// 返回多条时 Siri 会让用户二选一,所以这里只负责把最可能的排前面,不做唯一化。
enum TodoEntityMatcher {
    static func rank(_ candidates: [TodoItemData], query: String, limit: Int) -> [TodoItemData] {
        let needle = normalize(query)
        guard !needle.isEmpty, limit > 0 else { return [] }

        let scored: [(item: TodoItemData, score: Int, order: Int)] = candidates.enumerated().compactMap { order, item in
            guard let score = matchScore(haystack: normalize(item.title), needle: needle) else { return nil }
            return (item, score, order)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.item.isCompleted != rhs.item.isCompleted { return !lhs.item.isCompleted }
                return lhs.order < rhs.order
            }
            .prefix(limit)
            .map(\.item)
    }

    /// 匹配强度,nil = 不匹配。
    static func matchScore(haystack: String, needle: String) -> Int? {
        guard !haystack.isEmpty, !needle.isEmpty else { return nil }
        if haystack == needle { return 4 }
        if haystack.hasPrefix(needle) { return 3 }
        if haystack.contains(needle) { return 2 }
        // 反向包含:用户说「完成明天买菜」,标题是「买菜」。标题太短(1 个字符)时不算,
        // 否则任何一句话都能匹配上单字标题。
        if haystack.count >= 2, needle.contains(haystack) { return 1 }
        return nil
    }

    /// 归一化:去首尾空白,忽略大小写、变音符号、全角/半角差异(日文输入常见)。
    static func normalize(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
