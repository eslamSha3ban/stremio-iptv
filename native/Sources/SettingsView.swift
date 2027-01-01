import SwiftUI

enum SettingsPage: String, Hashable {
    case account, appearance, content, playback, sync, advanced

    var title: String {
        switch self {
        case .account: return L("الحساب", "Account")
        case .appearance: return L("المظهر", "Appearance")
        case .content: return L("المحتوى", "Content")
        case .playback: return L("التشغيل", "Playback")
        case .sync: return L("المزامنة", "Sync")
        case .advanced: return L("متقدم", "Advanced")
        }
    }
    var icon: String {
        switch self {
        case .account: return "person.crop.circle.fill"
        case .appearance: return "paintpalette.fill"
        case .content: return "square.stack.fill"
        case .playback: return "play.fill"
        case .sync: return "arrow.triangle.2.circlepath"
        case .advanced: return "gearshape.2.fill"
        }
    }
    var color: Color {
        switch self {
        case .account: return Theme.accent
        case .appearance: return .indigo
        case .content: return .orange
        case .playback: return .red
        case .sync: return .green
        case .advanced: return .gray
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    var body: some View {
        Form {
            Section {
                row(.account, detail: store.account?.username ?? "")
            }
            Section { row(.appearance); row(.content) }
            Section { row(.playback) }
            Section { row(.sync) }
            Section { row(.advanced) }
            Section {
            } footer: {
                Text(version).frame(maxWidth: .infinity)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    /// Shows which build is installed: the second number goes up with every GitHub build.
    private var version: String {
        let info = Bundle.main.infoDictionary
        let name = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "Madar \(name) (\(build))"
    }

    private func row(_ page: SettingsPage, detail: String = "") -> some View {
        Button { nav.go(.prefs(page)) } label: {
            HStack(spacing: 14) {
                Image(systemName: page.icon)
                    .foregroundStyle(page.color)
                    .frame(width: 34, height: 34)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading) {
                    Text(page.title).foregroundStyle(.primary)
                    if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
            }
        }
    }
}

struct SettingsPageView: View {
    @EnvironmentObject var store: Store
    let page: SettingsPage
    @AppStorage("lang") private var language = "ar"
    @AppStorage("theme") private var theme = "dark"
    @AppStorage("autoplayNext") private var autoplay = true
    @AppStorage("refreshDays") private var refreshDays = 1
    @AppStorage("syncRepo") private var syncRepo = "falak-sync"
    @State private var syncToken = Secrets.string("syncToken")
    @State private var tmdbKey = Secrets.string("tmdb")
    @State private var confirmLogout = false
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var connected = Stremio.connected

    var body: some View {
        Form {
            switch page {
            case .account:
                accountSection
                Section {
                    Button(L("تسجيل خروج", "Sign out"), role: .destructive) { confirmLogout = true }
                }
            case .appearance:
                Section {
                    Picker(L("المظهر", "Theme"), selection: $theme) {
                        Label(L("غامق", "Dark"), systemImage: "moon.fill").tag("dark")
                        Label(L("فاتح", "Light"), systemImage: "sun.max.fill").tag("light")
                    }
                    .pickerStyle(.inline)
                }
                Section {
                    Picker("Language / اللغة", selection: $language) {
                        Text("العربية").tag("ar")
                        Text("English").tag("en")
                    }
                }
            case .content: contentSection
            case .playback:
                Section { Toggle(L("شغّل الحلقة التالية لوحدها", "Autoplay next episode"), isOn: $autoplay) }
            case .sync:
                stremioSection
                syncSection
            case .advanced:
                trendingSection
                Section { Button(L("مسح سجل المشاهدة", "Clear watch history")) { store.clearHistory() } }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .task { if page == .account { await store.refreshInfo() } }
        .confirmationDialog(L("تسجيل خروج؟", "Sign out?"), isPresented: $confirmLogout) {
            Button(L("خروج", "Sign out"), role: .destructive) {
                Stremio.logout()
                store.logout()
            }
        }
    }

    private var stremioSection: some View {
        Section {
            if connected {
                Button(L("زامن دلوقتي", "Sync now")) { Task { await store.stremioSync(force: true) } }
                Button(L("افصل حساب ستريمو", "Disconnect Stremio"), role: .destructive) {
                    Stremio.logout()
                    connected = false
                }
            } else {
                TextField(L("الإيميل", "Email"), text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(L("كلمة السر", "Password"), text: $password)
                Button(L("دخول", "Sign in")) {
                    busy = true
                    Task {
                        do {
                            try await Stremio.login(email: email.trimmingCharacters(in: .whitespaces), password: password)
                            password = ""
                            connected = true
                            await store.stremioSync(force: true)
                        } catch {
                            store.stremioStatus = error.localizedDescription
                        }
                        busy = false
                    }
                }
                .disabled(busy || email.isEmpty || password.isEmpty)
            }
            if !store.stremioStatus.isEmpty { Text(store.stremioStatus).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text(L("حساب ستريمو", "Stremio account"))
        } footer: {
            Text(L("للمتابعة بس. المحتوى من سيرفر IPTV بتاعك.", "Watch progress only. Content comes from your IPTV server."))
        }
    }

    private var contentSection: some View {
        Section {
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
}
