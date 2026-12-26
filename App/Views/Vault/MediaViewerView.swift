import SwiftUI
import UIKit
import AVKit
import AVFoundation
import CryptoKit

/// Full-screen high-clarity viewer for encrypted photos (pinch-to-zoom) and encrypted videos (in-memory AVPlayer streaming).
struct MediaViewerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: VaultSessionManager

    @State var items: [VaultMediaItem]
    @State var currentIndex: Int
    let onItemsChanged: () -> Void

    @State private var showControls: Bool = true
    @State private var showDeleteConfirm: Bool = false
    @State private var showMoveSheet: Bool = false
    @State private var showInfoSheet: Bool = false

    init(items: [VaultMediaItem], initialIndex: Int, onItemsChanged: @escaping () -> Void) {
        _items = State(initialValue: items)
        _currentIndex = State(initialValue: initialIndex)
        self.onItemsChanged = onItemsChanged
    }

    private var currentItem: VaultMediaItem? {
        guard currentIndex >= 0 && currentIndex < items.count else { return nil }
        return items[currentIndex]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if items.isEmpty {
                VStack(spacing: 12) {
                    Text("لا توجد عناصر للعرض")
                        .foregroundColor(.white)
                    Button("إغلاق") { dismiss() }
                        .foregroundColor(.blue)
                }
            } else {
                TabView(selection: $currentIndex) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        Group {
                            if item.kind == .photo {
                                DecryptedPhotoPageView(item: item, masterKey: session.masterKey) {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showControls.toggle()
                                    }
                                }
                            } else {
                                EncryptedVideoPlayerPageView(
                                    item: item,
                                    masterKey: session.masterKey,
                                    isActivePage: idx == currentIndex
                                )
                            }
                        }
                        .tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
            }

            // Overlay Top & Bottom Action Bars
            if showControls, let item = currentItem {
                VStack {
                    topBar(for: item)
                    Spacer()
                    bottomBar(for: item)
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showControls)
        .alert("حذف نهائي", isPresented: $showDeleteConfirm) {
            Button("حذف نهائي", role: .destructive) {
                if let item = currentItem {
                    deleteCurrentItem(item)
                }
            }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("سيتم حذف هذا الملف نهائياً من الخزنة ولا يمكن استرجاعه.")
        }
        .sheet(isPresented: $showMoveSheet) {
            if let item = currentItem {
                FolderMovePickerSheet(kind: item.kind, currentFolderId: item.folderId) { destId in
                    session.moveItems([item], toFolderId: destId)
                    onItemsChanged()
                }
            }
        }
        .sheet(isPresented: $showInfoSheet) {
            if let item = currentItem {
                MediaInfoSheet(item: item)
            }
        }
    }

    private func topBar(for item: VaultMediaItem) -> some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline.weight(.bold))
                    .foregroundColor(.white)
                    .padding(10)
                    .background(Circle().fill(Color.black.opacity(0.55)))
            }

            Spacer()

            VStack(spacing: 2) {
                Text("\(currentIndex + 1) / \(items.count)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundColor(.white)
                Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.75))
            }

            Spacer()

            Button {
                showInfoSheet = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    .foregroundColor(.white)
                    .padding(8)
                    .background(Circle().fill(Color.black.opacity(0.55)))
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background(
            LinearGradient(colors: [.black.opacity(0.72), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    private func bottomBar(for item: VaultMediaItem) -> some View {
        HStack(spacing: 20) {
            Button {
                Task {
                    await session.exportItemsToPhotoLibrary([item])
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.title3)
                    Text("حفظ للمعرض")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
            }

            Button {
                showMoveSheet = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.title3)
                    Text("نقل لمجلد")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
            }

            Button {
                showDeleteConfirm = true
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.title3)
                    Text("حذف نهائي")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundColor(Color(red: 1.0, green: 0.42, blue: 0.42))
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .bottom)
        )
    }

    private func deleteCurrentItem(_ item: VaultMediaItem) {
        session.permanentlyDeleteItems([item])
        items.removeAll { $0.id == item.id }
        onItemsChanged()
        if items.isEmpty {
            dismiss()
        } else {
            currentIndex = min(currentIndex, items.count - 1)
        }
    }
}

// MARK: - Full-Resolution Decrypted Photo View with Native Pinch-to-Zoom

private struct DecryptedPhotoPageView: View {
    let item: VaultMediaItem
    let masterKey: SymmetricKey?
    let onSingleTap: () -> Void

    @State private var fullImage: UIImage? = nil
    @State private var loadError: Bool = false

    var body: some View {
        ZStack {
            if let fullImage {
                ZoomableImageScrollView(image: fullImage, onSingleTap: onSingleTap)
            } else if loadError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text("تعذر فتح هذه الصورة")
                        .foregroundColor(.white)
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.3)
            }
        }
        .task(id: item.id) {
            await loadFullResolution()
        }
    }

    private func loadFullResolution() async {
        guard let key = masterKey else { return }
        let loaded: UIImage? = await Task.detached(priority: .userInitiated) {
            guard let fileKey = try? VaultKeyManager.shared.unwrapFileKey(item.wrappedItemKey, with: key),
                  let data = try? StreamingVaultCipher.decryptFileToData(sourceURL: item.encryptedFileURL, key: fileKey) else {
                return nil
            }
            return UIImage(data: data)
        }.value

        if let loaded {
            fullImage = loaded
        } else {
            loadError = true
        }
    }
}

