import Foundation
import SwiftUI

/// Fully functional everyday Arabic notes store used as the authentic disguise front-end ("مفكرتي").
@MainActor
final class NotesStore: ObservableObject {
    @Published var notes: [DecoyNote] = []

    init() {
        load()
    }

    func load() {
        if let data = try? Data(contentsOf: VaultConfiguration.decoyNotesURL),
           let decoded = try? JSONDecoder().decode([DecoyNote].self, from: data),
           !decoded.isEmpty {
            notes = decoded.sorted(by: Self.sortNotes)
            return
        }

        // Seed realistic everyday notes on first launch so the app looks completely natural
        notes = [
            DecoyNote(
                title: "قائمة مشتريات الأسبوع",
                body: "• قهوة عربية وهيل\n• خبز وحليب وبيض\n• فواكه وخضروات طازجة\n• مياه معدنية\n• شاحن إضافي للسيارة",
                updatedAt: Date().addingTimeInterval(-3600 * 4),
                isPinned: true,
                category: "شخصي"
            ),
            DecoyNote(
                title: "ملاحظات العمل والمواعيد",
                body: "• مراجعة جدول المهام صباح الأحد\n• متابعة طلب الصيانة قبل نهاية الأسبوع\n• تحديث قائمة الميزانية الشهرية",
                updatedAt: Date().addingTimeInterval(-86400 * 1.5),
                isPinned: false,
                category: "العمل"
            ),
            DecoyNote(
                title: "أفكار وتذكيرات سريعة",
                body: "• قراءة كتاب جديد هذا الشهر\n• تنظيم جدول التمارين الرياضية\n• حفظ نسخة احتياطية للملفات المهمة",
                updatedAt: Date().addingTimeInterval(-86400 * 4),
                isPinned: false,
                category: "عام"
            )
        ]
        save()
    }

    func addNote(title: String, body: String, category: String = "عام") {
        let note = DecoyNote(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "ملاحظة جديدة" : title,
            body: body,
            updatedAt: Date(),
            isPinned: false,
            category: category
        )
        notes.insert(note, at: 0)
        notes.sort(by: Self.sortNotes)
        save()
    }

    func updateNote(_ note: DecoyNote) {
        if let idx = notes.firstIndex(where: { $0.id == note.id }) {
            var updated = note
            updated.updatedAt = Date()
            notes[idx] = updated
            notes.sort(by: Self.sortNotes)
            save()
        }
    }

    func togglePin(_ note: DecoyNote) {
        var copy = note
        copy.isPinned.toggle()
        updateNote(copy)
    }

    func deleteNote(_ note: DecoyNote) {
        notes.removeAll { $0.id == note.id }
        save()
    }

    private func save() {
        try? VaultConfiguration.ensureDirectoriesExist()
        if let data = try? JSONEncoder().encode(notes) {
            try? data.write(to: VaultConfiguration.decoyNotesURL, options: [.atomic])
        }
    }

    private static func sortNotes(_ lhs: DecoyNote, _ rhs: DecoyNote) -> Bool {
        if lhs.isPinned != rhs.isPinned {
            return lhs.isPinned && !rhs.isPinned
        }
        return lhs.updatedAt > rhs.updatedAt
    }
}
