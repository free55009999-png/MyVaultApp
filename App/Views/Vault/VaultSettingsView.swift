import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Comprehensive Security, Disguise, Encrypted Backup, Integrity Verification, and Audit Log screen.
struct VaultSettingsView: View {
    @EnvironmentObject private var session: VaultSessionManager

    @State private var showChangePasscodeSheet: Bool = false
    @State private var showBackupExportSheet: Bool = false
    @State private var showBackupRestoreImporter: Bool = false
    @State private var pendingRestoreURL: URL? = nil
    @State private var showRestorePasswordPrompt: Bool = false
    @State private var restorePassword: String = ""

    @State private var exportedBackupURL: URL? = nil
    @State private var showShareExportedBackup: Bool = false

    @State private var integrityReport: VaultIntegrityReport? = nil
    @State private var showIntegritySheet: Bool = false

    @State private var failedLogs: [FailedAttemptLog] = []
    @State private var showFailedLogsSheet: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                // Section 1: Face ID & Passcode Protection
                Section {
                    Picker("نمط الحماية عند الفتح", selection: Binding(
                        get: { session.settings.lockMode },
                        set: { newMode in
                            session.settings.lockMode = newMode
                            session.saveSettings()
                            session.showToast("تم تحديث نمط الحماية بنجاح")
                        }
                    )) {
                        ForEach(LockMode.allCases) { mode in
                            Text(mode.arabicTitle)
                                .tag(mode)
                        }
                    }

                    Button {
                        showChangePasscodeSheet = true
                    } label: {
                        Label("تغيير كلمة السر السرية", systemImage: "key.fill")
                    }

                    Picker("القفل التلقائي عند الخروج", selection: Binding(
                        get: { session.settings.autoLockTimeout },
                        set: { newVal in
                            session.settings.autoLockTimeout = newVal
                            session.saveSettings()
                        }
                    )) {
                        ForEach(AutoLockTimeout.allCases) { option in
                            Text(option.arabicTitle).tag(option)
                        }
                    }

                    Button {
                        failedLogs = AuthManager.shared.loadFailedAttemptLogs()
                        showFailedLogsSheet = true
                    } label: {
                        HStack {
                            Label("سجل محاولات الدخول الخاطئة", systemImage: "exclamationmark.shield")
                            Spacer()
                            if !failedLogs.isEmpty {
                                Text("\(failedLogs.count)")
                                    .font(.caption.bold())
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red))
                            }
                        }
                    }
                } header: {
                    Text("الحماية وبصمة الوجه")
                } footer: {
                    Text("بصمة الوجه مرتبطة بشريحة الأمان ولا تقبل رمز قفل شاشة الآيفون العادي كبديل. عند اختيار القفل المزدوج يشترط بصمة الوجه وكلمة السر معاً.")
                }

                // Section 2: External Disguise & App Icon
                Section {
                    Toggle("الفتح المباشر على شاشة القفل (بدون واجهة مفكرتي)", isOn: Binding(
                        get: { session.settings.openDirectlyToLockScreen },
                        set: { newVal in
                            session.settings.openDirectlyToLockScreen = newVal
                            session.saveSettings()
                        }
                    ))

                    VStack(alignment: .leading, spacing: 10) {
                        Text("أيقونة التطبيق على الشاشة الرئيسية")
                            .font(.subheadline.weight(.medium))

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 2), spacing: 10) {
                            ForEach(DisguiseAppIcon.allCases) { icon in
                                let active = (session.settings.selectedIcon == icon)
                                Button {
                                    session.setDisguiseAppIcon(icon)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: icon.previewIcon)
                                            .font(.title3)
                                            .foregroundColor(.white)
                                            .frame(width: 34, height: 34)
                                            .background(RoundedRectangle(cornerRadius: 8).fill(icon.previewColor))
                                        Text(icon.arabicTitle)
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .padding(8)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(active ? Color.blue.opacity(0.14) : Color(UIColor.tertiarySystemGroupedBackground))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(active ? Color.blue : Color.clear, lineWidth: 1.5)
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("التمويه والمظهر الخارجي")
                } footer: {
                    Text("لفتح الخزنة من واجهة «مفكرتي»: اضغط مطوّلاً على عنوان «مفكرتي» بالأعلى لمدة ثانية، أو اكتب كلمة سرك في شريط البحث.")
                }

                // Section 3: Direct Share from Photos
                Section {
                    Toggle("إظهار أسماء المجلدات عند المشاركة من المعرض", isOn: Binding(
                        get: { session.settings.showFoldersInShareExtension },
                        set: { newVal in
                            session.settings.showFoldersInShareExtension = newVal
                            session.saveSettings()
                        }
                    ))

                    HStack {
                        Label("حالة المشاركة المباشرة", systemImage: "square.and.arrow.up.on.square")
                        Spacer()
                        Text(VaultConfiguration.isAppGroupAvailable ? "مفعّلة وجاهزة ✓" : "محلية فقط")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(VaultConfiguration.isAppGroupAvailable ? .green : .orange)
                    }

                    Button {
                        Task { await session.ingestSharedInboxItemsIfNeeded() }
                    } label: {
                        Label("فحص واستلام العناصر المشاركة الآن", systemImage: "arrow.triangle.2.circlepath")
                    }
                } header: {
                    Text("المشاركة المباشرة من معرض الصور")
                }

                // Section 4: Data Durability, Encrypted Backup & Integrity Check
                Section {
                    Button {
                        showBackupExportSheet = true
                    } label: {
                        Label("تصدير نسخة احتياطية مشفّرة بالكامل", systemImage: "externaldrive.badge.plus")
                    }

                    Button {
                        showBackupRestoreImporter = true
                    } label: {
                        Label("استعادة نسخة احتياطية مشفّرة (.svbackup)", systemImage: "arrow.clockwise.icloud")
                    }

                    Button {
                        Task {
                            integrityReport = await session.runIntegrityCheck()
                            showIntegritySheet = true
                        }
                    } label: {
                        Label("فحص وإصلاح سلامة الملفات وقاعدة البيانات", systemImage: "checkmark.seal.fill")
                    }
                } header: {
                    Text("سلامة البيانات والنسخ الاحتياطي")
                } footer: {
                    Text("كل صورة وفيديو محفوظ بتشفير AES-256-GCM مع التحقق ببصمة SHA-256 وكتابة ذرية لمنع تلف الملفات نهائياً. يُنصح بحفظ نسخة احتياطية مشفرة بشكل دوري.")
                }

                // Section 5: Instant Lock
                Section {
                    Button(role: .destructive) {
                        session.lockVault(returnToDisguise: true)
                    } label: {
                        HStack {
                            Spacer()
                            Label("قفل الخزنة الآن والعودة إلى «مفكرتي»", systemImage: "lock.fill")
                                .font(.headline)
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle("الأمان والإعدادات")
            .onAppear {
                failedLogs = AuthManager.shared.loadFailedAttemptLogs()
            }
            .sheet(isPresented: $showChangePasscodeSheet) {
                ChangePasscodeSheet()
                    .environmentObject(session)
            }
            .sheet(isPresented: $showBackupExportSheet) {
                ExportBackupPasswordSheet { backupPassword in
                    startBackupExport(password: backupPassword)
                }
            }
            .sheet(isPresented: $showShareExportedBackup, onDismiss: {
                if let url = exportedBackupURL {
                    try? FileManager.default.removeItem(at: url)
                    exportedBackupURL = nil
                }
            }) {
                if let url = exportedBackupURL {
                    ActivityShareSheet(items: [url])
                }
            }
            .fileImporter(
                isPresented: $showBackupRestoreImporter,
                allowedContentTypes: [.data, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let first = urls.first {
                    pendingRestoreURL = first
                    restorePassword = ""
                    showRestorePasswordPrompt = true
                }
            }
            .alert("كلمة سر النسخة الاحتياطية", isPresented: $showRestorePasswordPrompt) {
                SecureField("أدخل كلمة سر النسخة الاحتياطية", text: $restorePassword)
                Button("استعادة الآن") {
                    if let url = pendingRestoreURL {
                        startBackupRestore(from: url, password: restorePassword)
                    }
                }
                Button("إلغاء", role: .cancel) {
                    pendingRestoreURL = nil
                }
            } message: {
                Text("أدخل كلمة السر التي استخدمتها عند إنشاء ملف النسخة الاحتياطية المشفّرة.")
            }
            .sheet(isPresented: $showIntegritySheet) {
                if let report = integrityReport {
                    IntegrityReportSheet(report: report)
                }
            }
            .sheet(isPresented: $showFailedLogsSheet) {
                FailedAttemptsLogSheet(logs: failedLogs) {
                    AuthManager.shared.clearFailedAttemptLogs()
                    failedLogs = []
                }
            }
        }
    }

    // MARK: - Backup Export / Restore Runners

    private func startBackupExport(password: String) {
        guard let key = session.masterKey else { return }
        let sessionRef = session
        sessionRef.isBusy = true
        sessionRef.busyMessage = "جاري إنشاء نسخة احتياطية مشفّرة..."
        sessionRef.busyProgress = 0

        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try VaultBackupService.createEncryptedBackup(masterKey: key, backupPassword: password) { p in
                        Task { @MainActor in
                            sessionRef.busyProgress = p
                        }
                    }
                }.value
                sessionRef.isBusy = false
                sessionRef.busyProgress = nil
                exportedBackupURL = url
                showShareExportedBackup = true
            } catch {
                sessionRef.isBusy = false
                sessionRef.busyProgress = nil
                sessionRef.showToast(error.localizedDescription, isError: true)
            }
        }
    }

    private func startBackupRestore(from url: URL, password: String) {
        guard let key = session.masterKey else { return }
        let sessionRef = session
        sessionRef.isBusy = true
        sessionRef.busyMessage = "جاري فك تشفير واستعادة النسخة الاحتياطية..."
        sessionRef.busyProgress = 0

        Task {
            do {
                let summary = try await Task.detached(priority: .userInitiated) {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer {
                        if granted { url.stopAccessingSecurityScopedResource() }
                    }
                    return try VaultBackupService.restoreEncryptedBackup(
                        from: url,
                        backupPassword: password,
                        masterKey: key
                    ) { p in
                        Task { @MainActor in
                            sessionRef.busyProgress = p
                        }
                    }
                }.value

                sessionRef.isBusy = false
                sessionRef.busyProgress = nil
                sessionRef.refreshAllMetadata()
                sessionRef.showToast("تمت استعادة \(summary.itemsRestored) ملفات و\(summary.foldersRestored) مجلدات بنجاح")
            } catch {
                sessionRef.isBusy = false
                sessionRef.busyProgress = nil
                sessionRef.showToast(error.localizedDescription, isError: true)
            }
            pendingRestoreURL = nil
        }
    }
}

