import SwiftUI

struct TabCloseEffectSettingsView: View {
    @Setting(Settings.Shaders.tabCloseEffect) private var effect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var preview: PreviewFrame?

    private struct PreviewFrame: Identifiable {
        let id = UUID()
        let effect: TabCloseEffect
        let image: CGImage
    }

    private var sample: some View {
        TerminalSnippetView(colors: ThemeManager.shared.currentThemeInfo?.colors ?? .default, compact: false)
            .frame(width: 168, height: 64)
    }

    var body: some View {
        List {
            Section {
                Picker("Tab Close Effects", selection: $effect) {
                    ForEach(TabCloseEffect.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .themedRow()
            } footer: {
                if reduceMotion {
                    Text("Tab close effects are paused while Reduce Motion is on.")
                }
            }

            if effect != .off, !reduceMotion {
                Section {
                    GeometryReader { geometry in
                        ZStack {
                            sample.scaleEffect(geometry.size.width / 168)
                            if let preview {
                                PreviewPlayback(effect: preview.effect, image: preview.image) {
                                    if self.preview?.id == preview.id { self.preview = nil }
                                }
                                .id(preview.id)
                            }
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .accessibilityHidden(true)
                    }
                    .aspectRatio(168.0 / 64.0, contentMode: .fit)
                    .listRowInsets(EdgeInsets())
                    .themedRow()

                    Button {
                        let renderer = ImageRenderer(content: sample)
                        renderer.scale = max(3, displayScale)
                        if let image = renderer.cgImage {
                            preview = PreviewFrame(effect: effect, image: image)
                        }
                    } label: {
                        Label("Preview Effect", systemImage: "play.fill")
                    }
                    .themedRow()
                }
            }
        }
        .onChange(of: effect) { preview = nil }
        .themedList()
        .navigationTitle("Tab Close Effects")
        .navigationBarTitleDisplayMode(.inline)
    }

    private struct PreviewPlayback: UIViewRepresentable {
        let effect: TabCloseEffect
        let image: CGImage
        let finished: () -> Void

        func makeUIView(context: Context) -> UIView {
            guard let player = TabCloseMetalView(effect: effect, source: image) else {
                DispatchQueue.main.async { finished() }
                return UIView()
            }
            if effect == .blackHole { player.successorFrame = { image } }
            player.onFinish = finished
            return player
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }
}
