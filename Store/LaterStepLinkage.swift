import Foundation
import SwiftData

/// 步骤任务和原任务之间的联动里要读写数据库的部分(docs/later-one-step-task.md §1.4)。
///
/// `TodoStore` 和 `ToggleTodoMutation`(小组件 / Siri)都调这里,规则只写一遍。
/// 只改传入的 context,**不 save**:和主操作同一次保存,失败一起回滚。
enum LaterStepLinkage {
    /// 在 `item.isCompleted` 改完之后、保存之前调用。`item` 不是步骤也不是原任务时什么都不做。
    /// - Returns: 有没有动到别的条目。
    static func completionDidChange(of item: TodoItem, at date: Date, in context: ModelContext) throws -> Bool {
        var changedOthers = false
        if let parent = try parent(of: item, in: context), var plan = LaterStepPlan(raw: parent.stepPlanRaw),
           plan.index(ofTask: item.id) != nil {
            let change = plan.setDone(item.isCompleted, task: item.id, parentIsCompleted: parent.isCompleted)
            parent.stepPlanRaw = try plan.encoded()
            if item.isCompleted { parent.laterSince = date }
            changedOthers = true

            // 已划掉的原任务只同步进度;改成重复任务的不能置完成。
            if parent.abandonedAt == nil, parent.recurrenceRule == nil {
                switch change {
                case .none:
                    break
                case .complete:
                    parent.isCompleted = true
                    parent.completedAt = date
                case .reopen:
                    parent.isCompleted = false
                    parent.completedAt = nil
                }
            }
        }
        if item.isCompleted, try closeOpenSteps(of: item, in: context) {
            changedOthers = true
        }
        return changedOthers
    }

    /// 原任务收尾(完成 / 划掉 / 删除 / 复盘拆小)时,删掉手上没做完的步骤任务。
    ///
    /// 带系统日历事件的不删:这一层删不了日历事件,留下来当普通任务。
    /// - Returns: 有没有删掉东西。
    static func closeOpenSteps(of parent: TodoItem, in context: ModelContext) throws -> Bool {
        guard let plan = LaterStepPlan(raw: parent.stepPlanRaw) else { return false }
        let parentID: UUID? = parent.id
        let children = try context.fetch(FetchDescriptor<TodoItem>(
            predicate: #Predicate { $0.parentTodoId == parentID && !$0.isCompleted && $0.abandonedAt == nil }
        ))
        let closable = children.filter {
            plan.index(ofTask: $0.id) != nil
                && $0.recurrenceRule == nil
                && $0.systemCalendarEventIdentifier == nil
        }
        for step in closable { context.delete(step) }
        return !closable.isEmpty
    }

    private static func parent(of item: TodoItem, in context: ModelContext) throws -> TodoItem? {
        guard let parentID = item.parentTodoId else { return nil }
        var descriptor = FetchDescriptor<TodoItem>(predicate: #Predicate { $0.id == parentID })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
