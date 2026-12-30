import MusterCore
import SwiftUI

/// The active composer stays untouched while the person revises a previous message.
package struct PromptEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    let edit: AppModel.PromptEdit
    @State private var text: String
    @State private var files: [Reference]
    @State private var error: String?

    package init(edit: AppModel.PromptEdit) {
        self.edit = edit
        _text = State(initialValue: edit.original.content)
        _files = State(initialValue: edit.original.attachments ?? [])
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: Theme.Conversation.inset) {
            Label("Edit message", systemImage: "pencil")
                .font(Theme.title)
            if let quote = edit.original.replyTo {
                Label(quote.author + " · " + quote.text, systemImage: "arrowshape.turn.up.left")
                    .font(Theme.rowDetail)
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
            }
            TextField("Message", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.Prose.body)
                .lineLimit(Theme.Conversation.editLines)
                .focused($focused)
                .padding(Theme.Conversation.inset)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: Theme.Conversation.rowRadius))
            if !files.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: Theme.Conversation.panelActionGap) {
                        ForEach(Array(files.enumerated()), id: \.offset) { index, file in
                            if case .file(_, let path) = file {
                                Button {
                                    files.remove(at: index)
                                } label: {
                                    HStack(spacing: Theme.actionGap) {
                                        Image(systemName: file.isPicture ? "photo" : "doc")
                                        Text(verbatim: (path as NSString).lastPathComponent)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: Theme.Conversation.chipTitleLimit)
                                        Image(systemName: "xmark").font(Theme.Glyph.removeChip)
                                    }
                                }
                                .buttonStyle(SecondaryButtonStyle())
                                .help("Remove " + path)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            if let error {
                Text(error).font(Theme.rowDetail).foregroundStyle(Theme.danger)
            }
            HStack(spacing: Theme.Conversation.panelActionGap) {
                if edit.laterCount > 0 {
                    Label(edit.laterCount == 1 ? "Removes 1 later message" : "Removes \(edit.laterCount) later messages",
                          systemImage: "arrow.uturn.backward")
                        .foregroundStyle(Theme.secondary)
                        .font(Theme.rowDetail)
                }
                Spacer(minLength: 0)
                Button("Cancel") { dismiss() }
                    .buttonStyle(SecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button("Resend") {
                    error = model.resendEdit(edit, text: text, retaining: files)
                    if error == nil { dismiss() }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.isStreaming(edit.agentID) ||
                          (files.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(Theme.Conversation.editPadding)
        .frame(width: Theme.Conversation.editWidth)
        .onAppear { focused = true }
    }
}