private struct ZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.bouncesZoom = true
        scrollView.backgroundColor = .clear

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
            imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor)
        ])

        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        return scrollView
    }

    func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.imageView?.image = image
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?
        let onSingleTap: () -> Void

        init(onSingleTap: @escaping () -> Void) {
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let zoomRect = CGRect(x: point.x - 75, y: point.y - 75, width: 150, height: 150)
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }
    }
}

// MARK: - In-Memory Streaming Encrypted Video Player

@MainActor
private final class VideoStreamHolder: ObservableObject {
    @Published var player: AVPlayer? = nil
    @Published var errorText: String? = nil
    private var resourceLoader: EncryptedVideoResourceLoader? = nil

    func prepare(item: VaultMediaItem, masterKey: SymmetricKey?) {
        guard player == nil, let key = masterKey else { return }
        do {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try? AVAudioSession.sharedInstance().setActive(true)

            let fileKey = try VaultKeyManager.shared.unwrapFileKey(item.wrappedItemKey, with: key)
            let loader = try EncryptedVideoResourceLoader(item: item, fileKey: fileKey)
            let asset = loader.makeAsset(for: item)
            let playerItem = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: playerItem)
            self.resourceLoader = loader
            self.player = avPlayer
        } catch {
            self.errorText = "تعذر تشغيل الفيديو المشفر: \(error.localizedDescription)"
        }
    }

    func pause() {
        player?.pause()
    }

    func teardown() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        resourceLoader?.close()
        resourceLoader = nil
    }
}

private struct EncryptedVideoPlayerPageView: View {
    let item: VaultMediaItem
    let masterKey: SymmetricKey?
    let isActivePage: Bool

    @StateObject private var holder = VideoStreamHolder()

    var body: some View {
        ZStack {
            if let player = holder.player {
                NativeAVPlayerView(player: player)
                    .padding(.vertical, 64)
            } else if let err = holder.errorText {
                VStack(spacing: 10) {
                    Image(systemName: "video.slash")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(err)
                        .font(.footnote)
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
            } else {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.3)
            }
        }
        .onAppear {
            if isActivePage {
                holder.prepare(item: item, masterKey: masterKey)
                holder.player?.play()
            }
        }
        .onChange(of: isActivePage) { active in
            if active {
                holder.prepare(item: item, masterKey: masterKey)
                holder.player?.play()
            } else {
                holder.pause()
            }
        }
        .onDisappear {
            holder.teardown()
        }
    }
}

private struct NativeAVPlayerView: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.allowsPictureInPicturePlayback = false
        vc.videoGravity = .resizeAspect
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }
}

// MARK: - Media File Info Sheet

private struct MediaInfoSheet: View {
    @Environment(\.dismiss) private var dismiss
    let item: VaultMediaItem

    var body: some View {
        NavigationStack {
            List {
                infoRow("النوع", value: item.kind == .photo ? "صورة مشفّرة" : "فيديو مشفّر")
                infoRow("اسم الملف", value: item.originalFilename)
                infoRow("الحجم الأصلي", value: item.formattedFileSize)
                infoRow("الدقة", value: item.formattedDimensions)
                if item.kind == .video && item.duration > 0 {
                    infoRow("المدة", value: item.formattedDuration)
                }
                infoRow("تاريخ الإضافة", value: item.createdAt.formatted(date: .long, time: .shortened))
                infoRow("التشفير", value: "AES-256-GCM (مفتاح مستقل للملف)")
                infoRow("بصمة السلامة SHA-256", value: String(item.checksumSHA256.prefix(20)) + "...")
            }
            .navigationTitle("معلومات الملف")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("تم") { dismiss() }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
        .presentationDetents([.medium])
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .multilineTextAlignment(.leading)
        }
    }
}
