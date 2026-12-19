import AuroraCore
import Foundation

struct ConversationStore {
    let directory: URL
    var url: URL { directory.appendingPathComponent("conversation.json") }
    // Only the active drink can be edited. A tiny protected file keeps
    // each keystroke recoverable without encoding years of conversation.
    static let draftFile = "conversation.drink-draft.json"
    private var draftURL: URL { directory.appendingPathComponent(Self.draftFile) }
    private struct Edit: Codable {
        let messageID: UUID
        let draft: CustomDoseDraft
    }

    func saveDrink(_ draft: CustomDoseDraft, for messageID: UUID) throws {
        try JSONEncoder().encode(Edit(messageID: messageID, draft: draft))
            .write(to: draftURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func load() throws -> ConversationState {
        try StateStore.prepareExcludedDirectory(directory)
        guard FileManager.default.fileExists(atPath: url.path) else { return ConversationState() }
        let original = try Data(contentsOf: url)
        var value = try JSONDecoder().decode(ConversationState.self, from: original)
        guard value.version == 1 || value.version == 2 else { throw IntelligenceFailure.invalidOutput }
        if value.version == 1 {
            let backup = directory.appendingPathComponent("conversation.v1-source.json")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try original.write(to: backup, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            value.version = 2
            do {
                try save(value)
                let verified = try JSONDecoder().decode(ConversationState.self, from: Data(contentsOf: url))
                guard verified == value else { throw IntelligenceFailure.invalidOutput }
            } catch {
                try original.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                throw error
            }
        }
        if let data = try? Data(contentsOf: draftURL), let edit = try? JSONDecoder().decode(Edit.self, from: data),
           let i = value.messages.firstIndex(where: { $0.id == edit.messageID }),
           value.messages[i].card?.kind == .caffeineDraft, value.messages[i].card?.state == .ready {
            value.messages[i].card?.unfinishedDrink = edit.draft
        }
        return value
    }
    func removeMigrationSource() throws {
        let backup = directory.appendingPathComponent("conversation.v1-source.json")
        if FileManager.default.fileExists(atPath: backup.path) { try FileManager.default.removeItem(at: backup) }
    }
    func save(_ value: ConversationState) throws {
        try StateStore.prepareExcludedDirectory(directory)
        try JSONEncoder().encode(value).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // The latest draft is now part of the atomic snapshot, or its
        // editor was closed, cleared or replaced by a receipt.
        if FileManager.default.fileExists(atPath: draftURL.path) { try FileManager.default.removeItem(at: draftURL) }
    }
}
