import SwiftUI

/// The sidebar of the main `NavigationSplitView` — the chat list, rendered as a
/// native `.sidebar`-style `List` so it picks up the system Liquid Glass sidebar
/// material and native selection. Its controls (filter, settings) live in the
/// toolbar, where the system gives them the Liquid Glass treatment, and search
/// uses the native `.searchable` field.
struct ChatListView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        List {
            ForEach(state.filteredChats) { chat in
                let isSelected = chat.id == state.selectedChatID
                ChatRow(chat: chat, remote: state.mode == .live, selected: isSelected)
                    .contentShape(Rectangle())
                    .onTapGesture { state.select(chatID: chat.id) }
                    // Paint the selection ourselves in the WhatsApp brand green:
                    // the native macOS sidebar highlight follows the system Accent
                    // Color and ignores SwiftUI's `.tint`, so it can't be recolored.
                    .listRowBackground(selectionBackground(isSelected))
                    .contextMenu {
                        Button {
                            openWindow(id: WindowID.conversation, value: chat.id)
                        } label: {
                            Label("Open in New Window", systemImage: "macwindow.on.rectangle")
                        }
                    }
            }
        }
        .listStyle(.sidebar)
        // Float the search field on top of the list and let the rows scroll
        // underneath it: `safeAreaInset` reserves space at the top while the
        // scrollable content passes behind the glass bar, showing through it.
        .safeAreaInset(edge: .top, spacing: 0) {
            searchField
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)
        }
        .navigationTitle("WhatsApp")
        .toolbar { sidebarToolbar }
    }

    /// A Liquid Glass search field floating at the top of the sidebar — the
    /// macOS Settings layout, where search filters the list below rather than
    /// living in the window's trailing toolbar. The chat list scrolls behind it.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 13))
            TextField("Search", text: $state.searchText)
                .textFieldStyle(.plain)
                .font(.body)
            if !state.searchText.isEmpty {
                Button {
                    state.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .font(.system(size: 13))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .liquidGlass(in: RoundedRectangle(cornerRadius: 10), interactive: true)
    }

    @ToolbarContentBuilder
    private var sidebarToolbar: some ToolbarContent {
        ToolbarItem {
            Menu {
                Picker("Filter", selection: $state.filter) {
                    ForEach(AppState.ChatFilter.allCases, id: \.self) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        ToolbarItem {
            Button { state.showSettings = true } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }

    /// The green selection pill, inset to match the native sidebar's rounded
    /// row highlight. Transparent when the row isn't selected.
    @ViewBuilder
    private func selectionBackground(_ selected: Bool) -> some View {
        if selected {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.outgoingGradient)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
        } else {
            Color.clear
        }
    }
}

// MARK: - Chat row

struct ChatRow: View {
    let chat: Chat
    var remote: Bool = false
    /// True when this row is the selected chat — flips the text and unread badge
    /// to white so they read against the green selection pill.
    var selected: Bool = false

    /// Secondary (timestamp / preview) text color: a translucent white over the
    /// green selection, otherwise the system secondary color.
    private var secondaryColor: Color {
        selected ? Color.white.opacity(0.85) : Color.secondary
    }

    var body: some View {
        HStack(spacing: 10) {
            Avatar(name: chat.displayName, seed: chat.jid, size: 40, isGroup: chat.isGroup, remote: remote)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(chat.displayName)
                        .lineLimit(1)
                        .foregroundStyle(selected ? Color.white : Color.primary)
                    Spacer()
                    Text(Fmt.chatStamp(chat.lastMessageDate))
                        .font(.caption)
                        .foregroundStyle(secondaryColor)
                }
                HStack {
                    lastMessagePreview
                    Spacer()
                    if chat.unreadCount > 0 {
                        Text("\(chat.unreadCount)")
                            .font(.caption2)
                            .foregroundStyle(selected ? Color.green : Color.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint)))
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    /// The last-message preview. For media messages without a caption the engine
    /// stores a bracketed placeholder (e.g. `[image]`); render those as an SF
    /// Symbol plus label instead of the raw text, mirroring WhatsApp.
    @ViewBuilder
    private var lastMessagePreview: some View {
        if let media = MediaPreview(placeholder: chat.lastMessageText) {
            Label {
                Text(media.label)
                    .lineLimit(1)
            } icon: {
                Image(systemName: media.symbol)
            }
            .font(.callout)
            .foregroundStyle(secondaryColor)
            .labelStyle(.titleAndIcon)
        } else {
            Text(chat.lastMessageText)
                .font(.callout)
                .foregroundStyle(secondaryColor)
                .lineLimit(1)
        }
    }
}

/// Maps the engine's bracketed media placeholders (`[image]`, `[audio]`,
/// `[sticker]`, …) to an SF Symbol and a human label. Returns nil for ordinary
/// text previews. The icon vocabulary matches `MessageBubble.iconForMedia`.
private struct MediaPreview {
    let symbol: String
    let label: String

    init?(placeholder text: String) {
        guard text.hasPrefix("["), text.hasSuffix("]") else { return nil }
        let type = String(text.dropFirst().dropLast())
        switch type {
        case "image":    symbol = "photo"
        case "video":    symbol = "video"
        case "audio":    symbol = "waveform"
        case "sticker":  symbol = "face.smiling"
        case "document": symbol = "doc"
        case "location": symbol = "mappin.and.ellipse"
        case "contact":  symbol = "person.crop.circle"
        default: return nil
        }
        label = type.capitalized
    }
}
