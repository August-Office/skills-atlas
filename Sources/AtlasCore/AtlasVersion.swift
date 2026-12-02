/// The release version, matching the `VERSION` file at the repository root (a test keeps them in
/// step). The app reads its bundle version when it has one; this is for `swift run` and the CLI.
public enum AtlasVersion {
    public static let current = "0.2.0-beta.1"
}
