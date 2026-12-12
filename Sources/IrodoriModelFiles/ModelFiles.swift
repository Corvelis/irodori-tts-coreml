import Foundation
import CryptoKit

package struct ModelFilePathError: LocalizedError {
    package let message: String
    package var errorDescription: String? { message }
}

package enum ModelFiles {
    package static func components(of path: String) throws -> [Substring] {
        let pieces = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.contains("\\"), !path.contains(":"),
              pieces.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ModelFilePathError(message: "Unsafe model path: \(path)")
        }
        return pieces
    }

    package static func safeURL(_ path: String, under root: URL) throws -> URL {
        let pieces = try components(of: path)
        // Resolve the existing root once. Foundation can resolve /private/tmp
        // to /tmp for an existing directory but leave a missing child unresolved.
        // Appending validated components to the same root avoids that mismatch.
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let target = resolvedRoot.appendingPathComponent(path)
        var current = resolvedRoot
        for piece in pieces {
            current.appendPathComponent(String(piece))
            let attributes = try? FileManager.default.attributesOfItem(atPath: current.path)
            if attributes?[.type] as? FileAttributeType == .typeSymbolicLink {
                throw ModelFilePathError(message: "Model files must not be symbolic links: \(path)")
            }
        }
        let prefix = resolvedRoot.path.hasSuffix("/") ? resolvedRoot.path : resolvedRoot.path + "/"
        guard target.path.hasPrefix(prefix) else {
            throw ModelFilePathError(message: "Model path leaves its directory: \(path)")
        }
        return target
    }

    package static func checksum(_ url: URL, checkingCancellation: Bool = false) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        // FileHandle can create autoreleased Foundation buffers. Drain each
        // chunk so verifying multi-gigabyte bundles does not retain them all.
        while try autoreleasepool(invoking: {
            if checkingCancellation { try Task.checkCancellation() }
            guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
