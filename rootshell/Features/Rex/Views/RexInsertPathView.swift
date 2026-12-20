//
//  RexInsertPathView.swift
//  rootshell
//
//  Browses the folders of a Rex terminal's machine and types the chosen
//  file's or folder's path at the cursor. It starts in the folder of the
//  terminal's foreground program; recent choices are kept per server.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI

struct RexInsertPathView: View {
    let controller: RexController
    let sessionID: String
    let blockID: String
    let onPick: (String) -> Void
    let onCancel: () -> Void

    /// Empty lists the foreground program's folder.
    @State private var path = ""
    @State private var listing: RexListDirResult?
    @State private var failure: String?
    @State private var showsFiles = true
    @State private var filter = ""
    @State private var recents: [String] = []

    private static let recentLimit = 15

    private var recentsKey: String { "rex.insertPath.recents." + controller.endpoint.storeKey }

    var body: some View {
        NavigationStack {
            List {
                if path.isEmpty, filter.isEmpty, !recents.isEmpty {
                    Section("Recent") {
                        ForEach(recents, id: \.self) { recent in
                            Button { pick(recent) } label: {
                                Label(recent, systemImage: "clock")
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                            .themedRow()
                        }
                    }
                }
                Section {
                    if let listing {
                        if listing.path != "/" {
                            Button { open(parent(of: listing.path)) } label: {
                                Label("Enclosing Folder", systemImage: "arrow.turn.left.up")
                            }
                            .themedRow()
                        }
                        ForEach(entries(of: listing), id: \.name) { entry in
                            row(entry, in: listing.path)
                        }
                    } else if failure == nil {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                } header: {
                    Text(listing?.path ?? "")
                        .textCase(nil)
                        .lineLimit(1)
                        .truncationMode(.head)
                } footer: {
                    if let failure {
                        Text(failure)
                    } else if listing?.truncated == true {
                        Text("Some entries aren't shown. Type the start of a name to find it.")
                    }
                }
            }
            .themedList()
            .searchable(text: $filter, prompt: Text("Filter"))
            .navigationTitle("Insert Path")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .primaryAction) {
                    MenuWithIcons {
                        Toggle("Show Files", isOn: $showsFiles)
                        if let home = listing?.home, !home.isEmpty {
                            Button { open(home) } label: { Label("Home", systemImage: "house") }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Insert Folder") {
                        if let current = listing?.path { pick(current) }
                    }
                    .disabled(listing?.status != "ok")
                }
            }
            .task(id: path) { await load() }
        }
        .onAppear {
            recents = UserDefaults.standard.stringArray(forKey: recentsKey) ?? []
        }
    }

    @ViewBuilder
    private func row(_ entry: RexListDirResult.Entry, in folder: String) -> some View {
        let full = join(folder, entry.name)
        if entry.isDirectory {
            Button { open(full) } label: {
                HStack {
                    Label(entry.name, systemImage: entry.symlink == true ? "folder.badge.questionmark" : "folder")
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
            .swipeActions {
                Button("Insert") { pick(full) }.tint(.accentColor)
            }
            .contextMenu {
                Button("Insert Path") { pick(full) }
            }
            .themedRow()
        } else {
            Button { pick(full) } label: {
                Label(entry.name, systemImage: entry.symlink == true ? "doc.badge.arrow.up" : "doc")
            }
            .themedRow()
        }
    }

    /// Folders first, then files, by name; hidden ones only when the filter
    /// starts with a dot.
    private func entries(of listing: RexListDirResult) -> [RexListDirResult.Entry] {
        let needle = filter.trimmingCharacters(in: .whitespaces)
        return (listing.entries ?? [])
            .filter { showsFiles || $0.isDirectory }
            .filter { !$0.name.hasPrefix(".") || needle.hasPrefix(".") }
            .filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    private func load() async {
        failure = nil
        do {
            let result = try await controller.fileTransfer().listDirectory(path, sessionID: sessionID, blockID: blockID)
            listing = result
            switch result.status {
            case "ok": break
            case "missing": failure = String(localized: "This folder no longer exists.")
            case "denied": failure = String(localized: "The server isn't allowed to read this folder.")
            default: failure = String(localized: "This isn't a folder.")
            }
        } catch {
            failure = RexFileTransfer.describe(error)
        }
    }

    private func open(_ folder: String) {
        filter = ""
        path = folder
    }

    private func pick(_ chosen: String) {
        var list = recents.filter { $0 != chosen }
        list.insert(chosen, at: 0)
        UserDefaults.standard.set(Array(list.prefix(Self.recentLimit)), forKey: recentsKey)
        onPick(chosen)
    }

    private func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    private func parent(of folder: String) -> String {
        let parent = (folder as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }
}
