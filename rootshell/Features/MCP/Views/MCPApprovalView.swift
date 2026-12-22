//
//  MCPApprovalView.swift
//  rootshell
//
//  Overlay view for handling MCP approval requests
//  Self-contained to avoid type-checking complexity in MainView
//
//  Copyright (c) 2025 Kit Knox / Rootshell LLC
//

import SwiftUI
import os.log

/// Overlay view that handles MCP approval requests
/// Add this as an overlay on the root view of your app
struct MCPApprovalOverlay: View {
    private static let logger = Logger(subsystem: "com.rootshell", category: "MCPApprovalOverlay")

    /// The request this window's alert is showing. Buttons answer this one, never
    /// whatever has since moved to the front of the shared list.
    @State private var presentedRequest: MCPApprovalRequest?
    @State private var showAlert = false

    var body: some View {
        Color.clear
            .alert(alertTitle, isPresented: $showAlert, presenting: presentedRequest) { request in
                Button("Deny", role: .cancel) {
                    MCPServer.shared.answerApproval(id: request.id, approved: false)
                }
                Button(request.isConnectionApproval ? "Allow" : "Approve") {
                    MCPServer.shared.answerApproval(id: request.id, approved: true)
                }
                .keyboardShortcut(.defaultAction)
            } message: { request in
                Text(approvalMessage(for: request))
            }
            .onChange(of: MCPServer.shared.pendingApprovals.first?.id, initial: true) { oldID, newID in
                if oldID == newID || oldID == nil {
                    presentNextRequest()
                } else {
                    showAlert = false
                    // Delay slightly to allow SwiftUI's dismiss animation to complete
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        presentNextRequest()
                    }
                }
            }
    }

    private var alertTitle: String {
        guard let request = presentedRequest else { return "MCP Approval" }
        if request.isConnectionApproval {
            return "New MCP Connection"
        }
        return "MCP Tool Request"
    }

    private func presentNextRequest() {
        guard let request = MCPServer.shared.pendingApprovals.first else { return }
        Self.logger.info("Showing MCP approval request for tool: \(request.tool)")
        presentedRequest = request
        showAlert = true
    }

    private func approvalMessage(for request: MCPApprovalRequest) -> String {
        if request.isConnectionApproval {
            return "\"\(request.tool)\" wants to connect to your MCP server.\n\nThis will allow the AI tool to execute SSH commands and access cloud resources based on your security settings."
        } else {
            var message = "Session: \(request.sessionName)\n\nTool: \(request.tool)\nAction: \(request.action)"
            if !request.details.isEmpty {
                let detailLines = request.details.map { "\($0.key): \($0.value)" }
                message += "\n\n" + detailLines.joined(separator: "\n")
            }
            return message
        }
    }
}

#Preview {
    MCPApprovalOverlay()
}
