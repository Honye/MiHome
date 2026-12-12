import SwiftUI

struct LoginView: View {
    @Environment(HomeStore.self) private var store
    let expired: Bool

    var body: some View {
        VStack(spacing: 16) {
            Text(expired ? "登录已失效" : "登录米家").font(.title2.bold())
            Text("打开手机上的米家 App 扫描二维码").foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(.white)
                if let image = store.qrImage {
                    Image(nsImage: image).resizable().interpolation(.none).padding(12)
                        .accessibilityLabel("登录二维码")
                } else if let error = store.loginError {
                    VStack(spacing: 12) {
                        Text(error).foregroundStyle(.black).multilineTextAlignment(.center)
                        Button("刷新二维码") { store.beginLogin() }
                    }.padding()
                } else { ProgressView().environment(\.colorScheme, .light) }
            }
            .frame(width: 240, height: 240)
            Text("登录凭据只保存在这台 Mac 的钥匙串中").font(.caption).foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { store.beginLogin() }
        .onDisappear { store.cancelLogin() }
    }
}
