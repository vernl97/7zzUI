import Foundation

/// Where extracted files go.
nonisolated enum DestinationPolicy: String, CaseIterable, Identifiable, Sendable {
    /// A folder alongside the archive.
    case besideArchive
    /// One folder for everything, chosen once.
    case fixedFolder
    /// Ask every time.
    case ask

    var id: String { rawValue }

    var title: String {
        switch self {
        case .besideArchive: String(localized: "Next to the archive")
        case .fixedFolder: String(localized: "A folder I choose")
        case .ask: String(localized: "Ask each time")
        }
    }
}

/// What opening an archive from the Finder does.
nonisolated enum OpenAction: String, CaseIterable, Identifiable, Sendable {
    case extract
    case browse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .extract: String(localized: "Extract it")
        case .browse: String(localized: "Show its contents")
        }
    }
}

/// Light, dark, or whatever the system is set to.
nonisolated enum AppearanceChoice: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "Same as the system")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
}
