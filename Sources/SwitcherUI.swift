import AppKit
import SwiftUI

final class SwitcherModel: ObservableObject {
    @Published var tabs: [ChromeTab] = []
    @Published var selection = 0
    var icon: (ChromeTab) -> NSImage? = { _ in nil }
    var onPick: (Int) -> Void = { _ in }
}

enum Metrics {
    static let width: CGFloat = 580
    static let rowHeight: CGFloat = 48
    static let rowSpacing: CGFloat = 2
    static let padding: CGFloat = 8
    static let maxVisibleRows = 9

    static func height(rows: Int) -> CGFloat {
        let n = CGFloat(min(max(rows, 1), maxVisibleRows))
        return n * rowHeight + (n - 1) * rowSpacing + padding * 2
    }
}

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: Metrics.rowSpacing) {
                    ForEach(Array(model.tabs.enumerated()), id: \.element.id) { i, tab in
                        TabRow(tab: tab, icon: model.icon(tab), selected: i == model.selection)
                            .id(tab.id)
                            .onTapGesture { model.onPick(i) }
                    }
                }
                .padding(Metrics.padding)
            }
            .onChange(of: model.selection) { _, new in
                guard model.tabs.indices.contains(new) else { return }
                proxy.scrollTo(model.tabs[new].id, anchor: .center)
            }
            .onChange(of: model.tabs) { _, tabs in
                guard tabs.indices.contains(model.selection) else { return }
                proxy.scrollTo(tabs[model.selection].id, anchor: .center)
            }
        }
        .frame(width: Metrics.width, height: Metrics.height(rows: model.tabs.count))
    }
}

struct TabRow: View {
    let tab: ChromeTab
    let icon: NSImage?
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "globe").resizable().scaledToFit().padding(2)
                        .foregroundStyle(selected ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .frame(width: 20, height: 20)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(tab.title.isEmpty ? tab.host : tab.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1).truncationMode(.tail)
                Text(tab.host)
                    .font(.system(size: 11))
                    .foregroundStyle(selected ? Color.white.opacity(0.75) : Color.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 12)
        .frame(height: Metrics.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor : Color.clear)
        )
        .contentShape(Rectangle())
    }
}

/// Borderless, non-activating floating panel: Chrome keeps keyboard focus.
final class SwitcherPanel: NSPanel {
    init(model: SwitcherModel) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Metrics.width, height: 200),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 16
        blur.layer?.cornerCurve = .continuous
        blur.layer?.masksToBounds = true
        blur.layer?.borderWidth = 0.5
        blur.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        let host = NSHostingView(rootView: SwitcherView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
            host.topAnchor.constraint(equalTo: blur.topAnchor),
            host.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
        ])
        contentView = blur
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Centers the panel in the upper part of the screen containing `chromeBounds`.
    func place(rows: Int, near chromeBounds: CGRect) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let center = CGPoint(x: chromeBounds.midX, y: primaryHeight - chromeBounds.midY) // to Cocoa coords
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        let h = Metrics.height(rows: rows)
        let x = vf.midX - Metrics.width / 2
        let y = vf.minY + vf.height * 0.62 - h / 2
        setFrame(NSRect(x: x, y: y, width: Metrics.width, height: h), display: true)
    }
}

/// Small "Copied URL" confirmation near the bottom of the screen. Never takes focus.
final class ToastPanel: NSPanel {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 260, height: 54),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)

        let blur = NSVisualEffectView()
        blur.material = .hudWindow; blur.blendingMode = .behindWindow; blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 14; blur.layer?.cornerCurve = .continuous; blur.layer?.masksToBounds = true

        let icon = NSImageView(image: NSImage(systemSymbolName: "link", accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = .controlAccentColor
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 11); detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        let text = NSStackView(views: [titleLabel, detail]); text.orientation = .vertical; text.alignment = .leading; text.spacing = 1
        let row = NSStackView(views: [icon, text]); row.spacing = 10; row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        blur.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: blur.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(lessThanOrEqualTo: blur.trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: blur.centerYAnchor),
        ])
        contentView = blur
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ t: String, detail d: String) {
        titleLabel.stringValue = t
        detail.stringValue = d
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = screen.visibleFrame
        setFrame(NSRect(x: vf.midX - 130, y: vf.minY + 90, width: 260, height: 54), display: true)
        alphaValue = 1
        orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ $0.duration = 0.25; self?.animator().alphaValue = 0 },
                                                 completionHandler: { self?.orderOut(nil) })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
    }
}
