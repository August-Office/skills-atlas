import AtlasCore
import SwiftUI

/// File menu commands for export, import, collections and backups.
struct PortabilityCommands: Commands {
    let model: LibraryModel

    var body: some Commands {
        CommandGroup(after: .importExport) {}
    }
}
