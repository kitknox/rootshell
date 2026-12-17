#if !os(visionOS) && !targetEnvironment(macCatalyst)
import SwiftUI

/// The keyboard's layouts: the default one, the ones its layout key steps
/// through with their order, and the rest to pick from. Which of them a
/// keyboard shows is its own state, changed with the layout key.
struct TerminalTouchKeyboardLayoutsView: View {
    @Setting(Settings.Keyboard.touchLayout) private var current
    @Setting(Settings.Keyboard.touchLayouts) private var stored
    @Setting(Settings.Keyboard.touchStatePerTab) private var statePerTab
    @State private var editMode = EditMode.inactive
    @State private var host = HostWindow()

    private typealias Layout = TerminalTouchKeyboardModel.Layout

    private var enabled: [Layout] { current.enabledLayouts(stored) }

    private var others: [Layout] {
        let enabled = enabled
        return Layout.allCases.filter { !enabled.contains($0) }
    }

    private var layoutLocked: Bool { SettingFileLock.isReadOnly(Settings.Keyboard.touchLayout.name) }
    private var listLocked: Bool { SettingFileLock.isReadOnly(Settings.Keyboard.touchLayouts.name) }

    /// Order and removal need two layouts and a list that can be written.
    private var canEdit: Bool { !listLocked && enabled.count > 1 }

    var body: some View {
        List {
            Section {
                ForEach(enabled, id: \.self) { layout in
                    Button {
                        makeDefault(layout)
                    } label: {
                        HStack {
                            if layout == current {
                                Text(layout.displayName)
                                    .settingRow(Settings.Keyboard.touchLayout)
                                Spacer()
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.tint)
                            } else {
                                Text(layout.displayName)
                                Spacer()
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    // A choice the config file would not keep is not offered here.
                    .disabled(layout != current && choice(layout).saved == nil)
                    .accessibilityAddTraits(layout == current ? .isSelected : [])
                    .deleteDisabled(!canRemove(layout))
                    .themedRow()
                }
                .onMove(perform: move)
                .onDelete(perform: remove)
                .moveDisabled(!canEdit)
            } header: {
                Text("Layouts")
                    .settingRow(Settings.Keyboard.touchLayouts)
            } footer: {
                if layoutLocked && listLocked {
                    Text("Managed by your config file. Enable write-back in Settings to edit.")
                } else if enabled.count > 1 {
                    // The layout key's choice is keyboard state, kept the way the page is.
                    if statePerTab {
                        Text("A new tab starts with the checked layout. The globe key beside 123 switches layouts in the current tab; long-press it to choose one. A layout with Latin letters always stays: commands need them.")
                    } else {
                        Text("A new window starts with the checked layout. The globe key beside 123 switches layouts in the current window; long-press it to choose one. A layout with Latin letters always stays: commands need them.")
                    }
                } else if !listLocked {
                    Text("Tap a layout to use it. Tap + to keep both and switch with the globe key.")
                }
            }

            if !listLocked, !others.isEmpty {
                Section {
                    ForEach(others, id: \.self) { layout in
                        HStack {
                            Button {
                                makeDefault(layout)
                            } label: {
                                Text(layout.displayName)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(layoutLocked)
                            Button {
                                stored = current.adding(layout, stored: stored)
                            } label: {
                                Image(systemName: "plus.circle.fill")
                                    .themedForeground(.green)
                                    .frame(width: 44, height: 30, alignment: .trailing)
                                    .contentShape(Rectangle())
                                    // Keeps the row as tall as the ones above.
                                    .padding(.vertical, -4)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Add \(layout.displayName)", comment: "Terminal keyboard layouts: adds a layout without switching to it"))
                        }
                        .themedRow()
                    }
                } header: {
                    Text("More Layouts")
                }
            }
        }
        .themedList()
        .navigationTitle("Keyboard Layouts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if canEdit { EditButton() }
            }
        }
        // Back to one layout there is nothing left to edit.
        .onChange(of: canEdit) { _, canEdit in
            if !canEdit { editMode = .inactive }
        }
        // Outside the toolbar, so its Edit button and the list share it.
        .environment(\.editMode, $editMode)
        .background(HostWindowFinder(host: host))
    }

    /// What picking `layout` does: it becomes the default, and joins the
    /// layouts the layout key steps through when there are any or it is in
    /// another script.
    private func choice(_ layout: Layout) -> Layout.Choice {
        current.choosing(layout, stored: stored, layoutLocked: layoutLocked, layoutsLocked: listLocked)
    }

    /// Tapping the default again shows it too, with nothing to save.
    private func makeDefault(_ layout: Layout) {
        let choice = choice(layout)
        guard layout == current || choice.saved == layout else { return }
        apply(choice, showingDefault: true)
    }

    /// The default layout leaves only when its setting can follow.
    private func canRemove(_ layout: Layout) -> Bool {
        !listLocked && !(layout == current && layoutLocked) && current.canRemove(layout, stored: stored)
    }

    private func move(from source: IndexSet, to destination: Int) {
        var layouts = enabled
        layouts.move(fromOffsets: source, toOffset: destination)
        stored = Layout.storedLayouts(layouts, keeping: stored)
    }

    private func remove(at offsets: IndexSet) {
        let enabled = enabled
        for layout in offsets.map({ enabled[$0] }) where canRemove(layout) {
            if let choice = current.removing(layout, stored: stored) { apply(choice) }
        }
    }

    /// Every change here goes through this. With a new default, the keyboard
    /// of this window drops the choice its layout key made, so the default
    /// shows on the way back; other tabs and windows keep theirs.
    private func apply(_ choice: Layout.Choice, showingDefault: Bool = false) {
        if let layouts = choice.savedLayouts { stored = layouts }
        if let layout = choice.saved { current = layout }
        guard showingDefault || choice.saved != nil, let window = host.window else { return }
        TerminalTouchKeyboardWindowState.resetLayoutChoice(in: window)
    }
}

/// The window Settings is shown in.
private final class HostWindow {
    weak var window: UIWindow?
}

private struct HostWindowFinder: UIViewRepresentable {
    let host: HostWindow

    func makeUIView(context: Context) -> Probe {
        let probe = Probe()
        probe.host = host
        probe.isUserInteractionEnabled = false
        return probe
    }

    func updateUIView(_ probe: Probe, context: Context) { probe.host = host }

    final class Probe: UIView {
        var host: HostWindow? { didSet { host?.window = window } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            host?.window = window
        }
    }
}
#endif
