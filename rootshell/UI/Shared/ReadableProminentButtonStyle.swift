//
//  ReadableProminentButtonStyle.swift
//  rootshell
//

import SwiftUI

extension EnvironmentValues {
    /// The accent `themeTint(_:)` applied; nil means the system accent. SwiftUI
    /// has no way to read `.tint` back, and it doesn't reach `Color.accentColor`.
    @Entry var themeTint: Color?
}

extension View {
    /// `.tint` for a theme accent, readable by views that draw on top of it.
    func themeTint(_ color: Color?) -> some View {
        environment(\.themeTint, color).tint(color)
    }

    /// White or black, whichever reads on a shape filled with the theme tint.
    func inkOnTint() -> some View { modifier(InkOnTint()) }
}

private struct InkOnTint: ViewModifier {
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        content.foregroundStyle(ThemeContrast.buttonInk(on: environment.themeTint, in: environment))
    }
}

/// `.borderedProminent` whose label stays readable on its fill. The system
/// label is always white, which washes out on pale theme accents. Pass a tint
/// here instead of adding `.tint` to the button, so the label can follow it.
///
/// Toolbar buttons keep `.borderedProminent`: the bar restyles that one itself.
struct ReadableProminentButtonStyle: PrimitiveButtonStyle {
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        Prominent(configuration: configuration, tint: tint)
    }

    private struct Prominent: View {
        let configuration: Configuration
        let tint: Color?
        @Environment(\.self) private var environment

        var body: some View {
            let fill = tint ?? environment.themeTint
            let ink = environment.isEnabled
                ? ThemeContrast.buttonInk(on: fill, in: environment)
                : environment.themeLabels?.secondary ?? .secondary
            Button(role: configuration.role, action: configuration.trigger) {
                configuration.label.foregroundStyle(ink)
            }
            .buttonStyle(.borderedProminent)
            .tint(fill)
        }
    }
}

extension PrimitiveButtonStyle where Self == ReadableProminentButtonStyle {
    static var readableProminent: ReadableProminentButtonStyle { .init() }
    static func readableProminent(tint: Color) -> ReadableProminentButtonStyle { .init(tint: tint) }
}
