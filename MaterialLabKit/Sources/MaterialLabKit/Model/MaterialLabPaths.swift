// Licensed under the Apache License 2.0 (LICENSE, NOTICE).
import Foundation

/// Where MaterialLabKit keeps user-installed models and imported HDRIs: Application Support/Material Lab (inside the
/// container for sandboxed hosts).
public enum MaterialLabPaths {
    public static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Material Lab", isDirectory: true)
    }
}
