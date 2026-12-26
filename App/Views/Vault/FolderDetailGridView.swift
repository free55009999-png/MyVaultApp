import SwiftUI
import UIKit

/// Full-featured media grid inside any folder or "All" section:
/// - Top bar buttons for sorting (الأحدث أولاً / الأقدم أولاً / الأكبر حجماً)
/// - Top bar display density selector (6 / 12 / 24 / 35 per visible screen)
/// - Long-press context menu (تحديد / حفظ نسخة للمعرض / نقل لمجلد / حذف نهائي)
/// - Multi-select mode with "تحديد الكل" + batch Save to Photos / Move / Permanent Delete
struct FolderDetailGridView: View {
    let kind: MediaKind
    let folder: VaultFolder?
    let onlyUncategorized: Bool
    let customTitle: String

    @EnvironmentObject private var session: VaultSessionManager

    @State private var items: [VaultMediaItem] = []
    @State private var isSelecting: Bool = false
    @State private var selectedIds: Set<String> = []

    @State private var showImportPicker: Bool = false
    @State private var viewerStartIndex: Int? = nil
    @State private var itemsPendingDelete: [VaultMediaItem] = []
    @State private var showDeleteConfirmation: Bool = false
    @State private var itemsPendingMove: [VaultMediaItem] = []
    @State private var showMoveSheet: Bool = false

    private var sortOrder: MediaSortOrder {
        kind == .photo ? session.settings.photoSortOrder : session.settings.videoSortOrder
    }

    private var gridDensity: GridDensityOption {
        kind == .photo ? session.settings.photoGridDensity : session.settings.videoGridDensity
    }

    private var selectedItems: [VaultMediaItem] {
        items.filter { selectedIds.contains($0.id) }
    }

