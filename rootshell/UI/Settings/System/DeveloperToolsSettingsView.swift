#if ENABLE_DEVTOOLS && os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI

struct DeveloperToolsSettingsView: View {
    @State private var catalog: [String: WasmPackage] = [:]
    @State private var installed: [WasmTool: WasmPackage] = [:]
    @State private var busy: WasmTool?
    @State private var failure: String?

    var body: some View {
        List {
            Section {
                ForEach(WasmTool.allCases, id: \.self) { tool in
                    let remote = catalog[tool.rawValue]
                    let local = installed[tool]
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(tool.command).font(.headline.monospaced())
                            Spacer()
                            if busy == tool {
                                ProgressView()
                            } else if tool.installed {
                                if let remote, remote.digest != local?.digest {
                                    Button("Update") { change(tool, remove: false) }
                                }
                                Button("Remove", role: .destructive) { change(tool, remove: true) }
                            } else {
                                Button("Install") { change(tool, remove: false) }
                                    .disabled(remote == nil)
                            }
                        }
                        .buttonStyle(.borderless)
                        Text(tool.summary)
                        if let info = local ?? remote {
                            Text("v\(info.version) · \(Int64(info.size), format: .byteCount(style: .file))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(busy != nil)
                    .themedRow()
                }
            } footer: {
                #if CHINA_BUILD
                Text("Installed tools work offline in the local shell. Generated programs cannot run through this toolchain.")
                #else
                Text("Tools are shared by local shells and Merry. Once installed, they work offline. Generated programs cannot run through this toolchain.")
                #endif
            }
            if let failure { Text(failure).foregroundStyle(.secondary).themedRow() }
        }
        .themedList()
        .navigationTitle("Developer Tools")
        .task { await refresh() }
        .refreshable { await refresh() }
    }

    private func refresh() async {
        failure = nil
        installed = [:]
        for tool in WasmTool.allCases where tool.installed {
            do { installed[tool] = try await WasmToolchainManager.shared.info(tool) }
            catch { failure = error.localizedDescription }
        }
        do { catalog = try await WasmToolchainManager.shared.available() }
        catch { failure = "Catalog unavailable. Installed tools still work offline. " + error.localizedDescription }
    }

    private func change(_ tool: WasmTool, remove: Bool) {
        busy = tool
        Task {
            defer { busy = nil }
            do {
                _ = try await WasmToolRunner.manage([remove ? "remove" : "install", tool.rawValue])
                await refresh()
            } catch { failure = error.localizedDescription }
        }
    }
}
#endif
