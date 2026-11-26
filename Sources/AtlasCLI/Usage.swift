import AtlasCore

public enum Usage {
    /// Matches the `VERSION` file at the repository root; a test keeps them in step.
    public static let version = AtlasVersion.current
}
