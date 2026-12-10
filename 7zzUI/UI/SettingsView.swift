//
//  SettingsView.swift
//  7zzUI
//

import AppKit
import FinderSync
import SevenZipKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isApplying = false
    @State private var refusal: String?
    @State private var handlers = SettingsView.currentHandlers()
    @State private var picked = Set(SettingsView.currentHandlers().filter { $0.value.isOurs }.keys)
    @State private var finderChecks: [PermissionCheck] = []
    @State private var folderChecks: [PermissionCheck] = []
    @State private var confirmsForgetAll = false

    var body: some View {
        @Bindable var preferences = model.preferences

        // Tabs, as in every Mac app's settings window: one page of eight
        // sections read as a long form rather than as settings, and the
        // toolbar tabs are what the system draws for a Settings scene.
        TabView {
            general(preferences: $preferences)
                .tabItem { Label("General", systemImage: "gearshape") }
            extracting(preferences: $preferences)
                .tabItem { Label("Extract", systemImage: "arrow.down.doc") }
            compressing(preferences: $preferences)
                .tabItem { Label("Compress", systemImage: "doc.zipper") }
            passwords(preferences: $preferences)
                .tabItem { Label("Passwords", systemImage: "key") }
            finderMenu(preferences: $preferences)
                .tabItem { Label("Finder Menu", systemImage: "contextualmenu.and.cursorarrow") }
            permissions()
                .tabItem { Label("Permissions", systemImage: "hand.raised") }
        }
        .frame(width: 500)
        .onAppear(perform: refreshPermissions)
        // Asked again whenever the app comes back to the front: these switches
        // live in System Settings, and that is where the person just was.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Another app may have taken a type back while we were away; a
            // table the person has not touched follows, an edited one stays.
            let untouched = picked == alreadyOurs
            handlers = Self.currentHandlers()
            if untouched { picked = alreadyOurs }
            refreshPermissions()
        }
    }

    private func general(preferences: Bindable<Preferences>) -> some View {
        Form {
            Section {
                // A menu row like the pickers below it: a segmented control
                // in a grouped form never filled its row and left a gap.
                Picker("Appearance", selection: preferences.appearance) {
                    ForEach(AppearanceChoice.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
            }

            Section {
                formatsTable
            } header: {
                Text("Open archives with")
            } footer: {
                Text(
                    "macOS asks you to confirm each archive type separately. Unticked formats go back to the app that opened them before."
                )
            }

            Section {
                Picker("Open from Finder", selection: preferences.openAction) {
                    ForEach(OpenAction.allCases) { action in
                        Text(action.title).tag(action)
                    }
                }
            } header: {
                Text("Opening")
            } footer: {
                Text(
                    "Items dropped on the window are gathered to extract or compress. File › Open… always shows contents."
                )
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private struct Handler {
        let isOurs: Bool
        let name: String?
    }

    private static func currentHandlers() -> [String: Handler] {
        Dictionary(
            uniqueKeysWithValues: DefaultArchiveApp.allFormats.map {
                ($0.id, Handler(isOurs: DefaultArchiveApp.isDefault($0), name: DefaultArchiveApp.handlerName(for: $0)))
            })
    }

    /// Formats 7zzUI opens now. The table starts from these and the person
    /// ticks or unticks; nothing changes until Apply, because every change
    /// costs a system confirmation.
    private var alreadyOurs: Set<String> {
        Set(handlers.filter { $0.value.isOurs }.keys)
    }

    private var formatsTable: some View {
        let alternatingColors = NSColor.alternatingContentBackgroundColors
        let formats = Array(DefaultArchiveApp.allFormats.enumerated())
        return VStack(alignment: .leading, spacing: 12) {
            // Form(.grouped) disables scrolling on any nested Table on macOS even
            // with .scrollDisabled(false), so we render the table inside a
            // ScrollView that reliably keeps its vertical scroller.
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Color.clear.frame(width: 24, height: 1)
                    Divider().frame(height: 14)
                    Text("Format")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider().frame(height: 14)
                    Text("Extensions")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 170, alignment: .leading)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color(nsColor: .controlBackgroundColor))

                Divider()

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(formats, id: \.element.id) { index, format in
                            HStack(spacing: 8) {
                                Toggle(
                                    format.name,
                                    isOn: Binding(
                                        get: { picked.contains(format.id) },
                                        set: { on in
                                            if on { picked.insert(format.id) } else { picked.remove(format.id) }
                                        }
                                    )
                                )
                                .labelsHidden()
                                .disabled(isApplying)
                                .frame(width: 24, alignment: .center)

                                Text(format.name)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                Text(format.extensions)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(width: 170, alignment: .leading)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(nsColor: alternatingColors[index % alternatingColors.count]))
                        }
                    }
                }
                .scrollDisabled(false)
                .scrollIndicators(.visible)
            }
            .frame(height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            if let refusal {
                Label(refusal, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            HStack {
                Button("Select All") { picked = Set(DefaultArchiveApp.allFormats.map(\.id)) }
                    .disabled(isApplying)
                Button("Deselect All") { picked = [] }
                    .disabled(isApplying)
                Spacer()
                Button("Apply") { applyPicked() }
                    .disabled(picked == alreadyOurs || isApplying)
            }
        }
    }

    private func applyPicked() {
        let formats = DefaultArchiveApp.allFormats
        let take = formats.filter { picked.contains($0.id) && !alreadyOurs.contains($0.id) }
        let give = formats.filter { !picked.contains($0.id) && alreadyOurs.contains($0.id) }
        isApplying = true
        Task {
            var refused: [UTType] = []
            for format in take { refused += await DefaultArchiveApp.makeDefault(format) }
            for format in give { refused += await DefaultArchiveApp.release(format) }
            handlers = Self.currentHandlers()
            picked = alreadyOurs
            isApplying = false
            if !refused.isEmpty {
                let names = refused.map { $0.preferredFilenameExtension.map { ".\($0)" } ?? $0.identifier }
                refusal = String(
                    localized: "macOS did not let 7zzUI change these: \(names.formatted(.list(type: .and))).")
            } else {
                refusal = nil
            }
        }
    }

    private func extracting(preferences: Bindable<Preferences>) -> some View {
        Form {
            Section {
                Picker("Put files", selection: preferences.destinationPolicy) {
                    ForEach(DestinationPolicy.allCases) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                if preferences.wrappedValue.destinationPolicy == .fixedFolder {
                    LabeledContent("Folder") {
                        HStack(spacing: 8) {
                            Text(
                                preferences.wrappedValue.fixedDestination?.lastPathComponent
                                    ?? String(localized: "Not chosen")
                            )
                            .foregroundStyle(preferences.wrappedValue.fixedDestination == nil ? .secondary : .primary)
                            Button("Choose…") { chooseFixedFolder() }
                        }
                    }
                }
                Picker("If file exists", selection: preferences.overwritePolicy) {
                    ForEach(SZKOverwritePolicy.offered, id: \.rawValue) { policy in
                        Text(policy.title).tag(policy)
                    }
                }
                Toggle("Show in Finder", isOn: preferences.revealWhenDone)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func compressing(preferences: Bindable<Preferences>) -> some View {
        let excludes = preferences.wrappedValue.excludesSystemFiles
        let storesLinks = preferences.wrappedValue.storesSymbolicLinks
        return Form {
            Section {
                Toggle("Skip system files", isOn: preferences.excludesSystemFiles)
            }

            if excludes {
                Section {
                    // Label hidden: as a leading label it squeezed the names
                    // into a right-aligned column beside it.
                    TextField(
                        "Names",
                        text: Binding(
                            get: {
                                preferences.wrappedValue.excludedNames.joined(separator: ", ").replacingOccurrences(
                                    of: "\r", with: "\\r")
                            },
                            set: { preferences.wrappedValue.excludedNames = Self.names(from: $0) }),
                        axis: .vertical
                    )
                    .labelsHidden()
                    .disabled(isApplying)
                    .lineLimit(2...4)
                    HStack {
                        Spacer()
                        Button("Restore Defaults") {
                            preferences.wrappedValue.excludedNames = Preferences.defaultExcludedNames
                        }
                    }
                } header: {
                    Text("Skipped names")
                } footer: {
                    Text("Separate with commas. `*` and `?` work as in the Terminal.")
                }
            }

            Section {
                Toggle("Keep symbolic links", isOn: preferences.storesSymbolicLinks)
                Toggle("Keep hard links", isOn: preferences.storesHardLinks)
            } footer: {
                (storesLinks
                    ? Text("Links are stored as links.")
                    : Text("Links are replaced by what they point to."))
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func passwords(preferences: Bindable<Preferences>) -> some View {
        Form {
            Section {
                Toggle(
                    "Offer to save in Keychain",
                    isOn: preferences.offersKeychain)
            } footer: {
                Text(
                    "A password is saved only if you tick the box in the prompt. Turning this off also ignores saved passwords. They are tied to the archive's path, so moving the file forgets it."
                )
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func finderMenu(preferences: Bindable<Preferences>) -> some View {
        let menu = preferences.finderMenu
        func toggle(_ action: FinderAction) -> some View {
            Toggle(
                action.title,
                isOn: Binding(
                    get: { menu.wrappedValue.enabled.contains(action) },
                    set: { isOn in
                        if isOn {
                            menu.wrappedValue.enabled.insert(action)
                        } else {
                            menu.wrappedValue.enabled.remove(action)
                        }
                    }))
        }
        return Form {
            Section {
                ForEach(FinderAction.allCases.filter(\.needsArchives)) { toggle($0) }
            } header: {
                Text("For archives")
            }
            Section {
                ForEach(FinderAction.allCases.filter { !$0.needsArchives }) { toggle($0) }
            } header: {
                Text("For any file or folder")
            } footer: {
                Text(
                    "Add to 7z Archive and Add to Zip Archive compress at once, with the profile you used last and no password."
                )
            }
            Section {
                Toggle("Group the items under 7zzUI", isOn: menu.usesSubmenu)
            } footer: {
                Text(
                    "Changes show the next time you right-click in the Finder. Turn on 7zzUI's Finder extension in Permissions if the menu is missing."
                )
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        // Sized to its content, so a scroll bar can only be a few points
        // of rounding.
        .scrollDisabled(true)
    }

    private func permissions() -> some View {
        Form {
            Section("Finder") {
                ForEach(finderChecks) { permissionRow($0) }
            }
            Section {
                if folderChecks.isEmpty {
                    Text("No folders allowed yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(folderChecks) { permissionRow($0) }
                HStack {
                    Button("Allow a Folder…") { allowFolder() }
                    Spacer()
                    Button("Forget All Folders", role: .destructive) {
                        confirmsForgetAll = true
                    }
                    .disabled(FolderAccess.shared.grantedFolders.isEmpty)
                }
            } header: {
                Text("Folders")
            } footer: {
                Text(
                    "Folders protected by macOS itself, such as the Photos library, stay closed to every app whatever you allow here. 7zzUI skips them and says so."
                )
            }
        }
        .formStyle(.grouped)
        // Not sized to its content like the other tabs: the folder list grows
        // with every grant, and the window must not follow it.
        .frame(height: 440)
        .confirmationDialog("Forget all allowed folders?", isPresented: $confirmsForgetAll) {
            Button("Forget All Folders", role: .destructive) {
                FolderAccess.shared.forgetEverything()
                refreshPermissions()
            }
        } message: {
            Text("7zzUI will ask again the next time it needs to write to them.")
        }
    }

    private func permissionRow(_ check: PermissionCheck) -> some View {
        LabeledContent {
            switch check.action {
            case .manageFinderExtension:
                Button(check.status == .ok ? "Manage…" : "Turn On…") {
                    FIFinderSyncController.showExtensionManagementInterface()
                }
                .controlSize(.small)
            case .forget(let folder):
                Button("Remove", role: .destructive) {
                    FolderAccess.shared.forget(folder)
                    refreshPermissions()
                }
                .controlSize(.small)
            case nil:
                EmptyView()
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Healthy rows stay quiet; only problems get an icon. The fixed
                // slot keeps titles aligned either way.
                Image(systemName: symbol(check.status))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint(check.status))
                    .opacity(check.status == .ok ? 0 : 1)
                    .frame(width: 20)
                    .accessibilityLabel(statusLabel(check.status))
                VStack(alignment: .leading, spacing: 2) {
                    Text(check.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(check.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func refreshPermissions() {
        finderChecks = PermissionReport.finderChecks()
        folderChecks = PermissionReport.folderChecks()
    }

    private func allowFolder() {
        Task {
            _ = await model.askWritableFolder(
                message: String(
                    localized:
                        "Choose a folder 7zzUI may use without asking. Everything inside it is included: your home folder covers almost everything."
                ),
                suggesting: PermissionReport.realHome)
            refreshPermissions()
        }
    }

    private func symbol(_ status: PermissionCheck.Status) -> String {
        switch status {
        case .ok: "checkmark.circle"
        case .warning: "exclamationmark.triangle.fill"
        case .problem: "xmark.octagon.fill"
        }
    }

    private func tint(_ status: PermissionCheck.Status) -> Color {
        switch status {
        case .ok: .green
        case .warning: .orange
        case .problem: .red
        }
    }

    private func statusLabel(_ status: PermissionCheck.Status) -> String {
        switch status {
        case .ok: String(localized: "OK")
        case .warning: String(localized: "Needs attention")
        case .problem: String(localized: "Not working")
        }
    }

    /// `a, b ,, c` → `["a", "b", "c"]`. `Icon\r`, the Finder's custom icon
    /// file, is written as `Icon\r` here and stored with its real carriage
    /// return.
    static func names(from text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\r", with: "\r") }
            .filter { !$0.isEmpty }
    }

    private func chooseFixedFolder() {
        Task {
            if let folder = await model.askWritableFolder(
                message: String(localized: "Choose the folder extractions should go into."), suggesting: nil)
            {
                model.preferences.fixedDestination = folder
            }
        }
    }
}

#if DEBUG
    #Preview {
        let prefs = Preferences(defaults: UserDefaults(suiteName: "Preview-\(UUID().uuidString)")!)
        return SettingsView()
            .environment(AppModel(preferences: prefs))
    }
#endif
