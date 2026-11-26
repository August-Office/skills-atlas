import Foundation

/// Reads one file inside a package without following a link at any step below the package root.
/// The root may itself be reached through links (a linked install, /var → /private/var); a subfolder
/// or file swapped for a link after a scan can't redirect the read.
public enum PackageFileReader {
    public enum Failure: Error, Equatable {
        case notFound, notRegular, tooLarge(Int64)
    }

    /// The file's bytes. Refuses absolute paths, `..`, links, FIFOs and anything over `limit` bytes.
    public static func read(root: URL, path: String, limit: Int) throws -> Data {
        let (handle, size) = try openRegularFile(root: root, path: path)
        guard size <= limit else { throw Failure.tooLarge(size) }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw Failure.tooLarge(Int64(data.count)) }
        return data
    }

    static func openRegularFile(root: URL, path: String) throws -> (FileHandle, Int64) {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { throw Failure.notFound }
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { throw Failure.notFound }
        defer { close(folder) }
        // O_NONBLOCK keeps a swapped-in FIFO from hanging the read.
        let descriptor = openat(folder, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw errno == ELOOP ? Failure.notRegular : Failure.notFound }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw Failure.notRegular }
        return (handle, Int64(info.st_size))
    }

    /// Whether `folder/SKILL.md` is a regular file, not a link to one.
    public static func hasRegularManifest(_ folder: URL) -> Bool {
        var info = stat()
        return lstat(folder.appending(path: "SKILL.md").path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }
}
