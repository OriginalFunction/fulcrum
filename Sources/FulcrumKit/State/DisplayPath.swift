import Foundation

extension String {
    /// A compact display path. Keep the original string for storage, tooltips,
    /// clipboard actions and filesystem access.
    public var abbreviatedPath: String {
        (self as NSString).abbreviatingWithTildeInPath
    }
}
