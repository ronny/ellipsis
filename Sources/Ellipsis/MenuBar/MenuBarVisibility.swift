import AppKit

@MainActor
protocol MenuBarVisibility: AnyObject {
    var isActive: Bool { get }
    var requiresClockHover: Bool { get }
    func apply(hiddenBundleIdentifiers: Set<String>) throws
    func waitUntilActivated() async
    func release() throws
}
