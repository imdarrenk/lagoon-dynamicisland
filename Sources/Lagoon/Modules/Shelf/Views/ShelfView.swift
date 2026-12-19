import AppKit
import ImageIO
import SwiftUI

/// UI state of the Shelf tab, kept outside the view so ⌃⌘V can preset it.
@MainActor
final class ShelfUIState: ObservableObject {
    enum Filter: String, CaseIterable, Identifiable {
        case shelf, clipboard
        var id: String { rawValue }
        var title: String { self == .shelf ? "Shelf" : "Clipboard" }
    }

    @Published var filter: Filter = .shelf { didSet { if filter != oldValue { selection.removeAll() } } }
    @Published var query = ""
    /// Cards picked with ⌘ / ⇧-click or Select All; dragging one of them
    /// takes them all.
    @Published var selection: Set<UUID> = []
    private var anchor: UUID?
    /// Bumped to ask the search field to take keyboard focus.
    @Published private(set) var focusToken = 0
    /// Set by the window manager: makes the panel able to take key status.
    var wantsKeyboard: (() -> Void)?

    func requestFocus() { focusToken += 1 }

    func toggle(_ id: UUID) {
        if selection.remove(id) == nil { selection.insert(id) }
        anchor = id
    }

    /// ⇧-click: everything between the last picked card and this one.
    func extend(to id: UUID, in order: [UUID]) {
        guard let a = anchor, let i = order.firstIndex(of: a), let j = order.firstIndex(of: id) else {
            toggle(id)
            return
        }
        selection.formUnion(order[min(i, j)...max(i, j)])
    }

    func selectAll(_ ids: [UUID]) {
        selection = Set(ids)
        anchor = ids.first
    }
}

/// The Shelf tab: round glass buttons in the band beside the notch
/// (select, search / clipboard, clear) and a row of large previews with
/// name and size. Click copies, drag takes the item out, right-click for more.
struct ShelfView: View {
    @ObservedObject var store: ShelfStore
    @ObservedObject var ui: ShelfUIState
    let drop: DropCoordinator
    let controller: IslandController
    let layout: IslandLayout

    private let searchOpen = State(initialValue: false)
    private let shareAnchor = AnchorBox()

