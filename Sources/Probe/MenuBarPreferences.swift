import AppKit
import CoreFoundation

/// Read-only diagnostic for a potential per-app hiding backend.
@MainActor
enum MenuBarPreferences {
    static let container = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Group Containers/group.com.apple.controlcenter")

    struct Snapshot: Encodable {
        let operatingSystem: String
        let trackedAppCount: Int
        let requestedApps: [String: Bool]
    }

    static func inspect(bundleIDs: [String], requestAccess: Bool) throws -> Snapshot {
        let folder = try requestAccess ? chooseFolder() : container
        let accessing = requestAccess && folder.startAccessingSecurityScopedResource()
        defer {
            if accessing { folder.stopAccessingSecurityScopedResource() }
        }

        typealias CopyPreference = @convention(c) (
            CFString, CFString, CFString, CFString, CFString
        ) -> Unmanaged<CFPropertyList>?
        guard let framework = dlopen(
            "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation", RTLD_NOW
        ) else {
            throw ProbeError(description: "Could not open CoreFoundation")
        }
        defer { dlclose(framework) }
        guard let symbol = dlsym(framework, "_CFPreferencesCopyValueWithContainer") else {
            throw ProbeError(description: "Container-aware preferences are unavailable")
        }
        let copyPreference = unsafeBitCast(symbol, to: CopyPreference.self)
        let data: Data
        if let stored = copyPreference(
            "trackedApplications" as CFString, "group.com.apple.controlcenter" as CFString,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost, folder.path as CFString
        )?.takeRetainedValue() as? Data {
            data = stored
        } else {
            // CFPreferences can return nil for both absent data and denied access.
            let file = folder.appendingPathComponent("Library/Preferences/group.com.apple.controlcenter.plist")
            let contents = try Data(contentsOf: file)
            let preferences = try PropertyListSerialization.propertyList(from: contents, format: nil)
            guard let stored = (preferences as? [String: Any])?["trackedApplications"] as? Data else {
                throw ProbeError(description: "The trackedApplications preference is missing or is not data")
            }
            data = stored
        }

        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        guard let entries = plist as? [Any], entries.count.isMultiple(of: 2) else {
            throw ProbeError(description: "Unexpected trackedApplications format")
        }
        var states: [String: Bool] = [:]
        for index in stride(from: 0, to: entries.count, by: 2) {
            guard let key = entries[index] as? [String: Any],
                  let bundle = key["bundle"] as? [String: Any],
                  let identifier = bundle["_0"] as? String else { continue }
            guard let value = entries[index + 1] as? [String: Any],
                  let allowed = value["isAllowed"] as? NSNumber,
                  CFGetTypeID(allowed) == CFBooleanGetTypeID(),
                  states.updateValue(allowed.boolValue, forKey: identifier) == nil else {
                throw ProbeError(description: "Unexpected or duplicate visibility record for \(identifier)")
            }
        }
        let requested = Set(bundleIDs)
        return Snapshot(operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                        trackedAppCount: states.count,
                        requestedApps: states.filter { requested.contains($0.key) })
    }

    private static func chooseFolder() throws -> URL {
        NSApplication.shared.activate()
        let panel = NSOpenPanel()
        panel.title = "Read Menu Bar Preferences"
        panel.message = "Select group.com.apple.controlcenter to check whether its menu bar switches can be read."
        panel.prompt = "Read Preferences"
        panel.directoryURL = container.deletingLastPathComponent()
        panel.nameFieldStringValue = container.lastPathComponent
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { throw ProbeError(description: "Folder selection canceled") }
        guard let folder = panel.url, folder.standardizedFileURL == container.standardizedFileURL else {
            throw ProbeError(description: "Select only the group.com.apple.controlcenter folder")
        }
        return folder
    }
}
