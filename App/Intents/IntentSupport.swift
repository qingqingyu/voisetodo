import AppIntents
import Foundation
import SwiftData
import WidgetKit

/// 需要「返回实体」的 intent 无法用口播兜底失败(没有实体可返回),改为抛这个错误:
/// 系统会把 `localizedStringResource` 念出来 / 显示在快捷指令的错误提示里。
enum TodoIntentError: Error, CustomLocalizedStringResourceConvertible {
    /// 打开/写入 App Group 数据库失败。
    case storageUnavailable
    /// 落库失败。
    case saveFailed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .storageUnavailable: return "siri.error.storage_unavailable"
        case .saveFailed: return "siri.error.save_failed"
        }
    }
}

/// intent 写库的共用收尾与查询。
///
/// intent 写库走自己的 `ModelContext`,主 App 活着的 `TodoStore.$todos` 不会发布,
/// 依赖它的副作用(Widget 刷新、通知对账、聚焦索引、Siri 短语参数)都要在这里就地补上。
enum IntentTodoWriter {
    /// 新待办的 sortOrder:排到最前(现有最小值 - 1),与 `AddTodoIntent` / App 内新增同口径。
    static func topSortOrder(context: ModelContext) throws -> Int {
        var descriptor = FetchDescriptor<TodoItem>(
            sortBy: [SortDescriptor(\.sortOrder, order: .forward)]
        )
        descriptor.fetchLimit = 1
        return (try context.fetch(descriptor).first?.sortOrder ?? 0) - 1
    }

    /// 按 ID 取一条。
    static func fetch(todoID: UUID, context: ModelContext) throws -> TodoItem? {
        var descriptor = FetchDescriptor<TodoItem>(
            predicate: #Predicate { $0.id == todoID }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    /// 写库成功后的收尾:通知主 App 有外部改动 + 刷新 Widget + 同步聚焦索引与 Siri 短语参数。
    /// 通知对账各 intent 自己做(删除只撤销、其余按最新状态重排,口径不同)。
    static func didWrite(changedTodoIDs: [UUID] = [], deletedTodoIDs: [UUID] = [], context: ModelContext) async {
        AppGroupConfig.markExternalDataChanged()
        WidgetCenter.shared.reloadAllTimelines()
        await TodoSystemIndex.todosDidChange(ids: changedTodoIDs, deletedIDs: deletedTodoIDs, context: context)
    }
}