    var body: some View {
        let items = visibleItems
        VStack(spacing: 0) {
            header(items: items)
                .frame(height: layout.notch.height)
                .padding(.top, 4)
            if items.isEmpty {
                empty
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            ShelfCard(item: item, store: store, ui: ui, visible: items, drop: drop, controller: controller)
                                .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.top, 10)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .onChange(of: ui.focusToken) { _, _ in
            withAnimation(Motion.small) { searchOpen.wrappedValue = true }
        }
    }

    private var visibleItems: [ShelfItem] {
        let base = ui.filter == .shelf ? store.held : store.history
        let q = ui.query.trimmingCharacters(in: .whitespaces)
        let filtered = q.isEmpty ? base : base.filter { $0.searchText.localizedCaseInsensitiveContains(q) }
        return filtered.filter(\.pinned) + filtered.filter { !$0.pinned }
    }

    private func header(items: [ShelfItem]) -> some View {
        let count = items.count
        let picked = items.filter { ui.selection.contains($0.id) }.count
        let searching = searchOpen.wrappedValue || !ui.query.isEmpty
        let side = (layout.expanded.width - layout.notch.width) / 2 - layout.expandedInset - 10
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                // Select All ↔ Deselect; with a selection, any picked card drags them all.
                circleButton(picked > 0 ? "checkmark.circle.fill" : "checkmark",
                             tint: picked > 0 ? .accentColor : .white,
                             help: picked > 0 ? "Deselect All"
                                              : "Select All") {
                    if picked > 0 { ui.selection.removeAll() } else { ui.selectAll(items.map(\.id)) }
                }
                .opacity(count < 2 ? 0.35 : 1)
                .disabled(count < 2)
                if searching {
                    ShelfSearchField(ui: ui, onSubmit: copyFirst, onCancel: {
                        if ui.query.isEmpty { withAnimation(Motion.small) { searchOpen.wrappedValue = false } }
                        else { controller.collapse() }
                    })
                    .glassField()
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .leading)))
                } else {
                    circleButton("magnifyingglass", help: "Search") {
                        searchOpen.wrappedValue = true
                        ui.requestFocus()
                    }
                }
                Spacer(minLength: 0)
            }
            .frame(width: side, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                circleButton("square.and.arrow.up", help: picked > 0 ? "Share" : "Select Items to Share") {
                    guard let view = shareAnchor.view else { return }
                    let chosen = items.filter { ui.selection.contains($0.id) }
                    ShelfShare(chosen, store: store, controller: controller)?.show(from: view)
                }
                .background(ViewAnchor(box: shareAnchor))
                .opacity(picked == 0 ? 0.35 : 1)
                .disabled(picked == 0)
                circleButton(ui.filter == .clipboard ? "doc.on.clipboard.fill" : "doc.on.clipboard",
                             tint: ui.filter == .clipboard ? .accentColor : .white,
                             help: ui.filter == .clipboard ? "Show Shelf" : "Show Clipboard History") {
                    ui.filter = ui.filter == .shelf ? .clipboard : .shelf
                }
                circleButton("trash", help: picked > 0 ? "Remove Selected Items" : "Clear Unpinned Items") {
                    if picked > 0 {
                        store.remove(ids: Set(items.map(\.id)).intersection(ui.selection))
                        ui.selection.removeAll()
                    } else {
                        store.clear(ui.filter == .shelf ? .held : .clipboard)
                    }
                }
                .opacity(count == 0 ? 0.35 : 1)
                .disabled(count == 0)
            }
            .frame(width: side, alignment: .trailing)
        }
        .animation(Motion.small, value: searching)
        .animation(Motion.small, value: picked)
        .animation(Motion.small, value: ui.filter)
    }

    private func circleButton(_ symbol: String, tint: Color = .white, help: String,
                              action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(Motion.small) { action() }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 30, height: 30)
                .background { GlassCircle() }
                .contentShape(Circle())
        }
        .buttonStyle(IslandButtonStyle())
        .help(help)
        .accessibilityLabel(help)
    }

    private func copyFirst() {
        guard let first = visibleItems.first else { return }
        store.copy(first)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { controller.collapse() }
    }

    private var empty: some View {
        let searching = !ui.query.isEmpty
        let (symbol, title, subtitle): (String, String, String) =
            searching ? ("magnifyingglass", "No Matches", "Nothing matches “\(ui.query)”.") :
            ui.filter == .shelf ? ("tray.and.arrow.down", "Shelf Is Empty", "Drag files, images or text onto the notch and choose Hold.") :
            ("doc.on.clipboard", "No Clipboard History", "Text and images you copy appear here.")
        return EmptyStateView(symbol: symbol, title: title, subtitle: subtitle)
    }
}

// MARK: Card

private struct ShelfCard: View {
    let item: ShelfItem
    @ObservedObject var store: ShelfStore
    @ObservedObject var ui: ShelfUIState
    let visible: [ShelfItem]
    let drop: DropCoordinator
    let controller: IslandController

    private let hovering = State(initialValue: false)
    private let detail = State<String?>(initialValue: nil)
    static let width: CGFloat = 116
    static let thumb: CGFloat = 70

    var body: some View {
        let copied = store.copiedID == item.id
        let selected = ui.selection.contains(item.id)
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                ShelfThumbnail(item: item, store: store)
                    // Dim the thumbnail's own pixels, so the darkening has
                    // exactly its shape and corners (a separate rounded
                    // rect never matched every image's aspect and radius).
                    .brightness(copied ? -0.5 : 0)
                    .animation(Motion.small, value: copied)
                    .frame(width: Self.width - 8, height: Self.thumb)
                    .overlay {
                        if copied {
                            VStack(spacing: 2) {
                                Image(systemName: "checkmark").font(.system(size: 16, weight: .bold))
                                Text("Copied").font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 3)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                badges
            }
            .frame(width: Self.width, height: Self.thumb + 6)
            .scaleEffect(hovering.wrappedValue ? 1.05 : selected ? 0.95 : 1)

            Text(item.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.top, 9)
            Text(detail.wrappedValue ?? " ")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
                .padding(.top, 2)
        }
        .frame(width: Self.width)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.2) : .white.opacity(hovering.wrappedValue ? 0.06 : 0))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor.opacity(0.8) : .clear, lineWidth: 1.5))
                .padding(-4)
        }
        .overlay(
            ShelfItemInteraction(
                item: item, store: store, ui: ui, visible: visible, drop: drop, controller: controller,
                onHover: { h in
                    withAnimation(Motion.small) { hovering.wrappedValue = h }
                }
            )
        )
        .animation(Motion.small, value: copied)
        .animation(Motion.small, value: selected)
        .help(item.copyState == .failed
              ? "\(item.title)\nCouldn’t be copied, so it still needs the disk it’s on." : item.title)
        .task(id: item.loadKey) { detail.wrappedValue = await ShelfDetail.text(for: item, store: store) }
    }

    @ViewBuilder
    private var badges: some View {
        HStack(spacing: 3) {
            if case .files(let refs) = item.content, refs.count > 1 {
                Text("\(refs.count)")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(Capsule().fill(Color(nsColor: .systemOrange)))
            }
            if item.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color(nsColor: .systemBlue)))
            }
        }
    }
}

