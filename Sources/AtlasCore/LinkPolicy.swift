import Foundation

/// Which links from skill files Atlas lets a person open. Skill text is untrusted, and opening a
/// URL hands it to whichever app claims it.
///
/// Only web and mail links are allowed. A `file:` link can point at a script or app inside the
/// package (a `.command` file runs in Terminal when opened), and custom schemes can drive editors,
/// terminals and other apps with arguments the skill's author chose.
public enum LinkPolicy {
    public static func canOpen(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https", "http": url.host?.isEmpty == false
        case "mailto": true
        default: false
        }
    }

    /// Rendered Markdown with every link Atlas won't open turned back into plain text.
    public static func sanitized(_ text: AttributedString) -> AttributedString {
        var text = text
        let blocked = text.runs.compactMap { run in run.link.flatMap { canOpen($0) ? nil : run.range } }
        for range in blocked { text[range].link = nil }
        return text
    }

    /// The instruction file to open in an editor: `SKILL.md` itself, or the Markdown file it links to.
    /// Nil when it resolves to anything else, because the system would open that with its own
    /// handler, which for a script or app means running it.
    public static func openableInstructions(_ file: URL) -> URL? {
        let resolved = file.resolvingSymlinksInPath()
        guard resolved.pathExtension.lowercased() == "md",
              (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        else { return nil }
        return resolved
    }
}
