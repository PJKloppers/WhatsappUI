import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// A standalone window showing the details of a single chat: a large avatar, the
/// contact (or group) name, phone number and a few facts about the conversation.
/// Opened by clicking the `ConversationTitleItem` in the conversation toolbar.
///
/// The `chatID` is the window's restoration value, supplied by the value-based
/// `WindowGroup` in `WhatsAppUIApp`. Reusing the same value brings an already-open
/// info window to the front instead of duplicating it.
struct ChatInfoWindow: View {
    @EnvironmentObject var state: AppState
    let chatID: String?

    private var chat: Chat? { state.chats.first { $0.id == chatID } }

    var body: some View {
        Group {
            if let chat {
                ChatInfoContent(chat: chat, isLive: state.mode == .live)
                    .navigationTitle(chat.displayName)
            } else {
                ContentUnavailableView("Contact unavailable",
                                       systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .frame(minWidth: 320, minHeight: 360)
    }
}

private struct ChatInfoContent: View {
    @EnvironmentObject var state: AppState
    let chat: Chat
    let isLive: Bool

    /// Details of the linked macOS contact, loaded on appear. `nil` until loaded
    /// or when the chat isn't linked to a saved contact.
    @State private var card: ContactCard?
    /// True once the contact lookup has finished, so the "Add to Contacts" prompt
    /// only appears for a confirmed miss (not during the initial load).
    @State private var cardLoaded = false
    @State private var showAddSheet = false

    /// A 1:1 chat with a phone number but no linked macOS contact can be saved
    /// to the address book.
    private var canAddToContacts: Bool {
        cardLoaded && card == nil && !chat.isGroup && chat.phoneNumber != nil
            && state.contactsAuthorized
    }

    /// The facts shown in the identity plaque, built from whatever the chat has.
    private var facts: [Fact] {
        var rows: [Fact] = [
            Fact(label: "Type",
                 value: chat.isGroup ? "Group" : "Contact",
                 systemImage: chat.isGroup ? "person.2.fill" : "person.fill")
        ]
        if let number = chat.phoneNumber {
            rows.append(Fact(label: "Phone", value: number, systemImage: "phone.fill"))
        }
        if chat.unreadCount > 0 {
            rows.append(Fact(label: "Unread", value: "\(chat.unreadCount)",
                             systemImage: "envelope.badge.fill"))
        }
        return rows
    }

    var body: some View {
        ScrollView {
            GlassContainer(spacing: 24) {
                VStack(spacing: 22) {
                    header

                    GlassCard {
                        VStack(spacing: 0) {
                            ForEach(Array(facts.enumerated()), id: \.element.label) { index, fact in
                                if index > 0 {
                                    Rectangle()
                                        .fill(Color.white.opacity(0.08))
                                        .frame(height: 1)
                                        .padding(.leading, 42)
                                }
                                InfoRow(fact: fact)
                            }
                        }
                    }

                    if let card, card.hasDetails {
                        ContactDetailsCard(card: card)
                    }

                    if canAddToContacts {
                        addToContactsSection
                    }

                    WallpaperSection(chatID: chat.id)

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 28)
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity)
            }
        }
        .task(id: chat.id) {
            cardLoaded = false
            card = await state.contactCard(for: chat)
            cardLoaded = true
        }
        .sheet(isPresented: $showAddSheet) {
            AddToContactsSheet(chat: chat) {
                // Re-resolve after a successful add so the window flips to showing
                // the now-linked contact.
                Task {
                    card = await state.contactCard(for: chat)
                    cardLoaded = true
                }
            }
        }
    }

    /// Prompt shown when the chat has no linked macOS contact: a one-tap button to
    /// open the pre-filled add form.
    private var addToContactsSection: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 10) {
                Label("Not in your Contacts", systemImage: "person.crop.circle.badge.plus")
                    .foregroundStyle(Theme.brandGreen)
                    .font(.callout.weight(.semibold))

                Text("Save this chat to the macOS Contacts app to show its name and details here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    GlassPillButton(title: "Add to Contacts",
                                    systemImage: "person.crop.circle.badge.plus",
                                    tint: Theme.brandGreen,
                                    action: { showAddSheet = true })
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// Avatar floating in a circular glass lens, name + number beneath. Prefers
    /// the saved macOS contact photo when one exists, falling back to the
    /// WhatsApp / generated avatar.
    private var header: some View {
        VStack(spacing: 14) {
            avatar
                .padding(10)
                .liquidGlass(in: Circle())
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)

            VStack(spacing: 4) {
                Text(chat.displayName)
                    .font(.title2).bold()
                    .foregroundStyle(Theme.primaryText)
                    .multilineTextAlignment(.center)

                if let number = chat.phoneNumber {
                    Text(number)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// The saved contact photo if available, otherwise the generated/WhatsApp avatar.
    @ViewBuilder
    private var avatar: some View {
        if let data = card?.imageData, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 116, height: 116)
                .clipShape(Circle())
        } else {
            Avatar(name: chat.displayName,
                   seed: chat.jid,
                   size: 116,
                   isGroup: chat.isGroup,
                   remote: isLive)
        }
    }
}

/// A Liquid Glass card listing the extra fields from a linked macOS contact:
/// company/title, every phone, email and postal address, each with its label.
private struct ContactDetailsCard: View {
    let card: ContactCard

    private var rows: [Fact] {
        var out: [Fact] = []
        if !card.companyLine.isEmpty {
            out.append(Fact(label: "Company", value: card.companyLine, systemImage: "building.2.fill"))
        }
        for phone in card.phones {
            out.append(Fact(label: rowLabel(phone.label, default: "Phone"),
                            value: phone.value, systemImage: "phone.fill"))
        }
        for email in card.emails {
            out.append(Fact(label: rowLabel(email.label, default: "Email"),
                            value: email.value, systemImage: "envelope.fill"))
        }
        for address in card.addresses {
            out.append(Fact(label: rowLabel(address.label, default: "Address"),
                            value: address.value, systemImage: "mappin.and.ellipse"))
        }
        return out
    }

    /// A localized label, capitalized for display, or a sensible default when the
    /// contact value has no label.
    private func rowLabel(_ raw: String, default fallback: String) -> String {
        raw.isEmpty ? fallback : raw.capitalized
    }

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 8) {
                Label("Contact Details", systemImage: "person.text.rectangle.fill")
                    .foregroundStyle(Theme.brandGreen)
                    .font(.callout.weight(.semibold))
                    .padding(.top, 4)

                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, fact in
                        if index > 0 {
                            Rectangle()
                                .fill(Color.white.opacity(0.08))
                                .frame(height: 1)
                                .padding(.leading, 42)
                        }
                        InfoRow(fact: fact)
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// One labelled fact for the identity plaque.
private struct Fact {
    let label: String
    let value: String
    let systemImage: String
}

/// A rounded Liquid Glass plaque that groups related controls so they float
/// together over the desktop instead of sitting on a flat fill.
private struct GlassCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
    }
}

/// The custom-wallpaper control for a chat: a preview of the current wallpaper
/// (or an empty-state placeholder), plus buttons to set/change it from a local
/// PNG/JPEG image or remove it. The chosen image's bytes are stored in the
/// engine's DB (`app_chat_wallpapers`) and applied as the conversation
/// background.
private struct WallpaperSection: View {
    @EnvironmentObject var state: AppState
    let chatID: String

    private var wallpaperPath: String? { state.wallpaperPath(for: chatID) }

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("Wallpaper", systemImage: "photo.fill")
                    .foregroundStyle(Theme.brandGreen)
                    .font(.callout.weight(.semibold))

                preview
                    .frame(height: 120)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )

                HStack(spacing: 10) {
                    GlassPillButton(
                        title: wallpaperPath == nil ? "Set Wallpaper…" : "Change…",
                        systemImage: "photo.on.rectangle",
                        action: pickWallpaper
                    )

                    if wallpaperPath != nil {
                        GlassPillButton(
                            title: "Remove",
                            systemImage: "trash",
                            tint: .red,
                            action: { state.clearWallpaper(for: chatID) }
                        )
                    }

                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, 6)
        }
        .onAppear { state.loadWallpaper(for: chatID) }
    }

    @ViewBuilder
    private var preview: some View {
        if let path = wallpaperPath, let image = WallpaperImageCache.shared.image(at: path) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Color.clear
                .liquidGlass(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    Text("No custom wallpaper")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
        }
    }

    /// Presents an image-only open panel and applies the chosen file as the
    /// chat's wallpaper.
    private func pickWallpaper() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.png, .jpeg]
        panel.prompt = "Set Wallpaper"
        if panel.runModal() == .OK, let url = panel.url {
            state.setWallpaper(url, for: chatID)
        }
    }
}

