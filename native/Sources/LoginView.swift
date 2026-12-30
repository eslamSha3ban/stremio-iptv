import SwiftUI

struct LoginView: View {
    @EnvironmentObject var store: Store
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var error = ""

    var body: some View {
        ZStack {
            Backdrop()
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "play.tv.fill").font(.system(size: 60)).foregroundStyle(Theme.accent)
                    Text("Madar").font(.largeTitle.bold())
                    Text(L("سجّل دخول بحساب Xtream", "Sign in with your Xtream account")).foregroundStyle(.secondary)
                    field { TextField(L("رابط السيرفر (http://host:port)", "Server URL (http://host:port)"), text: $server) }
                    field { TextField(L("اسم المستخدم", "Username"), text: $username) }
                    field { SecureField(L("كلمة السر", "Password"), text: $password) }
                    if !error.isEmpty {
                        Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                    Button(action: submit) {
                        Group {
                            if busy { ProgressView() } else { Text(L("دخول", "Sign in")).bold() }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .background(Theme.accent.opacity(0.85), in: Capsule())
                    .disabled(busy || server.isEmpty)
                }
                .frame(maxWidth: 420)
                .padding(24)
                .frame(maxWidth: .infinity)
                .padding(.top, 40)
            }
        }
    }

    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(14)
            .card(16)
            .onSubmit(submit)
    }

    private func submit() {
        guard !busy else { return }
        busy = true
        error = ""
        Task {
            do { try await store.login(server: server, username: username, password: password) }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
