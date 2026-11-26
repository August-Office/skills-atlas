import Foundation

/// Serializable undo data for **Keep One Copy**.
public struct KeepOneCopyRecord: Codable, Sendable, Equatable {
    public struct LocationChange: Codable, Sendable, Equatable {
        public let folderPath: String
        public let filePath: String
        public let trashedPath: String?
        public let linkTarget: String?
        public let history: Library.Seen?

        init(_ change: KeepOneCopyResult.Change) {
            folderPath = change.location.folder.path
            filePath = change.location.file.path
            trashedPath = change.trashed?.path
            linkTarget = change.linkTarget
            history = change.history
        }
    }

    public struct Move: Codable, Sendable, Equatable {
        public let fromPath: String
        public let toPath: String
        public var linkedBack: Bool
        public let history: Library.Seen?
        public let fromFilePath: String
        public let toFilePath: String

        init(_ move: KeepOneCopyResult.Move) {
            fromPath = move.from.path
            toPath = move.to.path
            linkedBack = move.linkedBack
            history = move.history
            fromFilePath = move.fromFile
            toFilePath = move.toFile
        }
    }

    public let skillID: String
    public let skillName: String
    public let changes: [LocationChange]
    public let move: Move?

    public init(skillID: String, skillName: String, result: KeepOneCopyResult) {
        self.skillID = skillID
        self.skillName = skillName
        changes = result.changes.map(LocationChange.init)
        move = result.move.map(Move.init)
    }
}