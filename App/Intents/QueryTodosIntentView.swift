import AppIntents
import SwiftUI

/// Siri 查询结果 snippet 视图(「查询待办」「今天有什么」共用)。
///
/// 布局与 `AddTodoIntentView` 对齐(前 5 条 + "还有 N 条" + "在 App 中查看"链接),
/// 但因为查询可能返回**已完成**的任务,需要展示完成态(勾选 + 灰化 + 删除线)。
/// 不接受 `[ExtractedTodo]`(AddTodoIntentView 的类型),改接受 `[TodoEntity]`,
/// 因为查询返回的是持久化的 `TodoItem` 投影,不是 AI 提取结果。
struct QueryTodosIntentView: View {
    /// 要展示的条目(调用方已截断到展示上限)。
    let todos: [TodoEntity]
    /// 截断掉的条数,>0 时显示「还有 N 条…」。
    let moreCount: Int
    /// 时间范围,决定空列表文案。
    let scope: TodoDueScope

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(todos, id: \.id) { todo in
                HStack(spacing: 8) {
                    Image(systemName: todo.isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(todo.isCompleted ? Color.green : Color.secondary)

                    Text(todo.title)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(todo.isCompleted ? Color.secondary : Color.primary)
                        .strikethrough(todo.isCompleted)
                        .lineLimit(1)

                    Spacer(minLength: 0)

                    if todo.priority == .high && !todo.isCompleted {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.red)
                    }

                    if let dueText = todo.dueText, !todo.isCompleted {
                        Text(dueText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 4)
            }

            if moreCount > 0 {
                Text(String(localized: "siri.result.more \(moreCount)"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            if todos.isEmpty {
                Text(emptyText)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }

            Divider()
                .padding(.vertical, 4)

            Link(destination: URL(string: "voicetodo://home")!) {
                HStack {
                    Spacer()
                    Text(String(localized: "siri.result.view_in_app"))
                        .font(.system(size: 14, weight: .medium))
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 13))
                    Spacer()
                }
            }
        }
        .padding(12)
    }

    private var emptyText: String {
        switch scope {
        case .anytime: return String(localized: "siri.query.empty")
        case .today: return String(localized: "siri.query.empty.today")
        case .overdue: return String(localized: "siri.query.empty.overdue")
        }
    }
}
