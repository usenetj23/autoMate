import AutoMateCore
import SwiftUI

/// Footer shared by the trigger and file-rule editors, pinned under the form: the first problem, then
/// "Delete…" and editor-specific extras on the left, "Cancel" (Esc) and "Save" (⌘↩) on the right.
struct EditorFooter<Extras: View>: View {
    var problem: String?
    var problemIsError = true
    var message: String?
    /// `nil`: nothing to delete yet (a new item).
    var onDelete: (() -> Void)?
    var canCancel: Bool
    var onCancel: () -> Void
    var canSave: Bool
    var onSave: () -> Void
    @ViewBuilder var extras: () -> Extras

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Color.white.opacity(0.08))
            VStack(alignment: .leading, spacing: 6) {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(problemIsError ? Color.red : Color.orange)
                        .lineLimit(2)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 8) {
                    if let onDelete { Button("Usuń…", role: .destructive, action: onDelete) }
                    extras()
                    Spacer()
                    Button("Anuluj", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(!canCancel)
                    Button("Zapisz", action: onSave)
                        .buttonStyle(.themedPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
            }
            .padding(12)
        }
    }
}

extension EditorFooter where Extras == EmptyView {
    init(problem: String?, problemIsError: Bool = true, message: String? = nil, onDelete: (() -> Void)?,
         canCancel: Bool, onCancel: @escaping () -> Void, canSave: Bool, onSave: @escaping () -> Void) {
        self.init(problem: problem, problemIsError: problemIsError, message: message, onDelete: onDelete,
                  canCancel: canCancel, onCancel: onCancel, canSave: canSave, onSave: onSave, extras: { EmptyView() })
    }
}
