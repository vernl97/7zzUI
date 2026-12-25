//
//  SettingsPane.swift
//  7zzUI
//
//  The layout every Settings tab shares, after Safari's: right-aligned
//  labels with a colon, controls beside them, the whole form centred, and
//  a window as tall as the tab needs.
//

import SwiftUI

enum SettingsMetrics {
    /// The same in every tab, so switching changes only the window's height.
    /// Wide enough for all tabs in every language: SwiftUI gives a tab that
    /// lands in the toolbar's » menu no action, so it cannot be opened there.
    static let width: CGFloat = 720
    static let margin: CGFloat = 20
    /// Captions wrap here instead of widening the form.
    static let captionWidth: CGFloat = 320
    /// From a checkbox's edge to its title.
    static let checkboxIndent: CGFloat = 20
}

/// A tab made of labelled controls.
struct SettingsForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Form { content }
            .formStyle(.columns)
            .stretchesControls()
            .fixedSize()
            .frame(width: SettingsMetrics.width)
            .padding(.vertical, SettingsMetrics.margin)
    }
}

/// "Appearance:", with the colon each language wants (French puts a space
/// before it).
struct SettingsLabel: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View { text }

    var text: Text { Text("\(Text(title)):") }
}

/// The space between two groups of rows.
struct SettingsGap: View {
    var body: some View {
        Color.clear.frame(width: 0, height: 6)
    }
}

/// Small grey text under a checkbox, aligned with its title.
struct SettingsCaption: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: SettingsMetrics.captionWidth, alignment: .leading)
            .padding(.leading, SettingsMetrics.checkboxIndent)
    }
}

/// A bordered list across the tab: a title above, its buttons below.
struct SettingsListSection<Content: View, Buttons: View>: View {
    let title: Text
    let height: CGFloat
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            title
            content
                .frame(height: height)
            HStack(spacing: 8) { buttons }
        }
        .padding(.horizontal, SettingsMetrics.margin)
        .padding(.bottom, SettingsMetrics.margin)
        .frame(width: SettingsMetrics.width)
    }
}

/// The window's height, which folds open or closed when another tab shows.
/// SwiftUI swaps the tabs and jumps to the new size in one step; giving every
/// tab this one animated height makes the window follow it instead.
@Observable
final class SettingsHeight {
    private var measured: [SettingsTab: CGFloat] = [:]
    private var current: SettingsTab?
    /// Nil until the first tab has been measured: the window opens at its size.
    private(set) var height: CGFloat?

    func show(_ tab: SettingsTab, animation: Animation?) {
        current = tab
        settle(animation)
    }

    func measure(_ tab: SettingsTab, height: CGFloat, animation: Animation?) {
        measured[tab] = height
        settle(animation)
    }

    private func settle(_ animation: Animation?) {
        guard let current, let target = measured[current], target != height else { return }
        withAnimation(height == nil ? nil : animation) { height = target }
    }
}

enum SettingsTab: Hashable {
    case general, formats, extract, compress, jobs, passwords, finderMenu, permissions
}

extension View {
    func settingsTab(_ tab: SettingsTab, in height: SettingsHeight) -> some View {
        modifier(SettingsTabHeight(tab: tab, height: height))
    }
}

private struct SettingsTabHeight: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tab: SettingsTab
    let height: SettingsHeight

    private var animation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.25) }

    func body(content: Content) -> some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                height.measure(tab, height: $0, animation: animation)
            }
            .frame(height: height.height, alignment: .top)
            .clipped()
            .onAppear { height.show(tab, animation: animation) }
    }
}
