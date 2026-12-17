import AppKit
import SwiftUI

/// What the views need from the floating panel.
@MainActor
struct PanelActions {
    var beginDrag: () -> Void
    var drag: () -> Void
    var endDrag: () -> Void
    var resetPosition: () -> Void
}

private let timeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
private let dayTimeFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f }()

struct RootView: View {
    @ObservedObject var model: AppModel
    let actions: PanelActions

    var body: some View {
        Group {
            if model.expanded { ExpandedView(model: model, actions: actions) } else { PillView(model: model, actions: actions) }
        }
        .fixedSize()
        .contextMenu { MenuItems(model: model, actions: actions) }
    }
}

/// Moves the window with the mouse; taps (< 3pt of movement) still reach buttons.
private struct WindowDrag: ViewModifier {
    let actions: PanelActions
    @State private var dragging = false
    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { _ in
                    if !dragging { dragging = true; actions.beginDrag() }
                    actions.drag()
                }
                .onEnded { _ in dragging = false; actions.endDrag() }
        )
    }
}

private extension View {
    func windowDrag(_ a: PanelActions) -> some View { modifier(WindowDrag(actions: a)) }
}

struct MenuItems: View {
    @ObservedObject var model: AppModel
    let actions: PanelActions
    var body: some View {
        Button("立即刷新") { Task { await model.refreshIP() }; model.refreshStorage() }
        Button(model.expanded ? "最小化" : "展开") { model.expanded.toggle() }
        Button("回到右上角") { actions.resetPosition() }
        Divider()
        Button(model.launchAtLogin ? "✓ 开机自动启动" : "开机自动启动") { model.toggleLaunchAtLogin() }
        Button("清空 IP 变化记录") { model.clearHistory() }
        Divider()
        Button("退出 PulseBar") { NSApp.terminate(nil) }
    }
}

// MARK: - Collapsed pill

struct PillView: View {
    @ObservedObject var model: AppModel
    let actions: PanelActions

    var body: some View {
        HStack(spacing: 6) {
            if model.pendingChange != nil {
                Circle().fill(.orange).frame(width: 7, height: 7)
            }
            Text(model.offline ? "⚠️" : (model.current?.flag ?? "🌐")).font(.system(size: 15))
            if let root = model.rootVolume {
                Text(Bytes.short(StorageReader.totalAvailable(model.volumes)))
                    .font(.system(size: 12, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(root.usedFraction > 0.9 ? .red : .primary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(Glass())
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(model.pendingChange != nil ? Color.orange : Color.white.opacity(0.15), lineWidth: 1))
        .contentShape(Capsule())
        .onTapGesture { model.expanded = true }
        .windowDrag(actions)
        .help(pillTooltip)
        .padding(4)   // room for the shadow
    }

    private var pillTooltip: String {
        var s = model.current.map { "\($0.ip) · \($0.place)" } ?? "正在获取出口 IP…"
        if model.volumes.count > 1 { s += "\n共可用 \(Bytes.string(StorageReader.totalAvailable(model.volumes)))" }
        for v in model.volumes { s += "\n\(v.name) 可用 \(Bytes.string(v.available))" }
        return s + "\n点击展开，拖动可移动"
    }
}

// MARK: - Expanded card

struct ExpandedView: View {
    @ObservedObject var model: AppModel
    let actions: PanelActions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let change = model.pendingChange { ChangeBanner(from: change.from, to: change.to) { model.acknowledgeChange() } }
            NetworkSection(model: model)
            Divider().opacity(0.5)
            HistorySection(model: model)
            Divider().opacity(0.5)
            StorageSection(volumes: model.volumes)
        }
        .padding(14)
        .frame(width: 310)
        .background(Glass())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .padding(4)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("PulseBar").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            Spacer()
            IconButton(symbol: "arrow.clockwise", help: "立即刷新", spinning: model.checking) {
                Task { await model.refreshIP() }
                model.refreshStorage()
            }
            Menu {
                MenuItems(model: model, actions: actions)
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 13))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("更多")
            IconButton(symbol: "minus.circle", help: "最小化") { model.expanded = false }
        }
        .contentShape(Rectangle())
        .windowDrag(actions)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var spinning = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(spinning ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: spinning)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

struct ChangeBanner: View {
    let from: IPSnapshot
    let to: IPSnapshot
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text("出口 IP 已变化 · \(timeFmt.string(from: to.time))").font(.system(size: 12, weight: .semibold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("从 \(from.flag) \(from.ip)")
                    Text("到 \(to.flag) \(to.ip)")
                }
                .font(.system(size: 11).monospaced())
                if from.countryCode != to.countryCode {
                    Text("国家：\(from.countryName) → \(to.countryName)").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button("知道了", action: dismiss).controlSize(.small)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.orange.opacity(0.16)))
    }
}

struct NetworkSection: View {
    @ObservedObject var model: AppModel
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("出口网络", systemImage: "globe.asia.australia").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            if let cur = model.current {
                HStack(alignment: .center, spacing: 10) {
                    Text(cur.flag).font(.system(size: 34))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(cur.ip).font(.system(size: 15, weight: .semibold).monospaced()).textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(cur.ip, forType: .string)
                                copied = true
                                Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                            } label: {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc").font(.system(size: 11))
                            }
                            .buttonStyle(.borderless)
                            .help("复制 IP")
                        }
                        Text(cur.place).font(.system(size: 12))
                        if let isp = cur.isp, !isp.isEmpty {
                            Text(isp).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            } else {
                Text(model.offline ? "无法获取出口 IP" : "正在获取出口 IP…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            statusLine
        }
    }