    private var allSelected: Bool {
        !items.isEmpty && selectedIds.count == items.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top Controls Bar: Sort (Newest / Oldest) + Grid Density (6 / 12 / 24 / 35) + Select All when selecting
            topControlBar

            // Main Responsive Media Grid
            GeometryReader { geo in
                if items.isEmpty {
                    emptyStateView
                } else {
                    let spacing: CGFloat = gridDensity == .perPage6 ? 8 : 4
                    let cols = Array(
                        repeating: GridItem(.flexible(), spacing: spacing),
                        count: gridDensity.columnsCount
                    )
                    let tileH = gridDensity.tileHeight(
                        containerWidth: geo.size.width,
                        containerHeight: geo.size.height,
                        spacing: spacing
                    )

                    ScrollView {
                        LazyVGrid(columns: cols, spacing: spacing) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                MediaThumbnailCell(
                                    item: item,
                                    masterKey: session.masterKey,
                                    tileHeight: tileH,
                                    isSelecting: isSelecting,
                                    isSelected: selectedIds.contains(item.id)
                                )
                                .onTapGesture {
                                    if isSelecting {
                                        toggleSelection(for: item.id)
                                    } else {
                                        viewerStartIndex = index
                                    }
                                }
                                .contextMenu {
                                    // Long-Press Menu: Select / Save Copy to Photos / Move / Permanent Delete
                                    Button {
                                        enterSelectionMode(selecting: item.id)
                                    } label: {
                                        Label("تحديد", systemImage: "checkmark.circle")
                                    }

                                    Button {
                                        Task {
                                            await session.exportItemsToPhotoLibrary([item])
                                        }
                                    } label: {
                                        Label("حفظ نسخة للمعرض", systemImage: "square.and.arrow.down")
                                    }

                                    Button {
                                        itemsPendingMove = [item]
                                        showMoveSheet = true
                                    } label: {
                                        Label("نقل إلى مجلد", systemImage: "folder")
                                    }

                                    Divider()

                                    Button(role: .destructive) {
                                        itemsPendingDelete = [item]
                                        showDeleteConfirmation = true
                                    } label: {
                                        Label("حذف نهائي", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding(spacing)
                        .padding(.bottom, isSelecting ? 80 : 16)
                    }
                }
            }

            // Bottom Batch Action Bar in Multi-Select Mode
            if isSelecting {
                selectionBottomActionBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Color(UIColor.systemGroupedBackground))
        .navigationTitle(customTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if isSelecting {
                    Button("تم") {
                        exitSelectionMode()
                    }
                    .fontWeight(.bold)
                } else {
                    Button("تحديد") {
                        withAnimation { isSelecting = true }
                    }
                    .disabled(items.isEmpty)

                    Button {
                        showImportPicker = true
                    } label: {
                        Image(systemName: "plus")
                            .fontWeight(.semibold)
                    }
                }
            }
        }
        .sheet(isPresented: $showImportPicker) {
            VaultMediaPickerView(kind: kind, selectionLimit: 0) { picked in
                showImportPicker = false
                Task {
                    await session.importPickedFiles(picked, intoFolderId: folder?.id)
                    reloadItems()
                }
            } onCancel: {
                showImportPicker = false
            }
        }
        .sheet(isPresented: $showMoveSheet) {
            FolderMovePickerSheet(kind: kind, currentFolderId: folder?.id) { destFolderId in
                session.moveItems(itemsPendingMove, toFolderId: destFolderId)
                itemsPendingMove = []
                if isSelecting { exitSelectionMode() }
                reloadItems()
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { viewerStartIndex != nil },
            set: { if !$0 { viewerStartIndex = nil } }
        )) {
            if let startIdx = viewerStartIndex {
                MediaViewerView(
                    items: items,
                    initialIndex: min(startIdx, max(0, items.count - 1)),
                    onItemsChanged: {
                        reloadItems()
                    }
                )
                .environmentObject(session)
                .environment(\.layoutDirection, .rightToLeft)
            }
        }
        .alert("تأكيد الحذف النهائي", isPresented: $showDeleteConfirmation) {
            Button("حذف نهائي بدون استرجاع", role: .destructive) {
                session.permanentlyDeleteItems(itemsPendingDelete)
                itemsPendingDelete = []
                if isSelecting { exitSelectionMode() }
                reloadItems()
            }
            Button("إلغاء", role: .cancel) {
                itemsPendingDelete = []
            }
        } message: {
            if itemsPendingDelete.count == 1 {
                Text("سيتم حذف هذا العنصر نهائياً من الخزنة ولا يمكن استرجاعه لاحقاً.")
            } else {
                Text("سيتم حذف \(itemsPendingDelete.count) عناصر نهائياً من الخزنة ولا يمكن استرجاعها لاحقاً.")
            }
        }
        .onAppear {
            reloadItems()
        }
        .onChange(of: session.lastRefreshToken) { _ in
            reloadItems()
        }
    }

    // MARK: - Top Control Bar (Sort + Density + Select All)

    private var topControlBar: some View {
        VStack(spacing: 8) {
            if isSelecting {
                HStack {
                    Button {
                        if allSelected {
                            selectedIds.removeAll()
                        } else {
                            selectedIds = Set(items.map(\.id))
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: allSelected ? "checkmark.circle.fill" : "circle")
                            Text(allSelected ? "إلغاء تحديد الكل" : "تحديد الكل")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundColor(.blue)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.blue.opacity(0.12)))
                    }

                    Spacer()

                    Text("محدد: \(selectedIds.count) من \(items.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        // Direct Sort Toggle Pills: الأحدث أولاً / الأقدم أولاً / الأكبر حجماً
                        sortChip(order: .newestFirst, title: "الأحدث أولاً", icon: "arrow.down")
                        sortChip(order: .oldestFirst, title: "الأقدم أولاً", icon: "arrow.up")
                        sortChip(order: .largestFirst, title: "الأكبر حجماً", icon: "externaldrive")

                        Divider()
                            .frame(height: 22)
                            .padding(.horizontal, 2)

                        // Display Density Menu (6 / 12 / 24 / 35 per screen)
                        Menu {
                            ForEach(GridDensityOption.allCases) { option in
                                Button {
                                    setGridDensity(option)
                                } label: {
                                    HStack {
                                        Text(option.arabicTitle)
                                        if gridDensity == option {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "square.grid.3x3")
                                    .font(.caption.weight(.semibold))
                                Text("عرض: \(gridDensity.shortLabel)")
                                    .font(.caption.weight(.bold))
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                            .foregroundColor(.primary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(
                                Capsule().fill(Color(UIColor.secondarySystemGroupedBackground))
                            )
                            .overlay(
                                Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
            }
            Divider()
        }
        .background(Color(UIColor.systemBackground))
    }

    private func sortChip(order: MediaSortOrder, title: String, icon: String) -> some View {
        let active = (sortOrder == order)
        return Button {
            setSortOrder(order)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundColor(active ? .white : .primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                Capsule().fill(active ? Color(red: 0.16, green: 0.56, blue: 0.96) : Color(UIColor.secondarySystemGroupedBackground))
            )
        }
    }

    // MARK: - Bottom Multi-Select Action Bar

    private var selectionBottomActionBar: some View {
        HStack(spacing: 12) {
            Button {
                let toExport = selectedItems
                Task {
                    await session.exportItemsToPhotoLibrary(toExport)
                    exitSelectionMode()
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.title3)
                    Text("حفظ للمعرض")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(selectedIds.isEmpty ? .secondary : .blue)
            }
            .disabled(selectedIds.isEmpty)

            Button {
                itemsPendingMove = selectedItems
                showMoveSheet = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.title3)
                    Text("نقل لمجلد")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(selectedIds.isEmpty ? .secondary : .primary)
            }
            .disabled(selectedIds.isEmpty)

            Button(role: .destructive) {
                itemsPendingDelete = selectedItems
                showDeleteConfirmation = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.title3)
                    Text("حذف نهائي")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(selectedIds.isEmpty ? .secondary : .red)
            }
            .disabled(selectedIds.isEmpty)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .background(
            Color(UIColor.secondarySystemBackground)
                .shadow(color: .black.opacity(0.1), radius: 6, y: -2)
        )
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: kind == .photo ? "photo.stack" : "film.stack")
                .font(.system(size: 52))
                .foregroundColor(.secondary.opacity(0.55))
            Text("لا توجد \(kind.arabicTitle) هنا بعد")
                .font(.headline)
                .foregroundColor(.primary)
            Text("اضغط على زر «+» بالأعلى للاستيراد من معرض الصور، أو شارك مباشرة من تطبيق الصور إلى «مفكرتي».")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 36)

            Button {
                showImportPicker = true
            } label: {
                Label(kind == .photo ? "استيراد صور الآن" : "استيراد فيديوهات الآن", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color(red: 0.16, green: 0.56, blue: 0.96)))
            }
            .padding(.top, 6)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Helpers

    private func reloadItems() {
        items = (try? VaultDatabase.shared.fetchMediaItems(
            kind: kind,
            folderId: folder?.id,
            onlyUncategorized: onlyUncategorized,
            sortOrder: sortOrder
        )) ?? []
        let validIds = Set(items.map(\.id))
        selectedIds = selectedIds.intersection(validIds)
    }

    private func setSortOrder(_ newOrder: MediaSortOrder) {
        if kind == .photo {
            session.settings.photoSortOrder = newOrder
        } else {
            session.settings.videoSortOrder = newOrder
        }
        session.saveSettings()
        reloadItems()
    }

    private func setGridDensity(_ newDensity: GridDensityOption) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if kind == .photo {
                session.settings.photoGridDensity = newDensity
            } else {
                session.settings.videoGridDensity = newDensity
            }
            session.saveSettings()
        }
    }

    private func enterSelectionMode(selecting id: String) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation {
            isSelecting = true
            selectedIds.insert(id)
        }
    }

    private func exitSelectionMode() {
        withAnimation {
            isSelecting = false
            selectedIds.removeAll()
        }
    }

    private func toggleSelection(for id: String) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if selectedIds.contains(id) {
            selectedIds.remove(id)
        } else {
            selectedIds.insert(id)
        }
    }
}