/// A labelled fact row: icon + caption label on the left, selectable value on
/// the right. Rows live inside a `GlassCard`, which draws the separators.
private struct InfoRow: View {
    let fact: Fact

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: fact.systemImage)
                .foregroundStyle(Theme.brandGreen)
                .frame(width: 18)

            Text(fact.label)
                .foregroundStyle(.secondary)

            Spacer(minLength: 12)

            Text(fact.value)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
        .padding(.vertical, 11)
    }
}

/// An editable form for saving an unlinked chat to the macOS Contacts app. The
/// name fields are pre-filled from the chat's WhatsApp name (when it's a real
/// name, not a bare number) and the phone from the chat's JID; the user can edit
/// everything before saving.
private struct AddToContactsSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let chat: Chat
    /// Called after the contact is saved successfully.
    var onAdded: () -> Void

    @State private var given: String
    @State private var family: String
    @State private var phone: String
    @State private var organization: String = ""
    @State private var saving = false
    @State private var errorMessage: String?
    /// The chat's WhatsApp profile photo (loaded on appear), and whether to attach
    /// it to the new contact. Defaults to on when a photo is available.
    @State private var photo: NSImage?
    @State private var useWhatsAppPhoto = true

    init(chat: Chat, onAdded: @escaping () -> Void) {
        self.chat = chat
        self.onAdded = onAdded
        let split = PersonName.split(chat.name)
        _given = State(initialValue: split.given)
        _family = State(initialValue: split.family)
        _phone = State(initialValue: chat.phoneNumber ?? "")
    }

    private var canSave: Bool {
        !saving && (!given.trimmingCharacters(in: .whitespaces).isEmpty
            || !family.trimmingCharacters(in: .whitespaces).isEmpty)
            && !phone.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add to Contacts")
                .font(.title3).bold()

            if let photo {
                photoSection(photo)
            }

            Form {
                TextField("First name", text: $given)
                TextField("Last name", text: $family)
                TextField("Phone", text: $phone)
                TextField("Company (optional)", text: $organization)
            }
            .formStyle(.grouped)
            .frame(minHeight: 170)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Spacer()
                GlassPillButton(title: "Cancel", systemImage: "xmark") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                GlassPillButton(title: saving ? "Adding…" : "Add",
                                systemImage: "checkmark",
                                tint: Theme.brandGreen) { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 360)
        .task { photo = await Avatar.profilePhoto(jid: chat.jid) }
    }

    /// Circular preview of the WhatsApp profile photo plus a switch to include it
    /// in the new contact (on by default; flip off to skip the photo).
    @ViewBuilder
    private func photoSection(_ image: NSImage) -> some View {
        HStack(spacing: 14) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .clipShape(Circle())
                .opacity(useWhatsAppPhoto ? 1 : 0.3)
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))

            Toggle("Use WhatsApp photo", isOn: $useWhatsAppPhoto)
                .toggleStyle(.switch)
                .tint(Theme.brandGreen)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
    }

    private func save() {
        saving = true
        errorMessage = nil
        let imageData = (useWhatsAppPhoto ? photo : nil).flatMap(Self.pngData(from:))
        Task {
            let ok = await state.addToContacts(givenName: given, familyName: family,
                                               phone: phone, organization: organization,
                                               imageData: imageData)
            saving = false
            if ok {
                onAdded()
                dismiss()
            } else {
                errorMessage = "Couldn't add the contact. Check that WhatsAppUI has access to Contacts in System Settings › Privacy & Security › Contacts."
            }
        }
    }

    /// Converts an `NSImage` to PNG bytes for `CNMutableContact.imageData`.
    private static func pngData(from image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// A small pill button rendered on Liquid Glass, matching the glass controls used
/// across the conversation chrome.
private struct GlassPillButton: View {
    let title: String
    let systemImage: String
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(.medium))
                .foregroundStyle(tint ?? Theme.primaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: Capsule(),
                     tint: tint.map { $0.opacity(0.22) },
                     interactive: true)
    }
}
