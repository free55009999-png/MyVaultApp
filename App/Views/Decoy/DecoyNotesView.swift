import SwiftUI
import UIKit

/// Authentic everyday Arabic Notes front-end ("مفكرتي").
/// Secret entry triggers:
///   1) Long-press (~1.1s) on the "مفكرتي" title in the top bar
///   2) Typing the secret 6-digit vault passcode in the notes search bar
struct DecoyNotesView: View {
    @EnvironmentObject private var session: VaultSessionManager
    @EnvironmentObject private var notesStore: NotesStore

    @State private var searchText: String = ""
    @State private var showNewNoteSheet: Bool = false
    @State private var editingNote: DecoyNote? = nil

    private let accentYellow = Color(red: 0.87, green: 0.62, blue: 0.08)

    private var filteredNotes: [DecoyNote] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return notesStore.notes }
        return notesStore.notes.filter {
            $0.title.localizedCaseInsensitiveContains(q) ||
            $0.body.localizedCaseInsensitiveContains(q) ||
            $0.category.localizedCaseInsensitiveContains(q)
        }
    }

    private var pinnedNotes: [DecoyNote] {
        filteredNotes.filter(\.isPinned)
    }

    private var regularNotes: [DecoyNote] {
        filteredNotes.filter { !$0.isPinned }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Top Header with Discreet Secret Long-Press Trigger on "مفكرتي"
                HStack {
                    Text("مفكرتي")
                        .font(.largeTitle.weight(.bold))
                        .foregroundColor(.primary)
                        .contentShape(Rectangle())
                        .onLongPressGesture(minimumDuration: 1.0) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            session.openLockGateway()
                        }

                    Spacer()

                    Button {
                        showNewNoteSheet = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .font(.title3.weight(.semibold))
                            .foregroundColor(accentYellow)
                            .padding(8)
                            .background(Circle().fill(accentYellow.opacity(0.14)))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 10)
                .padding(.bottom, 8)

                // Search Bar (also acts as discreet passcode entry trigger)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundColor(.secondary)
                    TextField("ابحث في الملاحظات...", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: searchText) { newValue in
                            checkSecretSearchCode(newValue)
                        }
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(UIColor.secondarySystemGroupedBackground))
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                // Authentic Notes List
                List {
                    if !pinnedNotes.isEmpty {
                        Section(header: Text("مثبّتة").font(.footnote.weight(.semibold))) {
                            ForEach(pinnedNotes) { note in
                                noteRow(note)
                            }
                        }
                    }

                    Section(header: Text("الملاحظات (\(regularNotes.count))").font(.footnote.weight(.semibold))) {
                        if regularNotes.isEmpty && pinnedNotes.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "note.text")
                                    .font(.largeTitle)
                                    .foregroundColor(.secondary.opacity(0.6))
                                Text("لا توجد ملاحظات مطابقة")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 36)
                        } else {
                            ForEach(regularNotes) { note in
                                noteRow(note)
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)

                // Bottom Status Bar
                HStack {
                    Spacer()
                    Text("\(notesStore.notes.count) ملاحظات")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.vertical, 10)
                .background(Color(UIColor.systemGroupedBackground))
            }
            .background(Color(UIColor.systemGroupedBackground))
            .navigationBarHidden(true)
            .sheet(isPresented: $showNewNoteSheet) {
                NoteEditorSheet(note: nil) { title, bodyText, category in
                    notesStore.addNote(title: title, body: bodyText, category: category)
                }
            }
            .sheet(item: $editingNote) { note in
                NoteEditorSheet(note: note) { title, bodyText, category in
                    var updated = note
                    updated.title = title
                    updated.body = bodyText
                    updated.category = category
                    notesStore.updateNote(updated)
                }
            }
        }
    }

    private func noteRow(_ note: DecoyNote) -> some View {
        Button {
            editingNote = note
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    if note.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundColor(accentYellow)
                    }
                    Text(note.title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(note.category)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(accentYellow.opacity(0.14)))
                        .foregroundColor(accentYellow)
                }
                Text(note.body)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                Text(note.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.75))
            }
            .padding(.vertical, 4)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                notesStore.deleteNote(note)
            } label: {
                Label("حذف", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                notesStore.togglePin(note)
            } label: {
                Label(note.isPinned ? "إلغاء التثبيت" : "تثبيت", systemImage: note.isPinned ? "pin.slash" : "pin")
            }
            .tint(accentYellow)
        }
    }

    private func checkSecretSearchCode(_ input: String) {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 6, trimmed.allSatisfy(\.isNumber) else { return }
        if VaultKeyManager.shared.verifyPasscodeOnly(trimmed) {
            searchText = ""
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            session.openLockGateway()
        }
    }
}

// MARK: - Note Editor Sheet

private struct NoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let note: DecoyNote?
    let onSave: (String, String, String) -> Void

    @State private var title: String = ""
    @State private var bodyText: String = ""
    @State private var category: String = "عام"

    private let categories = ["عام", "شخصي", "العمل", "مهام", "أفكار"]

    var body: some View {
        NavigationStack {
            Form {
                Section("العنوان") {
                    TextField("اكتب عنوان الملاحظة...", text: $title)
                }

                Section("التصنيف") {
                    Picker("التصنيف", selection: $category) {
                        ForEach(categories, id: \.self) { cat in
                            Text(cat).tag(cat)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("المحتوى") {
                    TextEditor(text: $bodyText)
                        .frame(minHeight: 220)
                }
            }
            .navigationTitle(note == nil ? "ملاحظة جديدة" : "تعديل الملاحظة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        onSave(title, bodyText, category)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear {
                if let note {
                    title = note.title
                    bodyText = note.body
                    category = note.category
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
