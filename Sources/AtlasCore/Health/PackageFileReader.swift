import Foundation

/// Reads one file inside a package without following a link at any step below the package root.
/// The root may itself be reached through links (a linked install, /var → /private/var); a subfolder
/// or file swapped for a link after a scan can't redirect the read.
public enum PackageFileReader {
    public enum Failure: Error, Equatable {
        case notFound, notRegular, tooLarge(Int64)
    }

    /// The file's bytes. Refuses absolute paths, `..`, links, FIFOs and anything over `limit` bytes.
    /// For a cached location, pass its previously resolved root with `requirePhysicalPackage`.
    /// This also checks the manifest against the open folder before reading a supporting file.
    public static func read(root: URL, path: String, limit: Int, requirePhysicalPackage: Bool = false) throws -> Data {
        let (handle, size) = try openRegularFile(root: root, path: path, requirePhysicalPackage: requirePhysicalPackage)
        guard size <= limit else { throw Failure.tooLarge(size) }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Failure.tooLarge(Int64(data.count)) }
        return data
    }

    static func openRegularFile(root: URL, path: String, requirePhysicalPackage: Bool = false) throws -> (FileHandle, Int64) {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw Failure.notFound }
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.notFound }
        defer { close(folder) }
        if requirePhysicalPackage {
            // Foundation spells /private/var as /var on macOS. Compare the directory actually
            // opened using that same convention, then keep using this descriptor for the read.
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(folder, F_GETPATH, &buffer) == 0,
                  let physical = buffer.withUnsafeBufferPointer({ String(validatingCString: $0.baseAddress!) }),
                  URL(fileURLWithPath: physical).standardizedFileURL.path == root.standardizedFileURL.path else {
                throw Failure.notRegular
            }
        }
        if requirePhysicalPackage, path != "SKILL.md" {
            var manifest = stat()
            guard fstatat(folder, "SKILL.md", &manifest, AT_SYMLINK_NOFOLLOW) == 0,
                  manifest.st_mode & S_IFMT == S_IFREG else { throw Failure.notRegular }
        }
        // O_NONBLOCK keeps a swapped-in FIFO from hanging the read.
        let descriptor = openat(folder, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == ELOOP ? Failure.notRegular : Failure.notFound }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.notRegular }
        return (handle, Int64(info.st_size))
    }

    static let manifestLimit = 2_000_000

    static func manifestData(in folder: URL, requirePhysicalPackage: Bool = false) throws -> Data {
        do {
            return try read(root: folder, path: "SKILL.md", limit: manifestLimit, requirePhysicalPackage: requirePhysicalPackage)
        } catch {
            throw AtlasError("SKILL.md must be a readable regular file in the skill folder, under 2 MB.")
        }
    }

    /// Whether `folder/SKILL.md` is a regular file, not a link to one.
    public static func hasRegularManifest(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: "SKILL.md").path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
