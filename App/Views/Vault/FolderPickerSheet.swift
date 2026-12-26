import SwiftUI
import UIKit

// MARK: - Create / Edit Folder Sheet

struct FolderEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let kind: MediaKind
    let existingFolder: VaultFolder?
    let onSave: (String, String, String) -> Void

    @State private var name: String = ""
    @State private var selectedIcon: String = "folder.fill"
    @State private var selectedColorHex: String = "#3B82F6"

    var body: some View {
        NavigationStack {
            Form {
                Section("اسم المجلد") {
                    TextField(kind == .photo ? "مثلاً: صور العائلة، مستندات..." : "مثلاً: مقاطع خاصة، رحلات...", text: $name)
                }

                Section("اللون") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                        ForEach(FolderPalette.colors, id: \.self) { hex in
                            Button {
                                selectedColorHex = hex
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(Color(hex: hex) ?? .blue)
                                        .frame(width: 40, height: 40)
                                    if selectedColorHex == hex {
                                        Image(systemName: "checkmark")
                                            .font(.subheadline.bold())
                                            .foregroundColor(.white)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section("الأيقونة") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 14) {
                        ForEach(FolderPalette.icons, id: \.self) { icon in
                            Button {
                                selectedIcon = icon
                            } label: {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(selectedIcon == icon ? (Color(hex: selectedColorHex) ?? .blue).opacity(0.2) : Color(UIColor.tertiarySystemFill))
                                        .frame(width: 48, height: 48)
                                    Image(systemName: icon)
                                        .font(.title3)
                                        .foregroundColor(selectedIcon == icon ? (Color(hex: selectedColorHex) ?? .blue) : .primary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
            .navigationTitle(existingFolder == nil ? "مجلد جديد" : "تعديل المجلد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        onSave(cleaned.isEmpty ? "مجلد جديد" : cleaned, selectedIcon, selectedColorHex)
                        dismiss()
                    }
                    .fontWeight(.bold)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let existingFolder {
                    name = existingFolder.name
                    selectedIcon = existingFolder.iconName
                    selectedColorHex = existingFolder.colorHex
                } else {
                    selectedIcon = kind == .photo ? "photo.fill" : "film.fill"
                    selectedColorHex = kind == .photo ? "#3B82F6" : "#8B5CF6"
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

// MARK: - Move Items to Folder Picker Sheet

struct FolderMovePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: VaultSessionManager

    let kind: MediaKind
    let currentFolderId: String?
    let onSelectFolder: (String?) -> Void

    @State private var showCreateNew: Bool = false

    private var folders: [VaultFolder] {
        kind == .photo ? session.photoFolders : session.videoFolders
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onSelectFolder(nil)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "tray.fill")
                                .foregroundColor(.orange)
                            Text("القائمة الرئيسية (بدون مجلد)")
                                .foregroundColor(.primary)
                            Spacer()
                            if currentFolderId == nil {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                    }
                }

                Section("مجلدات \(kind.arabicTitle)") {
                    ForEach(folders) { folder in
                        Button {
                            onSelectFolder(folder.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: folder.iconName)
                                    .foregroundColor(folder.swiftUIColor)
                                Text(folder.name)
                                    .foregroundColor(.primary)
                                Spacer()
                                Text("\(folder.itemCount)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if currentFolderId == folder.id {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("نقل إلى مجلد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showCreateNew = true
                    } label: {
                        Label("مجلد جديد", systemImage: "folder.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $showCreateNew) {
                FolderEditorSheet(kind: kind, existingFolder: nil) { name, icon, hex in
                    session.createFolder(name: name, kind: kind, iconName: icon, colorHex: hex)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .presentationDetents([.medium, .large])
    }
}
