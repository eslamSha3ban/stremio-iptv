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
        case .account: return "person.fill"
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
        case .appearance: return Color(red: 0.42, green: 0.40, blue: 0.95)
        case .content: return Color(red: 0.95, green: 0.58, blue: 0.20)
        case .playback: return Color(red: 0.92, green: 0.32, blue: 0.36)
        case .sync: return Color(red: 0.25, green: 0.66, blue: 0.42)
        case .advanced: return Color(red: 0.48, green: 0.49, blue: 0.55)
        }
    }
}

// MARK: - The pieces every settings page is built from

struct SettingsCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) { content }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
    }
}

struct SettingsSep: View {
    var body: some View {
        Rectangle().fill(Theme.line.opacity(0.8))
            .frame(height: 1)
            .padding(.leading, 57)
    }
}

struct SettingsChip: View {
    let icon: String
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(color)
            .frame(width: 30, height: 30)
            .overlay {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// A row that opens another page.
struct NavRow: View {
    let icon: String
    let color: Color
    let title: String
    var detail = ""
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                SettingsChip(icon: icon, color: color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 16, weight: .medium))
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 13)).foregroundStyle(Theme.dimText)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.dimText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A row that only states a fact.
struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title).font(.system(size: 16, weight: .medium))
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 15))
                .foregroundStyle(Theme.dimText)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }
}

struct ToggleRow: View {
    let icon: String
    let color: Color
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 13) {
            SettingsChip(icon: icon, color: color)
            Text(title).font(.system(size: 16, weight: .medium))
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).labelsHidden().tint(Theme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }
}

/// A row whose value opens a dark list of choices.
struct MenuRow: View {
    let icon: String
    let color: Color
    let title: String
    let value: String
    let options: [(id: String, title: String)]
    var pick: (String) -> Void

