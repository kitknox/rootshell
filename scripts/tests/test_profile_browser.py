#!/usr/bin/env python3
"""Check profile browsing and tab selection without touching a user's profiles."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[2] / "rootshell/Features/Profiles"
model = (root / "ConnectionProfile.swift").read_text()
sessions = (root / "Views/ProfileSessionButton.swift").read_text()

# Use the app's search matcher, folder model, sort order, result builder and session lookup.
# Stand in for the profile store and UIKit windows with in-memory values.
source = r"""
import Foundation

struct Login {
    let host = "app.example"
    let username = "deploy"
    let port = 22
    var jumpChainDisplayName: String?
}
struct ConnectionProfile {
    let name: String
    let folderPath: String
    let tags: Set<String>
    var isAvailableOnCurrentPlatform = true
    var lastUsedAt: Date?
    var createdAt = Date()
    var useCount = 0

    var sshConfig = Login()
    let isSSHBased = true
    var displayString = ""
    var notes: String?

""" + model[model.index("    func matches(_ searchText:"):model.index("// MARK: - ProfileTag")] + r"""

let profiles = [
    ConnectionProfile(name: "API", folderPath: "Clients/East", tags: ["prod"]),
    ConnectionProfile(name: "API", folderPath: "Clients/West", tags: ["stage"],
                      sshConfig: Login(jumpChainDisplayName: "ops@bastion:2201")),
    ConnectionProfile(name: "Web", folderPath: "Clients/West/Subfolder", tags: ["stage"]),
    ConnectionProfile(name: "API", folderPath: "Clients/West-2", tags: ["stage"], isAvailableOnCurrentPlatform: false),
    ConnectionProfile(name: "Shell", folderPath: "", tags: [])
]
func browse(_ query: String, tags: Set<String> = [], folder: String = "", all: Bool = false) -> ProfileBrowseResults {
    ProfileBrowseResults(profiles, in: folder, query: query, tags: tags, showAllPlatforms: all, order: .name)
}
let root = browse("")
precondition(root.profiles.map(\.name) == ["Shell"])
precondition(root.folders == [ProfileFolder(path: "Clients", totalProfileCount: 3)])
precondition(browse("", folder: "Clients").folders.map(\.name) == ["East", "West"])
precondition(browse("api", tags: ["stage"]).profiles.map(\.folderPath) == ["Clients/West"])
precondition(browse("API", tags: ["stage", "prod"]).profiles.count == 2)
precondition(browse("deploy@app.example:22", tags: ["prod"]).profiles.map(\.folderPath) == ["Clients/East"])
precondition(browse("ops@bastion", tags: ["stage"]).profiles.map(\.folderPath) == ["Clients/West"])
precondition(browse("ops@bastion", tags: ["prod"]).profiles.isEmpty)
precondition(browse("api", tags: ["stage"], all: true).profiles.count == 2)
precondition(browse("east", tags: ["stage"]).folders.isEmpty)
precondition(browse("Clients/W", tags: ["stage"]).folders.first?.totalProfileCount == 2)
precondition(browse("", tags: ["stage"], folder: "Clients/West", all: true).profiles.map(\.name) == ["API", "Web"])
print("PASS: tag + text intersection, nested folder counts, platform scope and sorting")

struct Pane {
    let uuid = UUID()
    let owner: UUID?
}
struct Tab {
    let id = UUID()
    let splitTree: [Pane]
    var isHiddenTmuxWindow = false
    var owningGatewayTerminalUUID: UUID?
    var rexGatewayUUID: UUID?
    var focusedPane: Pane?
    var menuTitleSnapshot = "Same title"
}
struct Model {
    var tabs: [Tab]
    var visibleTabs: [Tab] { tabs.filter { !$0.isHiddenTmuxWindow } }
    func visibleIndex(of id: UUID) -> Int? { visibleTabs.firstIndex { $0.id == id } }
}
enum TmuxWindowRegistry {
    static var windows: [(windowId: String, model: Model)] = []
    static func allWindows() -> [(windowId: String, model: Model)] { windows }
}
enum WindowSessionCensus { static func profileID(for pane: Pane) -> UUID? { pane.owner } }
enum PushNotificationRouter {
    struct Resolved: Equatable { let windowId: String; let tabID: UUID; let surfaceID: UUID }
}
""" + sessions[sessions.index("struct ProfileSession:"):sessions.index("struct ProfileSessionButton:")] + r"""
let profile = UUID()
let first = Pane(owner: profile), second = Pane(owner: profile), third = Pane(owner: profile)
let split = Tab(splitTree: [first, Pane(owner: UUID()), second])
let other = Tab(splitTree: [third])
TmuxWindowRegistry.windows = [("a", Model(tabs: [split])), ("b", Model(tabs: [other]))]
let choices = ProfileSession.open(for: profile)
precondition(choices.map(\.target.surfaceID) == [first.uuid, second.uuid, third.uuid])
precondition(Set(choices.map(\.title)).count == 3)
precondition(choices.last?.target == .init(windowId: "b", tabID: other.id, surfaceID: third.uuid))
precondition(ProfileSession.open(for: UUID()).isEmpty)

let gateway = Tab(splitTree: [first], isHiddenTmuxWindow: true)
let projected = Pane(owner: nil)
let window = Tab(splitTree: [projected], owningGatewayTerminalUUID: first.uuid)
TmuxWindowRegistry.windows = [("b", Model(tabs: [gateway, window]))]
let moved = ProfileSession.open(for: profile)
precondition(moved.map(\.id) == [first.uuid])
precondition(moved.first?.target == .init(windowId: "b", tabID: window.id, surfaceID: projected.uuid))
TmuxWindowRegistry.windows = []
precondition(ProfileSession.open(for: profile).isEmpty)
print("PASS: profile identity, splits, multiple windows, hidden gateway and closed sessions")
"""

with tempfile.TemporaryDirectory() as tmp:
    test = Path(tmp) / "main.swift"
    test.write_text(source)
    program = Path(tmp) / "test"
    subprocess.run(["swiftc", root / "ProfileSortOrder.swift", root / "ProfileBrowseResults.swift",
                    test, "-o", program], check=True)
    subprocess.run([program], check=True)
