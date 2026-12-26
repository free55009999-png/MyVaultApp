import SwiftUI
import UIKit

/// Dedicated section screen for either Photos or Videos:
/// Displays the "All" collection, custom user-created folders, folder creation/editing/deletion, and quick import.
struct MediaSectionView: View {
    let kind: MediaKind

    @EnvironmentObject private var session: VaultSessionManager

    @State private var showCreateFolderSheet: Bool = false
    @State private var editingFolder: VaultFolder? = nil
    @State private var folderPendingDelete: VaultFolder? = nil
    @State private var showQuickImportPicker: Bool = false

    @State private var latestAllCoverId: String? = nil
    @State private var uncategorizedCount: Int = 0
    @State private var uncategorizedCoverId: String? = nil

    private var folders: [VaultFolder] {
        kind == .photo ? session.photoFolders : session.videoFolders
    }

    private var totalCount: Int {
        kind == .photo ? session.totalPhotoCount : session.totalVideoCount
    }

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Quick Action Strip
                    HStack(spacing: 10) {
                        Button {
                            showCreateFolderSheet = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder.badge.plus")
                                Text("مجلد جديد")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color(red: 0.16, green: 0.56, blue: 0.96))
                            )
                        }

                        Button {
                            showQuickImportPicker = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "plus.circle.fill")
                                Text(kind == .photo ? "إضافة صور" : "إضافة فيديو")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundColor(Color(red: 0.16, green: 0.56, blue: 0.96))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color(red: 0.16, green: 0.56, blue: 0.96).opacity(0.14))
                            )
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)

                    // Built-in "All" & "Uncategorized" Collections
                    VStack(alignment: .leading, spacing: 10) {
                        Text("النظرة العامة")
                            .font(.headline)
                            .padding(.horizontal, 16)

                        LazyVGrid(columns: columns, spacing: 14) {
                            NavigationLink {
                                FolderDetailGridView(
                                    kind: kind,
                                    folder: nil,
                                    onlyUncategorized: false,
                                    customTitle: kind == .photo ? "كل الصور" : "كل الفيديوهات"
                                )
                            } label: {
                                folderCard(
                                    title: kind == .photo ? "كل الصور" : "كل الفيديوهات",
                                    count: totalCount,
                                    coverId: latestAllCoverId,
                                    icon: kind.systemIcon,
                                    color: kind == .photo ? .blue : .purple
                                )
                            }
                            .buttonStyle(.plain)

                            if uncategorizedCount > 0 {
                                NavigationLink {
                                    FolderDetailGridView(
                                        kind: kind,
                                        folder: nil,
                                        onlyUncategorized: true,
                                        customTitle: "غير مصنّف"
                                    )
                                } label: {
                                    folderCard(
                                        title: "غير مصنّف",
                                        count: uncategorizedCount,
                                        coverId: uncategorizedCoverId,
                                        icon: "tray.fill",
                                        color: .orange
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    // User-Created Folders Section
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(kind == .photo ? "مجلدات الصور (\(folders.count))" : "مجلدات الفيديو (\(folders.count))")
                                .font(.headline)
                            Spacer()
                        }
                        .padding(.horizontal, 16)

                        if folders.isEmpty {
                            VStack(spacing: 10) {
                                Image(systemName: "folder.badge.plus")
                                    .font(.system(size: 38))
                                    .foregroundColor(.secondary.opacity(0.6))
                                Text("أنشئ مجلدات لتنظيم \(kind.arabicTitle) حسب النوع")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 34)
                            .background(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .fill(Color(UIColor.secondarySystemGroupedBackground))
                            )
                            .padding(.horizontal, 16)
                        } else {
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(folders) { folder in
                                    NavigationLink {
                                        FolderDetailGridView(
                                            kind: kind,
                                            folder: folder,
                                            onlyUncategorized: false,
                                            customTitle: folder.name
                                        )
                                    } label: {
                                        folderCard(
                                            title: folder.name,
                                            count: folder.itemCount,
                                            coverId: folder.coverItemId,
                                            icon: folder.iconName,
                                            color: folder.swiftUIColor
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button {
                                            editingFolder = folder
                                        } label: {
                                            Label("تعديل المجلد", systemImage: "pencil")
                                        }

                                        Button(role: .destructive) {
                                            folderPendingDelete = folder
                                        } label: {
                                            Label("حذف المجلد", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
            .background(Color(UIColor.systemGroupedBackground))
            .navigationTitle(kind.arabicTitle)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        session.lockVault(returnToDisguise: true)
                    } label: {
                        Label("قفل الخزنة", systemImage: "lock.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .tint(.red)
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showCreateFolderSheet = true
                    } label: {
                        Image(systemName: "folder.badge.plus")
                    }
                }
            }
            .sheet(isPresented: $showCreateFolderSheet) {
                FolderEditorSheet(kind: kind, existingFolder: nil) { name, icon, colorHex in
                    session.createFolder(name: name, kind: kind, iconName: icon, colorHex: colorHex)
                }
            }
            .sheet(item: $editingFolder) { folder in
                FolderEditorSheet(kind: kind, existingFolder: folder) { name, icon, colorHex in
                    session.renameFolder(folder, newName: name, iconName: icon, colorHex: colorHex)
                }
            }
            .sheet(isPresented: $showQuickImportPicker) {
                VaultMediaPickerView(kind: kind, selectionLimit: 0) { picked in
                    showQuickImportPicker = false
                    Task {
                        await session.importPickedFiles(picked, intoFolderId: nil)
                    }
                } onCancel: {
                    showQuickImportPicker = false
                }
            }
            .confirmationDialog(
                "حذف المجلد «\(folderPendingDelete?.name ?? "")»",
                isPresented: Binding(
                    get: { folderPendingDelete != nil },
                    set: { if !$0 { folderPendingDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let folder = folderPendingDelete {
                    Button("حذف المجلد وإبقاء الملفات في «كل \(kind.arabicTitle)»") {
                        session.deleteFolder(folder, deleteMediaInside: false)
                        folderPendingDelete = nil
                    }
                    Button("حذف المجلد وجميع ملفاته نهائياً", role: .destructive) {
                        session.deleteFolder(folder, deleteMediaInside: true)
                        folderPendingDelete = nil
                    }
                }
                Button("إلغاء", role: .cancel) {
                    folderPendingDelete = nil
                }
            } message: {
                Text("اختر ما تريد فعله بالملفات الموجودة داخل هذا المجلد.")
            }
            .onAppear {
                refreshOverviewCovers()
            }
            .onChange(of: session.lastRefreshToken) { _ in
                refreshOverviewCovers()
            }
        }
    }

    private func folderCard(title: String, count: Int, coverId: String?, icon: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                FolderCoverThumbnailView(
                    coverItemId: coverId,
                    fallbackIcon: icon,
                    accentColor: color,
                    masterKey: session.masterKey
                )
                .frame(height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                if coverId != nil {
                    Image(systemName: icon)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(6)
                        .background(Circle().fill(color.opacity(0.9)))
                        .padding(8)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text("\(count) \(kind == .photo ? "صورة" : "فيديو")")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 4)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.05), radius: 5, y: 2)
        )
    }

    private func refreshOverviewCovers() {
        let allItems = (try? VaultDatabase.shared.fetchMediaItems(kind: kind, folderId: nil, sortOrder: .newestFirst)) ?? []
        latestAllCoverId = allItems.first?.id

        let uncatItems = allItems.filter { $0.folderId == nil }
        uncategorizedCount = uncatItems.count
        uncategorizedCoverId = uncatItems.first?.id
    }
}
