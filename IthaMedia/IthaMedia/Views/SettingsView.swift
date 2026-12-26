import SwiftUI

struct SettingsView: View {
    @Environment(Library.self) private var library
    @State private var confirming = false
    @State private var shelf = ""

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    private static func shelfStatus() -> String {
        guard let visit = Shelf.lastVisit() else { return "עדיין לא נטענה" }
        let time = visit.date.formatted(.dateTime.day().month(.twoDigits).hour().minute().locale(Locale(identifier: "he")))
        return visit.items == 0 ? "ריקה · \(time)" : "פעילה, \(visit.items) פריטים · \(time)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { confirming = true } label: { Label("איפוס להגדרות יצרן", systemImage: "arrow.counterclockwise") }
                } footer: {
                    Text("מוחק את המועדפים, את הנצפו לאחרונה, את התקדמות הצפייה ואת רשימות ה-IPTV.")
                }
                Section {
                    LabeledContent("גרסה", value: version)
                    LabeledContent("שורת מסך הבית", value: shelf)
                } footer: {
                    Text("הנצפו לאחרונה מופיעים מעל האפליקציות כש-IthaMedia מסומנת בשורה העליונה של מסך הבית.")
                }
            }
            .navigationTitle("הגדרות")
            .onAppear { shelf = Self.shelfStatus() }
            .alert("לאפס את האפליקציה?", isPresented: $confirming) {
                Button("איפוס", role: .destructive) { library.reset() }
                Button("ביטול", role: .cancel) {}
            } message: {
                Text("כל המועדפים, ההיסטוריה ורשימות ה-IPTV, כולל פרטי החשבונות, יימחקו. אי אפשר לבטל את הפעולה.")
            }
        }
    }
}
