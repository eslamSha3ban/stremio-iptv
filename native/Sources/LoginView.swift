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
                VStack(spacing: 18) {
                    AppLogo(size: 64)
                        .padding(.top, 30)
                    Text("Madar").font(.system(size: 30, weight: .bold))
                    Text(L("سجّل دخول بحساب Xtream", "Sign in with your Xtream account"))
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.dimText)
                    VStack(spacing: 0) {
                        field { TextField(L("رابط السيرفر (http://host:port)", "Server URL (http://host:port)"), text: $server) }
                        SettingsSep()
                        field { TextField(L("اسم المستخدم", "Username"), text: $username) }
                        SettingsSep()
                        field { SecureField(L("كلمة السر", "Password"), text: $password) }
                    }
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
                    if !error.isEmpty {
                        Text(error)
                            .font(.system(size: 13))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                    Button(action: submit) {
                        Group {
                            if busy { ProgressView().tint(.white) }
                            else { Text(L("دخول", "Sign in")).font(.system(size: 16, weight: .bold)) }
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .background(Capsule().fill(Theme.accent))
                    .disabled(busy || server.isEmpty)
                }
                .frame(maxWidth: 420)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .textFieldStyle(.plain)
            .font(.system(size: 16))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(14)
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
