import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: Store
    #if os(macOS)
    @EnvironmentObject var updater: Updater
    #endif
    @AppStorage("lang") private var language = "ar"
    @AppStorage("autoplayNext") private var autoplay = true
    @AppStorage("refreshDays") private var refreshDays = 1
    @AppStorage("syncRepo") private var syncRepo = "falak-sync"
    @State private var syncToken = Secrets.string("syncToken")
    @State private var tmdbKey = Secrets.string("tmdb")
    @State private var confirmLogout = false

    var body: some View {
        Form {
                accountSection
                generalSection
                syncSection
                trendingSection
                #if os(macOS)
                updateSection
                #endif
                Section {
                    Button(L("مسح سجل المشاهدة", "Clear watch history")) { store.clearHistory() }
                    Button(L("تسجيل خروج", "Sign out"), role: .destructive) { confirmLogout = true }
                }
            }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 760)
        .task { await store.refreshInfo() }
            .confirmationDialog(L("تسجيل خروج؟", "Sign out?"), isPresented: $confirmLogout) {
                Button(L("خروج", "Sign out"), role: .destructive) { store.logout() }
        }
    }

    private var accountSection: some View {
        Section(L("الحساب", "Account")) {
            LabeledContent(L("المستخدم", "User"), value: store.account?.username ?? "")
            LabeledContent(L("السيرفر", "Server"), value: store.account?.server ?? "")
            if let date = store.info.expires {
                LabeledContent(L("الاشتراك لحد", "Expires"), value: date.formatted(date: .long, time: .omitted))
            }
            if !store.info.maxConnections.isEmpty {
                LabeledContent(L("الأجهزة المتصلة", "Connections"), value: "\(store.info.active) / \(store.info.maxConnections)")
            }
        }
    }

    private var generalSection: some View {
        Section(L("عام", "General")) {
            Picker("Language / اللغة", selection: $language) {
                Text("العربية").tag("ar")
                Text("English").tag("en")
            }
            Toggle(L("شغّل الحلقة التالية لوحدها", "Autoplay next episode"), isOn: $autoplay)
            Picker(L("تحديث المحتوى تلقائياً", "Auto refresh content"), selection: $refreshDays) {
                Text(L("متوقف", "Off")).tag(0)
                Text(L("كل يوم", "Every day")).tag(1)
                Text(L("كل يومين", "Every 2 days")).tag(2)
                ForEach(3...6, id: \.self) { days in
                    Text(L("كل \(days) أيام", "Every \(days) days")).tag(days)
                }
                Text(L("كل أسبوع", "Every week")).tag(7)
            }
            Button(L("حدّث المحتوى دلوقتي", "Refresh content now")) {
                Task {
                    for kind in Kind.allCases { await store.load(kind, force: true) }
                    await store.buildHome()
                }
            }
            if !store.loading.isEmpty { ProgressView() }
        }
    }

    private var syncSection: some View {
        Section {
            TextField(L("اسم الـ repo", "Repository name"), text: $syncRepo)
                .autocorrectionDisabled()
            SecureField(L("مفتاح GitHub", "GitHub token"), text: $syncToken)
            Button(L("احفظ وزامن", "Save and sync")) {
                Secrets.setString(syncToken, for: "syncToken")
                Task { await store.syncNow() }
            }
            if !store.syncStatus.isEmpty { Text(store.syncStatus).font(.footnote).foregroundStyle(.secondary) }
            Link(L("١. اعمل repo خاص", "1. Create a private repository"), destination: URL(string: "https://github.com/new?name=falak-sync&visibility=private")!)
            Link(L("٢. اعمل المفتاح", "2. Create the token"), destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!)
        } header: {
            Text(L("المزامنة بين الأجهزة", "Sync between devices"))
        } footer: {
            Text(L("المفتاح: Only select repositories ← falak-sync، والصلاحية Contents: Read and write.",
                   "Token: Only select repositories → falak-sync, permission Contents: Read and write."))
        }
    }

    private var trendingSection: some View {
        Section(L("التريند (TMDB)", "Trending (TMDB)")) {
            SecureField(L("مفتاح TMDB", "TMDB API key"), text: $tmdbKey)
            Button(L("احفظ", "Save")) {
                Secrets.setString(tmdbKey, for: "tmdb")
                Task { await store.buildHome() }
            }
            Link(L("هات مفتاح مجاني", "Get a free key"), destination: URL(string: "https://www.themoviedb.org/settings/api")!)
        }
    }

    #if os(macOS)
    private var updateSection: some View {
        Section(L("تحديث التطبيق", "App update")) {
            LabeledContent(L("النسخة", "Build"), value: "\(updater.current)")
            Button(L("دوّر على تحديث", "Check for updates")) { Task { await updater.check(manual: true) } }
            if updater.available != nil {
                Button(L("حدّث دلوقتي", "Update now")) { Task { await updater.install() } }
                    .disabled(updater.busy)
            }
            if !updater.message.isEmpty { Text(updater.message).font(.footnote).foregroundStyle(.secondary) }
        }
    }
    #endif
}
