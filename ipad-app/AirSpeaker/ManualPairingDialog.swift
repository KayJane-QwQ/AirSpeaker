import Network
import SwiftUI

struct ManualPairingDialog: View {
    @Binding var isPresented: Bool
    let onPair: (String) -> Void
    @State private var address = ""
    @FocusState private var focused: Bool

    private var host: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool { IPv4Address(host) != nil }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SectionHeading(title: "手动配对", icon: "desktopcomputer")
                    VStack(alignment: .leading, spacing: 10) {
                        Text("电脑的 IPv4 地址")
                            .font(.subheadline)
                            .foregroundColor(MD3.onSurfaceVariant)
                        TextField("例如 192.168.1.95", text: $address)
                            .keyboardType(.numbersAndPunctuation)
                            .disableAutocorrection(true)
                            .focused($focused)
                            .onSubmit(pair)
                            .padding(16)
                            .background(MD3.surface, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(focused ? MD3.primary : MD3.outline))
                    }
                    HStack {
                        Spacer()
                        Button("取消") { isPresented = false }
                            .buttonStyle(TonalButton(background: .clear))
                        Button("配对并连接", action: pair)
                            .buttonStyle(TonalButton(background: MD3.primary, foreground: MD3.onPrimary))
                            .disabled(!valid)
                            .opacity(valid ? 1 : 0.4)
                    }
                }
                .padding(24)
                .frame(maxWidth: 420)
                .background(MD3.surfaceContainerHigh, in: RoundedRectangle(cornerRadius: 28))
                .padding(16)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .background(Color.clear.contentShape(Rectangle()).onTapGesture { isPresented = false })
            }
        }
        .background(Color.black.opacity(0.62).ignoresSafeArea())
        .onAppear { focused = true }
        .accessibilityAction(.escape) { isPresented = false }
    }

    private func pair() {
        guard valid else { return }
        isPresented = false
        onPair(host)
    }
}

struct DiscoveryArtwork: View {
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size.height
            ZStack {
                ForEach(1...3, id: \.self) { ring in
                    Circle()
                        .stroke(MD3.primary.opacity(0.36 - Double(ring) * 0.09), lineWidth: 1)
                        .padding(size * CGFloat(3 - ring) * 0.10)
                }
                Circle().fill(MD3.tertiary).frame(width: 6, height: 6)
                    .offset(x: size * 0.35, y: -size * 0.19)
                Circle().fill(MD3.primary).frame(width: 5, height: 5)
                    .offset(x: -size * 0.44, y: size * 0.24)
                Circle().fill(MD3.primary.opacity(0.16))
                    .padding(size * 0.2)
                Image(systemName: "laptopcomputer")
                    .font(.system(size: size * 0.26, weight: .medium))
                    .foregroundColor(MD3.primary)
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity)
        }
        .accessibilityHidden(true)
    }
}
