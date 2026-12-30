import Foundation
import SwiftData

/// 查库结果 → `TodoEntity` 的统一出口。
///
/// 唯一要额外做的事:补算重复任务「今天这一次」的完成态。`TodoItem.isCompleted`
/// 对重复任务恒为 false,完成记录在 `TodoOccurrenceCompletion` 里按天存。不补算的话,
/// 用 Siri 完成了「每天吃药」之后再问「我还有什么没做」,它仍然显示未完成。
///
/// 「今天」按用户日(`DayClock`)取,与写入方 `ToggleTodoMutation.apply`(Siri 完成 / Widget 打勾)、
/// Widget 的读取方 `WidgetTodoFilter` 同口径,保证「完成 → 查询」读到的是同一条记录。
enum TodoEntityFactory {
    /// 查库路径:为 `items` 里的重复任务批量查今天的完成记录,再构造实体。
    /// 完成记录读取失败时按「今天未完成」降级(记日志,不抛错):实体仍可用,只是重复任务的勾选态可能偏旧。
    static func entities(
        from items: [TodoItem],
        context: ModelContext,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [TodoEntity] {
        let data = items.map { $0.toData() }
        let keys = completedOccurrenceKeys(for: data, context: context, now: now, calendar: calendar)
        return entities(from: data, completedOccurrenceKeys: keys, now: now, calendar: calendar)
    }

    /// 纯函数部分(单测覆盖):给定已完成的 occurrence key 集合构造实体。
    static func entities(
        from data: [TodoItemData],
        completedOccurrenceKeys: Set<String>,
        now: Date,
        calendar: Calendar = .current
    ) -> [TodoEntity] {
        data.map { item in
            guard item.recurrenceRule != nil else {
                return TodoEntity(from: item, now: now)
            }
            let key = todayOccurrenceKey(for: item.id, now: now, calendar: calendar)
            return TodoEntity(from: item, completedToday: completedOccurrenceKeys.contains(key), now: now)
        }
    }

    /// 重复任务「今天这一次」的完成记录 key。与 `ToggleTodoMutation.apply` 的写入口径相同
    /// (一天起点设在凌晨 3 点时,1:30 仍算前一天)。
    static func todayOccurrenceKey(for todoID: UUID, now: Date, calendar: Calendar = .current) -> String {
        TodoOccurrenceCompletion.key(
            todoId: todoID,
            occurrenceDate: calendar.startOfDay(for: DayClock.startOfUserDay(for: now, calendar: calendar)),
            calendar: calendar
        )
    }

    /// 批量查 `data` 里重复任务今天的完成记录 key(`TodoListQuery` 复用)。
    static func completedOccurrenceKeys(
        for data: [TodoItemData],
        context: ModelContext,
        now: Date,
        calendar: Calendar = .current
    ) -> Set<String> {
        let keys = data
            .filter { $0.recurrenceRule != nil }
            .map { todayOccurrenceKey(for: $0.id, now: now, calendar: calendar) }
        guard !keys.isEmpty else { return [] }

        let descriptor = FetchDescriptor<TodoOccurrenceCompletion>(
            predicate: #Predicate { keys.contains($0.occurrenceKey) }
        )
        do {
            return Set(try context.fetch(descriptor).map(\.occurrenceKey))
        } catch {
            VoiceTodoLog.intent.error("entity.factory.fetch_completions_failed count=\(keys.count) error=\(VoiceTodoLog.errorSummary(error), privacy: .public)")
            return []
        }
    }
}