// MARK: - Supporting Settings Sheets

private struct ChangePasscodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: VaultSessionManager

    @State private var currentPasscode: String = ""
    @State private var newPasscode: String = ""
    @State private var confirmPasscode: String = ""
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("كلمة السر الحالية") {
                    SecureField("6 أرقام حالية", text: $currentPasscode)
                        .keyboardType(.numberPad)
                }
                Section("كلمة السر الجديدة (6 أرقام)") {
                    SecureField("6 أرقام جديدة", text: $newPasscode)
                        .keyboardType(.numberPad)
                    SecureField("تأكيد الأرقام الستة الجديدة", text: $confirmPasscode)
                        .keyboardType(.numberPad)
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundColor(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle("تغيير كلمة السر")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("حفظ") {
                        applyChange()
                    }
                    .fontWeight(.bold)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func applyChange() {
        errorMessage = nil
        guard newPasscode.count == 6, newPasscode.allSatisfy(\.isNumber) else {
            errorMessage = "يجب أن تتكون كلمة السر الجديدة من 6 أرقام بالضبط"
            return
        }
        guard newPasscode == confirmPasscode else {
            errorMessage = "كلمة السر الجديدة وتأكيدها غير متطابقتين"
            return
        }
        do {
            let allowBioOnly = (session.settings.lockMode == .biometricOrPasscode)
            try VaultKeyManager.shared.changePasscode(
                currentPasscode: currentPasscode,
                newPasscode: newPasscode,
                allowBiometricOnlyUnlock: allowBioOnly
            )
            session.showToast("تم تغيير كلمة السر السرية بنجاح")
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ExportBackupPasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onConfirm: (String) -> Void

    @State private var password: String = ""
    @State private var confirm: String = ""
    @State private var errorText: String? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("كلمة سر لحماية ملف النسخة الاحتياطية (6 أحرف/أرقام+)", text: $password)
                    SecureField("تأكيد كلمة السر", text: $confirm)
                } header: {
                    Text("تشفير النسخة الاحتياطية")
                } footer: {
                    Text("احتفظ بكلمة السر هذه جيداً؛ لن يتمكن أي شخص من فتح ملف النسخة الاحتياطية بدونها.")
                }

                if let errorText {
                    Section {
                        Text(errorText).foregroundColor(.red).font(.footnote)
                    }
                }
            }
            .navigationTitle("نسخة احتياطية مشفّرة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إنشاء وتصدير") {
                        guard password.count >= 6 else {
                            errorText = "أدخل كلمة سر من 6 خانات على الأقل"
                            return
                        }
                        guard password == confirm else {
                            errorText = "كلمتا السر غير متطابقتين"
                            return
                        }
                        dismiss()
                        onConfirm(password)
                    }
                    .fontWeight(.bold)
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

private struct IntegrityReportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let report: VaultIntegrityReport

    var body: some View {
        NavigationStack {
            List {
                HStack {
                    Image(systemName: (report.databaseHealthy && report.corruptedFilesCount == 0 && report.missingFilesCount == 0) ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .font(.title)
                        .foregroundColor((report.databaseHealthy && report.corruptedFilesCount == 0 && report.missingFilesCount == 0) ? .green : .orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text((report.databaseHealthy && report.corruptedFilesCount == 0 && report.missingFilesCount == 0) ? "جميع ملفات الخزنة سليمة 100%" : "تم رصد ملاحظات أثناء الفحص")
                            .font(.headline)
                        Text(report.checkedAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.vertical, 4)

                row("سلامة قاعدة البيانات (SQLite WAL)", report.databaseHealthy ? "سليمة ✓" : "تحتاج إصلاح")
                row("إجمالي الملفات المسجلة", "\(report.totalItems)")
                row("الملفات السليمة (SHA-256 مطابق)", "\(report.verifiedItems)")
                row("ملفات مفقودة", "\(report.missingFilesCount)")
                row("ملفات تالفة", "\(report.corruptedFilesCount)")
                row("ملفات مؤقتة يتيمة تم تنظيفها", "\(report.orphanedFilesCleaned)")
                row("إجمالي المساحة المشفّرة", ByteCountFormatter.string(fromByteCount: report.totalEncryptedBytes, countStyle: .file))
            }
            .navigationTitle("تقرير سلامة الخزنة")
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

    private func row(_ label: String, _ val: String) -> some View {
        HStack {
            Text(label).foregroundColor(.secondary)
            Spacer()
            Text(val).fontWeight(.semibold)
        }
    }
}

private struct FailedAttemptsLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    let logs: [FailedAttemptLog]
    let onClear: () -> Void

    var body: some View {
        NavigationStack {
            Group {
                if logs.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 46))
                            .foregroundColor(.green)
                        Text("لا توجد محاولات دخول فاشلة مسجّلة")
                            .font(.headline)
                    }
                } else {
                    List(logs) { log in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(log.reason)
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.red)
                            Text(log.timestamp.formatted(date: .long, time: .standard))
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("سجل محاولات الدخول الخاطئة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                }
                if !logs.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("مسح السجل", role: .destructive) {
                            onClear()
                            dismiss()
                        }
                    }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}

private struct ActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
