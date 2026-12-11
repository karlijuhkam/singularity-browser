import Foundation

/// What a running Today day holds back: while the owner works on the current item, other work's
/// "done" and level-1 "waiting" banners wait. Anything that needs an answer always passes.
public enum TodayRules {
    /// - `.done` and `.waiting` (level 1: bell, notification, status record) are held while a day
    ///   runs, unless the entry belongs to the current topic.
    /// - `.question`, `.permission`, `.approval` and `.site` always pass; so does everything when
    ///   no day is running.
    public static func announces(_ kind: InboxKind, entryTopic: UUID?, currentTopic: UUID?, dayRunning: Bool) -> Bool {
        guard dayRunning else { return true }
        switch kind {
        case .question, .permission, .approval, .site:
            return true
        case .done, .waiting:
            guard let entryTopic, let currentTopic else { return false }
            return entryTopic == currentTopic
        }
    }
}