/// "235 KB · 2560×1440" under a card.
private enum ShelfDetail {
    @MainActor static func text(for item: ShelfItem, store: ShelfStore) async -> String {
        switch item.copyState {
        case .copying: return "Copying…"
        case .failed: return "Not copied"
        case nil: break
        }
        switch item.content {
        case .files(let refs):
            if refs.count > 1 { return "\(refs.count) items" }
            guard let url = refs.first?.url else { return "" }
            return await Task.detached(priority: .utility) { describe(url) }.value
        case .image(let blob, let w, let h):
            let url = store.blobURL(blob)
            let size = await Task.detached(priority: .utility) { fileSize(url) }.value
            return [size, "\(w)×\(h)"].compactMap { $0 }.joined(separator: " · ")
        case .text(let t), .richText(let t, _):
            return "\(t.count) characters"
        case .link(let s):
            return URL(string: s)?.path.isEmpty == false ? "Link · " + (URL(string: s)?.lastPathComponent ?? "") : "Link"
        case .color:
            return "Colour"
        }
    }

    private static func fileSize(_ url: URL) -> String? {
        guard let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static func describe(_ url: URL) -> String {
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        if v?.isDirectory == true, v?.isPackage != true { return "Folder" }
        var parts: [String] = []
        if let s = fileSize(url) { parts.append(s) }
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            parts.append("\(w)×\(h)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: Thumbnail

private struct ShelfThumbnail: View {
    let item: ShelfItem
    let store: ShelfStore
    private let image = State<NSImage?>(initialValue: nil)

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: item.loadKey) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        switch item.content {
        case .text(let s), .richText(let s, _):
            // A little sheet of paper.
            Text(s.prefix(220))
                .font(.system(size: 5.5))
                .foregroundStyle(.black.opacity(0.75))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(5)
                .frame(width: 58, height: 70)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(.white))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        case .color(let hex):
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: NSColor(hex: hex) ?? .black))
                .frame(width: 62, height: 62)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.2)))
        case .link(let s):
            VStack(spacing: 5) {
                if let img = image.wrappedValue {
                    Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 34, height: 34)
                }
                Text(URL(string: s)?.host ?? s)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        case .image, .files:
            if let img = image.wrappedValue {
                Image(nsImage: img).resizable().interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: item.isImageContent ? 6 : 0, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
            } else {
                Image(systemName: item.isImageContent ? "photo" : "doc")
                    .font(.system(size: 26))
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
    }

    private func load() async {
        let cache = ThumbnailCache.shared
        let pts = ShelfCard.width
        switch item.content {
        case .files(let refs):
            guard let first = refs.first else { return }
            if item.copyState == .copying {
                // A preview would read the same disk the copy is reading.
                image.wrappedValue = NSWorkspace.shared.icon(forFile: first.url.path)
            } else {
                image.wrappedValue = await cache.file(first.url, points: pts)
            }
        case .image(let blob, _, _):
            image.wrappedValue = await cache.image(store.blobURL(blob), points: pts)
        case .link(let s):
            image.wrappedValue = await cache.favicon(for: s)
        default:
            break
        }
    }
}

private extension ShelfItem {
    var isImageContent: Bool {
        if case .image = content { return true }
        return false
    }
}
