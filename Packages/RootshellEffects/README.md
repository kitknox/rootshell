# RootshellEffects

This local Swift package renders the aquarium, aurora, butterflies, fireflies,
jellyfish, solar graph, theme gradients and tab-close animations. The app owns
effect selection, settings, terminal access and the weather, photo and video
integrations.

The host installs the power, scrolling and text-tracking callbacks in
`RootShellApp.init`. Each live creature simulation gets its own tracker.
Tab-close playback takes a separate thread-safe closure so the render thread
can stop drawing when secure input is active.

The app still compiles the Metal sources under `rootshell/Features/Effects`.
SwiftUI shaders and Metal renderers use the app's default library. Keep the
star catalog in the app bundle. Effect strings live in the package’s
`Resources/Localizable.xcstrings`. Use `String(localized: ..., bundle: .module)`
so lookups use the package bundle.

Run the package tests from this directory on an Apple silicon Mac.

```sh
xcodebuild -scheme RootshellEffects \
  -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' test
```

Use the app to check actual rendering, including keyboard resizing, scrolling,
text avoidance, and tab closing. The package tests exercise logic without an
app host or its shader library.
