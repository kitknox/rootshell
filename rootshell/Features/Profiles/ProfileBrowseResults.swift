import Foundation

/// Profiles and folders share one visibility rule, including the counts shown
/// next to folders. The keyboard and the list use the same ordering.
struct ProfileBrowseResults {
    let folders: [ProfileFolder]
    let profiles: [ConnectionProfile]

    init(_ all: [ConnectionProfile], in folder: String, query: String, tags: Set<String>,
         showAllPlatforms: Bool, order: ProfileSortOrder) {
        let visible = all.filter {
            (showAllPlatforms || $0.isAvailableOnCurrentPlatform)
                && (tags.isEmpty || !tags.isDisjoint(with: $0.tags))
        }
        let matches: [ConnectionProfile]
        if !query.isEmpty {
            matches = visible.filter { $0.matches(query) }
            folders = ProfileFolder.counted(in: matches).filter {
                let title = query.contains("/") ? $0.path : $0.name
                return title.localizedCaseInsensitiveContains(query)
            }
        } else if !tags.isEmpty {
            // Keep the tag filter when drilling into a matching folder.
            matches = visible.filter {
                folder.isEmpty || $0.folderPath == folder || $0.folderPath.hasPrefix(folder + "/")
            }
            folders = []
        } else {
            matches = visible.filter { $0.folderPath == folder }
            folders = ProfileFolder.counted(in: visible).filter { $0.parentPath == folder }
        }
        profiles = matches.sorted(by: order.compare)
    }
}

extension ProfileFolder {
    static func counted(in profiles: [ConnectionProfile]) -> [ProfileFolder] {
        var counts: [String: ProfileFolder] = [:]
        for profile in profiles {
            var path = profile.folderPath
            while !path.isEmpty {
                counts[path, default: ProfileFolder(path: path)].totalProfileCount += 1
                if path == profile.folderPath {
                    counts[path]?.profileCount += 1
                }
                guard let slash = path.lastIndex(of: "/") else { break }
                path = String(path[..<slash])
            }
        }
        return counts.values.sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
    }
}
