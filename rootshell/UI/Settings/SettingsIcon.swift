//
//  SettingsIcon.swift
//  rootshell
//

import SwiftUI

struct SettingsIcon: View {
    let systemName: String
    // A selected row filled with the tint would swallow a tinted glyph.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 17))
            .foregroundStyle(prominence == .increased ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
            .frame(width: 28, height: 28)
            .accessibilityHidden(true)
    }
}
