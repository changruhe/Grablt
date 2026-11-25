import SwiftUI
import UIKit

/// 线性马达震动反馈
func hapticTap(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
    UIImpactFeedbackGenerator(style: style).impactOccurred()
}

struct ContentView: View {
    @StateObject private var vm = GrabViewModel()
    @State private var showLogin = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 20) {
                    header
                    inputCard
                    loginRow
                    if let status = vm.statusMessage {
                        statusRow(status)
                    }
                    ForEach(vm.results) { result in
                        ResultCard(result: result) { itemID in
                            vm.retry(resultID: result.id, itemID: itemID)
                        } onOpenPhotos: {
                            openPhotos()
                        } onOpenWeChat: {
                            openWeChat()
                        } onDelete: {
                            withAnimation {
                                vm.removeResult(result.id)
                            }
                        }
                    }
                    if vm.results.isEmpty && !vm.isExtracting {
                        hintCard
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
        }
        .alert("提示", isPresented: Binding(
            get: { vm.errorMessage != nil },
            set: { if !$0 { vm.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(vm.errorMessage ?? "")
        }
        .onAppear {
            vm.runAutotestIfNeeded()
        }
    }

    private func openPhotos() {
        openURL(URL(string: "photos-redirect://")!)
    }

    private func openWeChat() {
        openURL(URL(string: "weixin://")!)
    }

    private var header: some View {
        VStack(spacing: 6) {
            Image(systemName: "sparkles.rectangle.stack.fill")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .glassEffect(.regular, in: .circle)
                .frame(width: 84, height: 84)
            Text("取片")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
            Text("小红书 · 抖音 · 微博 · 快手 一键保存")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 24)
    }

    private var inputCard: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 14) {
                ZStack(alignment: .topLeading) {
                    if vm.text.isEmpty {
                        Text("粘贴小红书 / 抖音 / 微博 / 快手的分享文案或链接…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $vm.text)
                        .scrollContentBackground(.hidden)
                        .background(.clear)
                        .foregroundStyle(.primary)
                        .frame(minHeight: 96)
                }
                .padding(.horizontal, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))

                HStack(spacing: 10) {
                    Button {
                        hapticTap(.light)
                        vm.text = ""
                        withAnimation {
                            vm.clearResults()
                        }
                        CacheManager.clear()
                    } label: {
                        Label("清空", systemImage: "eraser")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.glass)

                    Spacer()

                    Button {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        if vm.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           let clipboard = UIPasteboard.general.string {
                            vm.text = clipboard
                        }
                        vm.extractAndSave()
                    } label: {
                        HStack(spacing: 8) {
                            if vm.isExtracting {
                                ProgressView()
                            } else {
                                Image(systemName: "doc.on.clipboard")
                            }
                            Text("粘贴并识别")
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(.horizontal, 10)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(vm.isExtracting)
                }
            }
        }
    }

    private var loginRow: some View {
        HStack(spacing: 8) {
            if LoginStore.shared.isLoggedIn {
                Label("小红书已登录", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                Spacer()
                Button("注销") {
                    LoginStore.shared.logout()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Button {
                    showLogin = true
                } label: {
                    Label("登录小红书获取无水印原图", systemImage: "person.crop.circle.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.blue)
                }
            }
        }
        .padding(.horizontal, 4)
        .sheet(isPresented: $showLogin) {
            LoginSheet()
        }
    }

    private func statusRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            if vm.isExtracting {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private var hintCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("怎么用", systemImage: "lightbulb")
                .font(.headline)
                .foregroundStyle(.primary)
            Text("1. 在小红书、抖音、微博或快手里点「分享 → 复制链接」\n2. 回到这里粘贴并点「开始提取」\n3. 视频、图片、Live Photo 会自动存入相册")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineSpacing(4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}

struct ResultCard: View {
    let result: ExtractionResult
    let onRetry: (UUID) -> Void
    let onOpenPhotos: () -> Void
    let onOpenWeChat: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                AsyncImage(url: URL(string: result.coverURL ?? "")) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        ZStack {
                            Rectangle().fill(Color(.tertiarySystemFill))
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(.rect(cornerRadius: 14))

                VStack(alignment: .leading, spacing: 4) {
                    Text(result.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        chip(result.platform.rawValue, color: platformColor)
                        chip(result.kindSummary, color: Color(.tertiarySystemFill))
                    }
                    if let author = result.author, !author.isEmpty {
                        Text("@\(author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button(role: .destructive) {
                    hapticTap(.light)
                    onDelete()
                } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            VStack(spacing: 8) {
                ForEach(Array(result.items.enumerated()), id: \.element.id) { index, item in
                    MediaRow(index: index, total: result.items.count, item: item) {
                        onRetry(item.id)
                    }
                }
            }

            if isComplete {
                HStack(spacing: 12) {
                    Spacer()
                    Button {
                        onOpenPhotos()
                    } label: {
                        Label("打开相册", systemImage: "photo.on.rectangle")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)

                    Button {
                        onOpenWeChat()
                    } label: {
                        Label("打开微信", systemImage: "message.fill")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    private var isComplete: Bool {
        !result.items.isEmpty && !result.items.contains { item in
            switch item.state {
            case .waiting, .downloading, .saving: return true
            case .saved, .failed: return false
            }
        }
    }

    private func chip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color, in: .capsule)
    }

    private var platformColor: Color {
        switch result.platform {
        case .xiaohongshu: return Color(hex: "FF2442").opacity(0.18)
        case .douyin: return Color(hex: "00C2C7").opacity(0.22)
        case .weibo: return Color(hex: "E6162D").opacity(0.16)
        case .kuaishou: return Color(hex: "FF7900").opacity(0.18)
        case .unknown: return Color(.tertiarySystemFill)
        }
    }
}

struct MediaRow: View {
    let index: Int
    let total: Int
    let item: MediaItem
    let onRetry: () -> Void

    private var label: String {
        total > 1 ? "\(item.kind.rawValue) \(index + 1)" : item.kind.rawValue
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: item.kind == .video ? "video.fill" : (item.kind == .livePhoto ? "livephoto" : "photo"))
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.12), in: .rect(cornerRadius: 8))
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                if let w = item.width, let h = item.height {
                    Text("\(w)×\(h)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                stateTrailing
            }
            stateDetail
        }
        .padding(10)
        .background(Color(.secondarySystemBackground).opacity(0.6), in: .rect(cornerRadius: 16))
    }

    @ViewBuilder
    private var stateTrailing: some View {
        switch item.state {
        case .saved:
            Label("已存入相册", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .labelStyle(.titleAndIcon)
        case .failed:
            Button("重试") {
                hapticTap(.light)
                onRetry()
            }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var stateDetail: some View {
        switch item.state {
        case .waiting:
            Text("排队中…")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .downloading(let p):
            VStack(alignment: .leading, spacing: 2) {
                ProgressView(value: p)
                Text("下载中 \(Int(p * 100))%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .saving:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("存入相册…")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message)
                .font(.caption2)
                .foregroundStyle(.red)
                .lineLimit(2)
        case .saved:
            EmptyView()
        }
    }
}

extension Color {
    init(hex: String) {
        var value: UInt64 = 0
        Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