    private var statusLine: some View {
        HStack(spacing: 4) {
            Circle().fill(model.offline ? Color.red : Color.green).frame(width: 6, height: 6)
            if model.offline {
                Text("网络不可用，显示的是上次结果").foregroundStyle(.red)
            } else if let t = model.lastChecked {
                Text("每 15 秒检查 · 上次 \(timeFmt.string(from: t))").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 10))
    }
}

struct HistorySection: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("IP 变化记录", systemImage: "clock.arrow.circlepath").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Text(model.changeCount == 0 ? "暂无变化" : "共变化 \(model.changeCount) 次").font(.system(size: 10)).foregroundStyle(.secondary)
            }
            if model.history.isEmpty {
                Text("还没有记录").font(.system(size: 11)).foregroundStyle(.secondary)
            } else if model.history.count <= 5 {
                rows
            } else {
                ScrollView { rows }.frame(height: 128)
            }
        }
    }

    private var rows: some View {
        VStack(spacing: 4) {
            ForEach(Array(model.history.enumerated()), id: \.element.id) { i, s in
                HStack(spacing: 6) {
                    Text(s.flag).font(.system(size: 13))
                    Text(s.ip).font(.system(size: 11).monospaced()).lineLimit(1)
                    Text(s.countryName).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if i == 0 {
                        Text("当前").font(.system(size: 9, weight: .semibold)).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.25)))
                    }
                    Text(dayTimeFmt.string(from: s.time)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                }
                .help([s.place, s.isp].compactMap { $0 }.joined(separator: " · "))
            }
        }
    }
}

struct StorageSection: View {
    let volumes: [VolumeInfo]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("存储空间", systemImage: "internaldrive").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            ForEach(volumes) { v in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(v.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                        if !v.isInternal { Text("外置").font(.system(size: 9)).foregroundStyle(.secondary) }
                        Spacer()
                        Text("可用 \(Bytes.string(v.available))").font(.system(size: 11, weight: .semibold).monospacedDigit())
                    }
                    ProgressView(value: v.usedFraction).tint(tint(v)).controlSize(.small)
                    Text("已用 \(Bytes.string(v.used))（\(Int((v.usedFraction * 100).rounded()))%）· 共 \(Bytes.string(v.total))")
                        .font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if volumes.isEmpty { Text("读取不到磁盘信息").font(.system(size: 11)).foregroundStyle(.secondary) }
        }
    }

    private func tint(_ v: VolumeInfo) -> Color {
        v.usedFraction > 0.9 ? .red : v.usedFraction > 0.75 ? .orange : .accentColor
    }
}

/// Frosted HUD background that follows light / dark mode.
struct Glass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}
