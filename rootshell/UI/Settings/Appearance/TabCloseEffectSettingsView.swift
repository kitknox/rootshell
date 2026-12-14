import RootshellEffects
import SwiftUI

struct TabCloseEffectSettingsView: View {
    @Setting(Settings.Shaders.tabCloseEffect) private var effect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var preview: PreviewFrame?
    @State private var stripWidth: CGFloat = 168

    private struct PreviewFrame: Identifiable {
        let id = UUID()
        let effect: TabCloseEffect
        let image: CGImage
    }

    /// Laid out at the strip's real width, so the captured frame maps 1:1 to its pixels.
    private func sample(width: CGFloat) -> some View {
        TerminalSnippetView(colors: ThemeManager.shared.currentThemeInfo?.colors ?? .default,
                            compact: false, zoom: width / 168)
            .frame(width: width, height: width * 64 / 168)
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
                            sample(width: geometry.size.width)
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
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 }
                    .listRowInsets(EdgeInsets())
                    .themedRow()

                    Button {
                        let renderer = ImageRenderer(content: sample(width: stripWidth))
                        renderer.scale = displayScale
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
            guard let player = TabCloseMetalView(effect: effect, source: image, drawProhibited: { Ghostty.isSecureDrawProhibitedAtomic }) else {
                DispatchQueue.main.async { finished() }
                return UIView()
            }
            if effect == .blackHole || effect == .slime { player.successorFrame = { image } }
            player.onFinish = finished
            return player
        }

        func updateUIView(_ view: UIView, context: Context) {}
    }
}
