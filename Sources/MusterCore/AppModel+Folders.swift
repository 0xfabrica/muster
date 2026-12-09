import Foundation

/// Folders: the person's headings in the sidebar and what is filed under each.
extension AppModel {
    // MARK: Folders

    public var folders: [Folder] { rest.folders }

    public func folder(containing id: UUID) -> Folder? {
        rest.folders.first { $0.memberIDs.contains(id) }
    }

    /// A new folder at the foot of the list, with `memberID` moved into it when given.
    @discardableResult
    public func addFolder(name: String = "New folder", with memberID: UUID? = nil) -> Folder {
        var folder = Folder(name: name)
        if let memberID {
            unfile(memberID)
            folder.memberIDs = [memberID]
        }
        state.folders.append(folder)
        save()
        return folder
    }

    /// Files a teammate or room under `folderID`, or back under Rooms and Teammates when nil.
    public func move(_ memberID: UUID, to folderID: UUID?) {
        unfile(memberID)
        if let folderID, let index = rest.folders.firstIndex(where: { $0.id == folderID }) {
            state.folders[index].memberIDs.append(memberID)
            state.folders[index].isCollapsed = false
        }
        save()
    }

    /// Blank names keep the old one.
    public func renameFolder(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = rest.folders.firstIndex(where: { $0.id == id }) else { return }
        state.folders[index].name = name
        save()
    }

    public func toggleFolder(_ id: UUID) {
        guard let index = rest.folders.firstIndex(where: { $0.id == id }) else { return }
        state.folders[index].isCollapsed.toggle()
        save()
    }

    /// Removes the heading only: what it held goes back under Rooms and Teammates.
    public func deleteFolder(_ id: UUID) {
        state.folders.removeAll { $0.id == id }
        save()
    }

    func unfile(_ memberID: UUID) {
        for index in rest.folders.indices {
            state.folders[index].memberIDs.removeAll { $0 == memberID }
        }
    }
}
