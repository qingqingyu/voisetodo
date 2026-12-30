import AppIntents

// 让领域枚举可以直接作为 App Intents 的参数 / 实体属性使用。
//
// 为什么用 extension 而不是改 Protocols/Models.swift:
// Models.swift 同时编进 Widget 扩展和 SPM 测试包(VoiceTodoProtocols),
// 那两处都不需要 AppIntents;conformance 只放在主 App target 的这个文件里。
//
// caseDisplayRepresentations 必须是字面量字典 —— AppIntents 的元数据在编译期提取,
// 不能写成计算值。各 case 的显示名复用 App 内已有的文案 key(category.* /
// detail.priority.*),与详情页的叫法保持一致。

extension Priority: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "siri.enum.priority.title"
    static var caseDisplayRepresentations: [Priority: DisplayRepresentation] = [
        .low: DisplayRepresentation("detail.priority.low"),
        .normal: DisplayRepresentation("detail.priority.normal"),
        .high: DisplayRepresentation("detail.priority.high")
    ]
}

extension TodoCategory: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "siri.enum.category.title"
    static var caseDisplayRepresentations: [TodoCategory: DisplayRepresentation] = [
        .work: DisplayRepresentation("category.work"),
        .study: DisplayRepresentation("category.study"),
        .life: DisplayRepresentation("category.life"),
        .health: DisplayRepresentation("category.health"),
        .finance: DisplayRepresentation("category.finance"),
        .social: DisplayRepresentation("category.social"),
        .other: DisplayRepresentation("category.other")
    ]
}
