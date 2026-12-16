import AppKit
import os

/// Temporarily manages the system's per-app switches. Journal ownership before
/// writing so normal quit or a later launch can restore interrupted changes.
@MainActor
final class PreferenceMenuBarVisibility: MenuBarVisibility {
    let requiresClockHover = false
    private static let log = Logger(subsystem: "au.ronny.Ellipsis", category: "visibilityPreferences")
    private static let folder = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter")
    private static let bookmarkKey = "menuBarPreferencesBookmark"

    private let store = SystemTrackedApplicationsStore()
    private let journalURL = URL.applicationSupportDirectory
        .appendingPathComponent(Bundle.main.bundleIdentifier ?? "au.ronny.Ellipsis")
        .appendingPathComponent("menu-bar-visibility.json")
    private var accessedFolder: URL?

    var hasAccess: Bool { accessedFolder != nil }
    var isActive: Bool { hasAccess }

    init() {
        guard let bookmark = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            try open(url)
            if stale { try saveBookmark(for: url) }
            try release()
        } catch {
            Self.log.error("Could not restore Menu Bar preferences: \(error.localizedDescription, privacy: .public)")
        }
    }

    func requestAccess() throws -> Bool {
        let picker = NSOpenPanel()
        picker.title = "Allow Access to Menu Bar Settings"
        picker.message = "Choose the Control Center folder so Ellipsis can temporarily change the menu bar switches for your selected apps."
        picker.prompt = "Allow Access"
        picker.directoryURL = Self.folder.deletingLastPathComponent()
        picker.nameFieldStringValue = Self.folder.lastPathComponent
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        NSApp.activate()
        guard picker.runModal() == .OK, let url = picker.url else { return false }
        try open(url)
        do {
            _ = try read().states()
            try saveBookmark(for: url)
            try release()
        } catch {
            accessedFolder?.stopAccessingSecurityScopedResource()
            accessedFolder = nil
            throw error
        }
        return true
    }

    private func open(_ url: URL) throws {
        guard url.standardizedFileURL.path == Self.folder.standardizedFileURL.path else {
            throw CocoaError(.fileReadInvalidFileName, userInfo: [
                NSLocalizedDescriptionKey: "Choose the group.com.apple.controlcenter folder."
            ])
        }
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        accessedFolder?.stopAccessingSecurityScopedResource()
        accessedFolder = url
    }

    private func saveBookmark(for url: URL) throws {
        let bookmark = try url.bookmarkData(options: .withSecurityScope)
        UserDefaults.standard.set(bookmark, forKey: Self.bookmarkKey)
    }

    private func read() throws -> TrackedApplicationsDocument {
        try TrackedApplicationsDocument(data: store.read())
    }

    private func loadJournal() throws -> Set<String> {
        do {
            return try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: journalURL))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    private func saveJournal(_ owners: Set<String>) throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(owners.sorted()).write(to: journalURL, options: .atomic)
    }

    func apply(hiddenBundleIdentifiers: Set<String>) throws {
        guard hasAccess else { return }
        let owned = try loadJournal()
        guard !hiddenBundleIdentifiers.isEmpty || !owned.isEmpty else { return }
        let document = try read()
        let states = try document.states()
        let ownID = Bundle.main.bundleIdentifier
        let ownOwner = try ownID.flatMap { try document.owner(for: $0) }
        let desired = try Set(hiddenBundleIdentifiers.compactMap { try document.owner(for: $0) })
            .filter { $0 != ownID && $0 != ownOwner }
        let hiding = desired.filter { states[$0] == true }
        let restoring = owned.subtracting(desired).filter { states[$0] == false }
        let changes = Dictionary(uniqueKeysWithValues:
            hiding.map { ($0, false) } + restoring.map { ($0, true) }
        )

        let pending = owned.union(hiding)
        if pending != owned { try saveJournal(pending) }
        if !changes.isEmpty {
            try store.write(document.settingAllowed(changes))
            let updated = try read().states()
            guard changes.allSatisfy({ updated[$0.key] == $0.value }) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "Could not verify the Menu Bar visibility changes."
                ])
            }
            Self.log.notice("Changed Menu Bar switches: hid \(hiding.count), revealed \(restoring.count)")
        }
        // Retain untracked owners so a temporarily missing app can be restored later.
        let remaining = pending.filter { desired.contains($0) || states[$0] == nil }
        if remaining != pending { try saveJournal(remaining) }
    }

    func waitUntilActivated() async {}

    func release() throws {
        try apply(hiddenBundleIdentifiers: [])
    }
}
