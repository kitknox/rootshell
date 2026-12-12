import SwiftUI
import rootshellVNC

struct VNCDisplayPicker: View {
    @ObservedObject var pane: VNCPaneView
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetThemeColors) private var sheetThemeColors
    @State private var switchFailed = false

    private var session: VNCSession { pane.session }

    private var supportsPhysicalSelection: Bool {
        session.configuration.displaySizingMode == .remoteDisplay
            && session.configuration.videoQualityMode != .adaptive
    }

    private var layout: VNCDisplayLayout? {
        guard session.connectionState.isConnected, supportsPhysicalSelection else { return nil }
        var seen = Set<UInt32>()
        let displays = session.remoteDisplays.filter { seen.insert($0.id).inserted }
        guard !displays.isEmpty else { return nil }
        return VNCDisplayLayout(
            displays: displays.map { .init(id: $0.id, frame: $0.frame) },
            selectedID: session.selectedRemoteDisplayID)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let layout {
                    displayList(layout)
                        .task(id: session.hasPresentedStandardPicture ? layout : nil) {
                            await refresh(layout)
                        }
                } else {
                    ContentUnavailableView {
                        Label("Displays Unavailable", systemImage: "display.2")
                    } description: {
                        if !session.connectionState.isConnected {
                            Text("Wait for Screen Sharing to connect, then try again.")
                        } else if !supportsPhysicalSelection {
                            Text("To switch displays, choose Display → Connection Mode → Standard · Remote Display.")
                        } else {
                            Text("The remote computer hasn’t reported any displays.")
                        }
                    }
                    .background(sheetThemeColors?.background.ignoresSafeArea())
                }
            }
            .navigationTitle("Displays")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            .alert("Couldn’t Switch Displays", isPresented: $switchFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Check the connection and try again.")
            }
        }
    }

    private func displayList(_ layout: VNCDisplayLayout) -> some View {
        let showsCombined = layout.displays.count > 1 || layout.selectedID == nil
        return List {
            Section {
                ForEach(Array(layout.displays.enumerated()), id: \.element.id) { index, display in
                    row(id: display.id, selected: layout.selectedID == display.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            // The Mac announces IDs and bounds in primary-first
                            // order, without monitor model names.
                            (index == 0 ? Text("Main Display") : Text("Display \(index + 1)"))
                            Text(verbatim: "\(Int(display.frame.width)) × \(Int(display.frame.height))")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if showsCombined {
                    row(id: nil, selected: layout.selectedID == nil) {
                        Text(VNCConfiguration.DisplayMode.allDisplaysCombined.title)
                    }
                }
            } footer: {
                if showsCombined {
                    Text("Switching to or from All Displays briefly reconnects this session.")
                }
            }
        }
        .themedList()
    }

    private func row<Content: View>(
        id: UInt32?, selected: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        Button {
            choose(id)
        } label: {
            HStack(spacing: 12) {
                preview(id)
                content()
                    .font(.headline)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.primary)
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .themedRow()
    }

    private func preview(_ id: UInt32?) -> some View {
        Group {
            if let id, let image = pane.displayThumbnails[id] {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: id == nil ? "display.2" : "display")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 96, height: 64)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private func refresh(_ layout: VNCDisplayLayout) async {
        let endpoint = pane.snapshots.endpoint
        var fresh: [UInt32: CGImage] = [:]
        // A task with a nil ID still runs on appearance. Wait for the
        // first picture before reading the frame, even at the same size.
        if session.hasPresentedStandardPicture, case .image(let image)? = session.presentedFrame {
            fresh = await layout.thumbnails(from: image)
            guard session.hasPresentedStandardPicture else { return }
        }
        guard !Task.isCancelled, endpoint == pane.snapshots.endpoint, layout == self.layout,
              let previews = layout.updatedThumbnails(pane.displayThumbnails, adding: fresh) else { return }
        pane.displayThumbnails = previews
    }

    private func choose(_ id: UInt32?) {
        guard let layout else { return }
        var configuration = session.configuration
        let accepted: Bool
        switch layout.change(to: id, preferredID: configuration.preferredDisplayID) {
        case .none:
            accepted = true
        case .select(let id):
            accepted = session.selectRemoteDisplay(id: id)
        case .reconnect(let id):
            configuration.displayMode = id == nil ? .allDisplaysCombined : .oneDisplay
            configuration.preferredDisplayID = id
            accepted = session.reconnect(with: configuration)
        }
        if accepted { dismiss() } else { switchFailed = true }
    }
}
