//
//  RexUploadSheet.swift
//  rootshell
//
//  Confirms files pasted or dropped on a Rex pane. The server picks where
//  they go and types their paths, so only the files are shown.
//
//  Copyright (c) 2026 Kit Knox / Rootshell LLC
//

import SwiftUI
import UniformTypeIdentifiers

struct RexUploadSheet: View {
    let files: [RexUploadSource]
    let server: String
    let onUpload: () -> Void
    let onCancel: () -> Void

    @State private var dontAskAgain = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(Array(files.enumerated()), id: \.offset) { _, file in
                        HStack(spacing: 12) {
                            Image(systemName: file.isDirectory ? "folder" : Self.symbol(for: file.name))
                                .foregroundStyle(.secondary)
                                .frame(width: 24)
                            Text(file.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Text(file.isDirectory ? String(localized: "Folder and contents") : ByteCountFormatter.string(fromByteCount: Int64(file.size), countStyle: .file))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .themedRow()
                    }
                } header: {
                    Text(files.count == 1 ? "File" : "Files")
                } footer: {
                    Text("\(server) keeps the files on the terminal's machine and types their paths into the terminal.")
                }

                Section {
                    Toggle("Don't ask again", isOn: $dontAskAgain)
                        .themedRow()
                } footer: {
                    Text("Change this in Settings → Connections → Uploads.")
                }
            }
            .themedList()
            .navigationTitle("Upload to Terminal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PanelBarButton.close("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    PanelBarButton.confirm("Upload") {
                        if dontAskAgain {
                            SettingsStore.shared.set(Settings.Transfer.attachmentUploadConfirm, false)
                        }
                        onUpload()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private static func symbol(for name: String) -> String {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        if type.conforms(to: .audiovisualContent) { return "film" }
        if type.conforms(to: .archive) { return "doc.zipper" }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) { return "doc.text" }
        return "doc"
    }
}
