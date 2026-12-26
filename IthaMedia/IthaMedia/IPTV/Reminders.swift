import SwiftUI

/// A programme the user wants to be told about. Works while the app is open: tvOS shows no app notifications.
struct Reminder: Codable, Hashable, Identifiable, Sendable {
    let item: MediaItem
    let title: String
    let start: Date
    var id: String { "\(Int(start.timeIntervalSince1970)) \(item.id)" }
}

private struct ReminderAlert: ViewModifier {
    let active: Bool
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @State private var due: Reminder?

    func body(content: Content) -> some View {
        content
            .task(id: active) {
                while active, !Task.isCancelled {
                    if due == nil { due = library.takeDueReminder() }
                    try? await Task.sleep(for: .seconds(10))
                }
            }
            .alert("מתחיל עכשיו", isPresented: .init(get: { due != nil }, set: { if !$0 { due = nil } }), presenting: due) { reminder in
                Button("צפייה") { router.play(reminder.item, in: [reminder.item]) }
                Button("סגירה", role: .cancel) {}
            } message: { Text("\($0.title)\n\($0.item.title)") }
    }
}

extension View {
    /// Only the screen in front may show the alert.
    func reminders(active: Bool = true) -> some View { modifier(ReminderAlert(active: active)) }
}