    var body: some View {
        Menu {
            ForEach(options, id: \.id) { option in
                Button(option.title) { pick(option.id) }
            }
        } label: {
            HStack(spacing: 13) {
                SettingsChip(icon: icon, color: color)
                Text(title).font(.system(size: 16, weight: .medium))
                Spacer(minLength: 8)
                Text(value).font(.system(size: 15)).foregroundStyle(Theme.dimText).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.dimText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct FieldRow: View {
    let title: String
    var placeholder = ""
    @Binding var text: String
    var secure = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.dimText)
            Group {
                if secure { SecureField(placeholder, text: $text) }
                else { TextField(placeholder, text: $text) }
            }
            .font(.system(size: 16))
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(placeholder.lowercased().contains("http") ? .URL : .default)
            #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }
}

struct ActionRow: View {
    let icon: String
    let color: Color
    let title: String
    var destructive = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                SettingsChip(icon: icon, color: color)
                Text(title)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(destructive ? Color.red : Color.primary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            ScrollView {
                VStack(spacing: 14) {
                    SettingsCard {
                        NavRow(icon: SettingsPage.account.icon, color: SettingsPage.account.color,
                               title: SettingsPage.account.title,
                               detail: store.account?.username ?? "") { nav.go(.prefs(.account)) }
                    }
                    SettingsCard {
                        row(.appearance)
                        SettingsSep()
                        row(.content)
                    }
                    SettingsCard { row(.playback) }
                    SettingsCard { row(.sync) }
                    SettingsCard { row(.advanced) }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 120)
            }
        }
    }

    private func row(_ page: SettingsPage) -> some View {
        NavRow(icon: page.icon, color: page.color, title: page.title) { nav.go(.prefs(page)) }
    }
}

struct SettingsPageView: View {
    let page: SettingsPage
    @EnvironmentObject var store: Store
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
        VStack(spacing: 0) {
            TopBar()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(page.title)
                        .font(.system(size: 32, weight: .bold))
                        .padding(.horizontal, 20)
                        .padding(.top, 2)
                    content
                }
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
        }
        .task { if page == .account { await store.refreshInfo() } }
        .confirmationDialog(L("تسجيل خروج؟", "Sign out?"), isPresented: $confirmLogout) {
            Button(L("خروج", "Sign out"), role: .destructive) {
                Stremio.logout()
                store.logout()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .account: accountPage
        case .appearance: appearancePage
        case .content: contentPage
        case .playback: playbackPage
        case .sync: syncPage
        case .advanced: advancedPage
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        SettingsCard { content() }
            .padding(.horizontal, 16)
    }

    private var accountPage: some View {
        VStack(spacing: 14) {
            card {
                InfoRow(title: L("المستخدم", "User"), value: store.account?.username ?? "")
                SettingsSep()
                InfoRow(title: L("السيرفر", "Server"), value: store.account?.server ?? "")
                if let date = store.info.expires {
                    SettingsSep()
                    InfoRow(title: L("الاشتراك لحد", "Expires"),
                            value: date.formatted(date: .long, time: .omitted))
                }
                if !store.info.maxConnections.isEmpty {
                    SettingsSep()
                    InfoRow(title: L("الأجهزة المتصلة", "Connections"),
                            value: "\(store.info.active) / \(store.info.maxConnections)")
                }
            }
            card {
                ActionRow(icon: "rectangle.portrait.and.arrow.right", color: Color(red: 0.85, green: 0.28, blue: 0.30),
                          title: L("تسجيل خروج", "Sign out"), destructive: true) { confirmLogout = true }
            }
        }
    }

    private var appearancePage: some View {
        VStack(spacing: 14) {
            card {
                MenuRow(icon: "globe", color: SettingsPage.appearance.color,
                        title: L("اللغة", "Language"),
                        value: language == "en" ? "English" : "العربية",
                        options: [("ar", "العربية"), ("en", "English")]) { language = $0 }
                SettingsSep()
                MenuRow(icon: "circle.lefthalf.filled", color: SettingsPage.appearance.color,
                        title: L("الثيم", "Theme"),
                        value: theme == "light" ? L("فاتح", "Light") : L("غامق", "Dark"),
                        options: [("dark", L("غامق", "Dark")), ("light", L("فاتح", "Light"))]) { theme = $0 }
            }
        }
    }

    private var contentPage: some View {
        VStack(spacing: 14) {
            card {
                MenuRow(icon: "arrow.clockwise", color: SettingsPage.content.color,
                        title: L("تحديث المحتوى تلقائياً", "Auto refresh content"),
                        value: refreshLabel,
                        options: [("0", L("متوقف", "Off")), ("1", L("كل يوم", "Every day")),
                                  ("2", L("كل يومين", "Every 2 days")), ("3", L("كل ٣ أيام", "Every 3 days")),
                                  ("7", L("كل أسبوع", "Every week"))]) { refreshDays = Int($0) ?? 1 }
            }
            card {
                ActionRow(icon: "square.and.arrow.down", color: SettingsPage.content.color,
                          title: L("حدّث المحتوى دلوقتي", "Refresh content now")) {
                    Task {
                        for kind in Kind.allCases { await store.load(kind, force: true) }
                        await store.buildHome()
                    }
                }
            }
            if !store.loading.isEmpty {
                ProgressView().padding(.horizontal, 20)
            }
        }
    }

    private var refreshLabel: String {
        switch refreshDays {
        case 0: return L("متوقف", "Off")
        case 1: return L("كل يوم", "Every day")
        case 2: return L("كل يومين", "Every 2 days")
        case 7: return L("كل أسبوع", "Every week")
        default: return L("كل \(refreshDays) أيام", "Every \(refreshDays) days")
        }
    }

    private var playbackPage: some View {
        card {
            ToggleRow(icon: "forward.end.fill", color: SettingsPage.playback.color,
                      title: L("شغّل الحلقة التالية لوحدها", "Autoplay next episode"),
                      isOn: $autoplay)
        }
    }

    private var syncPage: some View {
        VStack(spacing: 14) {
            card {
                if connected {
                    ActionRow(icon: "arrow.triangle.2.circlepath", color: SettingsPage.sync.color,
                              title: L("زامن دلوقتي", "Sync now")) {
                        Task { await store.stremioSync(force: true) }
                    }
                    SettingsSep()
                    ActionRow(icon: "person.crop.circle.badge.xmark", color: Color(red: 0.85, green: 0.28, blue: 0.30),
                              title: L("افصل حساب ستريمو", "Disconnect Stremio"), destructive: true) {
                        Stremio.logout()
                        connected = false
                    }
                } else {
                    FieldRow(title: L("الإيميل", "Email"), placeholder: "you@example.com", text: $email)
                    SettingsSep()
                    FieldRow(title: L("كلمة السر", "Password"), placeholder: "••••••••", text: $password, secure: true)
                    SettingsSep()
                    ActionRow(icon: "person.badge.key.fill", color: SettingsPage.sync.color,
                              title: busy ? L("بيدخل…", "Signing in…") : L("دخول", "Sign in")) {
                        guard !busy, !email.isEmpty, !password.isEmpty else { return }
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
                }
                if !store.stremioStatus.isEmpty {
                    SettingsSep()
                    Text(store.stremioStatus)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dimText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                }
            }
            card {
                FieldRow(title: L("اسم الـ repo", "Repository name"), placeholder: "falak-sync", text: $syncRepo)
                SettingsSep()
                FieldRow(title: L("مفتاح GitHub", "GitHub token"), placeholder: "github_pat_…", text: $syncToken, secure: true)
                SettingsSep()
                ActionRow(icon: "arrow.triangle.2.circlepath", color: SettingsPage.sync.color,
                          title: L("احفظ وزامن", "Save and sync")) {
                    Secrets.setString(syncToken, for: "syncToken")
                    Task { await store.syncNow() }
                }
                if !store.syncStatus.isEmpty {
                    SettingsSep()
                    Text(store.syncStatus)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.dimText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                }
            }
            card {
                Link(destination: URL(string: "https://github.com/new?name=falak-sync&visibility=private")!) {
                    linkRow(L("١. اعمل repo خاص", "1. Create a private repository"))
                }
                SettingsSep()
                Link(destination: URL(string: "https://github.com/settings/personal-access-tokens/new")!) {
                    linkRow(L("٢. اعمل المفتاح", "2. Create the token"))
                }
            }
        }
    }

    private var advancedPage: some View {
        VStack(spacing: 14) {
            card {
                FieldRow(title: L("مفتاح TMDB", "TMDB API key"), placeholder: "api key", text: $tmdbKey, secure: true)
                SettingsSep()
                ActionRow(icon: "checkmark.circle.fill", color: SettingsPage.advanced.color,
                          title: L("احفظ المفتاح", "Save key")) {
                    Secrets.setString(tmdbKey, for: "tmdb")
                    Task { await store.buildHome() }
                }
                SettingsSep()
                Link(destination: URL(string: "https://www.themoviedb.org/settings/api")!) {
                    linkRow(L("هات مفتاح مجاني", "Get a free key"))
                }
            }
            card {
                ActionRow(icon: "trash.fill", color: Color(red: 0.85, green: 0.28, blue: 0.30),
                          title: L("مسح سجل المشاهدة", "Clear watch history"), destructive: true) {
                    store.clearHistory()
                }
            }
        }
    }

    private func linkRow(_ title: String) -> some View {
        HStack(spacing: 13) {
            SettingsChip(icon: "link", color: SettingsPage.advanced.color)
            Text(title).font(.system(size: 16, weight: .medium)).foregroundStyle(.primary)
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.dimText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}
