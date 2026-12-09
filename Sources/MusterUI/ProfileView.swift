import MusterCore
import SwiftUI

// MARK: - Profile

/// Name, photo and appearance, as sections of the settings form.
struct ProfileForm: View {
    @Binding var name: String
    @Binding var about: String

    private var shownName: String {
        let typed = name.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? NSFullUserName() : typed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                EditablePhoto(name: shownName)
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Name", text: $name, prompt: Text(NSFullUserName()))
                        .textFieldStyle(.plain)
                        .font(Theme.display)
                        .foregroundStyle(Theme.text)
                    TextField("What you do, how you like to work", text: $about, prompt: Text("What you do, how you like to work"), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondary)
                        .lineLimit(2...4)
                }
                .padding(.top, 6)
            }
            .padding(16)
            .settingsCard()
            Text("Your teammates call you by this name, and read these lines before they answer.")
                .font(Theme.rowDetail)
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The person: their photo in a circle, or their initials when there is none.
/// Teammates are characters; the person is a person.
struct Initials: View {
    @Environment(AppModel.self) private var model
    @Environment(\.flatSurfaces) private var flatSurfaces
    let name: String
    var size: CGFloat = 28
    @State private var loadedPhoto: NSImage?

    private var letters: String {
        name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    private var shownPhoto: NSImage? {
        guard let url = model.userPhotoURL else { return nil }
        if let cached = UserPhotoCache.cached(for: url) { return cached }
        if let loadedPhoto { return loadedPhoto }
        // Snapshots render synchronously on a single frame without waiting for async tasks.
        return flatSurfaces ? UserPhotoCache.loadSync(from: url) : nil
    }

    var body: some View {
        Group {
            if let photo = shownPhoto {
                Image(nsImage: photo)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay { Circle().strokeBorder(Theme.hairline, lineWidth: 1) }
            } else {
                Text(letters)
                    .font(Theme.initials(size))
                    .foregroundStyle(Theme.secondary)
                    .frame(width: size, height: size)
                    .background(Theme.raised, in: Circle())
            }
        }
        .task(id: model.userPhotoURL) {
            guard let url = model.userPhotoURL else {
                loadedPhoto = nil
                return
            }
            if let cached = UserPhotoCache.cached(for: url) {
                loadedPhoto = cached
                return
            }
            let image = await Task.detached(priority: .userInitiated) {
                UserPhotoCache.loadImage(from: url)
            }.value
            guard !Task.isCancelled else { return }
            if let image {
                UserPhotoCache.store(image, for: url)
                loadedPhoto = image
            }
        }
        .accessibilityHidden(true)
    }
}

/// In-memory cache of the user's profile photo keyed by URL and modification date so redraws
/// never touch disk or decode image bytes on the main thread.
@MainActor
private enum UserPhotoCache {
    private static var key: (URL, Date?)?
    private static var image: NSImage?

    static func cached(for url: URL) -> NSImage? {
        let mtime = modificationDate(of: url)
        guard let key, key.0 == url, key.1 == mtime else { return nil }
        return image
    }

    static func store(_ decoded: NSImage, for url: URL) {
        key = (url, modificationDate(of: url))
        image = decoded
    }

    static func loadSync(from url: URL) -> NSImage? {
        guard let decoded = loadImage(from: url) else { return nil }
        store(decoded, for: url)
        return decoded
    }

    nonisolated static func loadImage(from url: URL) -> NSImage? {
        NSImage(contentsOf: url)
    }

    private static func modificationDate(of url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}

/// The big avatar in the profile: click to choose a photo, drop one on it, or remove it.
private struct EditablePhoto: View {
    @Environment(AppModel.self) private var model
    let name: String
    @State private var hovering = false
    @State private var dropping = false
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 6) {
            Menu {
                Button("Choose Photo…", action: choose)
                if model.userPhotoURL != nil {
                    Button("Remove Photo", role: .destructive) { model.removeUserPhoto() }
                }
            } label: {
                Initials(name: name, size: 56)
                    .overlay {
                        // A quiet "Edit" over the lower part, only while the pointer is on it.
                        Circle()
                            .fill(.black.opacity(hovering || dropping ? 0.35 : 0))
                            .overlay(alignment: .bottom) {
                                Text(dropping ? "Drop" : "Edit")
                                    .font(Theme.marker)
                                    .foregroundStyle(.white)
                                    .padding(.bottom, 8)
                                    .opacity(hovering || dropping ? 1 : 0)
                            }
                    }
                    .contentShape(Circle())
            }
            .menuStyle(.button)
            .buttonStyle(.quiet)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { hovering = $0 }
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in use(url) }
                }
                return true
            }
            .animation(Theme.quick, value: hovering || dropping)
            .accessibilityLabel("Profile photo")
            .accessibilityHint("Choose or remove your photo")

            if let problem {
                Text(problem)
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.prompt = "Use Photo"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        use(url)
    }

    private func use(_ url: URL) {
        do {
            try model.setUserPhoto(from: url)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }
}
