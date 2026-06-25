import Foundation

/// Mock fixtures that reproduce the reference WhatsApp screenshot so the UI can
/// be developed and previewed without a live WhatsApp session. Selected with
/// AppState(mode: .mock).
enum MockData {

    /// Milliseconds-since-epoch helper for "today at HH:mm" in local time.
    private static func today(_ hour: Int, _ minute: Int) -> Int64 {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        let date = Calendar.current.date(from: comps) ?? Date()
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    private static func daysAgo(_ days: Int, _ hour: Int, _ minute: Int) -> Int64 {
        let base = Calendar.current.date(byAdding: .day, value: -days, to: Date()) ?? Date()
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: base)
        comps.hour = hour
        comps.minute = minute
        let date = Calendar.current.date(from: comps) ?? base
        return Int64(date.timeIntervalSince1970 * 1000)
    }

    static let chats: [Chat] = [
        Chat(jid: "wiets@s.whatsapp.net", name: "Wiets Behr", isGroup: false,
             lastMessageText: "📷 Discovery bank het my n free tri…", lastMessageTS: today(14, 24),
             lastMessageFromMe: false, unreadCount: 0),
        Chat(jid: "27822281816@s.whatsapp.net", name: "+27 82 228 1816", isGroup: false,
             lastMessageText: "Goeie Middag.  Ek wil graag hoor , ons…", lastMessageTS: today(14, 51),
             lastMessageFromMe: true, unreadCount: 0),
        Chat(jid: "mone@s.whatsapp.net", name: "Moné Van Nikerk", isGroup: false,
             lastMessageText: "👍", lastMessageTS: today(14, 37),
             lastMessageFromMe: true, unreadCount: 0),
        Chat(jid: "27718652501@s.whatsapp.net", name: "+27 71 865 2501", isGroup: false,
             lastMessageText: "wally was noggal oulik ..", lastMessageTS: today(13, 49),
             lastMessageFromMe: true, unreadCount: 0),
        Chat(jid: "chris@s.whatsapp.net", name: "Chris Bird", isGroup: false,
             lastMessageText: "PS: Net nog iets, ons word ook verwag o…", lastMessageTS: today(11, 35),
             lastMessageFromMe: false, unreadCount: 0),
        Chat(jid: "jan@s.whatsapp.net", name: "Jan Adriaan Cordier", isGroup: false,
             lastMessageText: "Dankie Paul", lastMessageTS: today(10, 53),
             lastMessageFromMe: false, unreadCount: 0),
        Chat(jid: "jacques@s.whatsapp.net", name: "Jacques Van Wyk", isGroup: false,
             lastMessageText: "Draft: che", lastMessageTS: today(9, 41),
             lastMessageFromMe: false, unreadCount: 0),
        Chat(jid: "tyron@s.whatsapp.net", name: "Tyron Evitts", isGroup: false,
             lastMessageText: "Buddy", lastMessageTS: today(9, 17),
             lastMessageFromMe: true, unreadCount: 0),
        Chat(jid: "susan@s.whatsapp.net", name: "Susan Kloppers", isGroup: false,
             lastMessageText: "Dis goed", lastMessageTS: today(7, 40),
             lastMessageFromMe: false, unreadCount: 0),
        Chat(jid: "sdapotch@g.us", name: "SDA Potch", isGroup: true,
             lastMessageText: "~Andre: goeienaand ek ry tuinvulles weg a…", lastMessageTS: daysAgo(1, 20, 12),
             lastMessageFromMe: false, unreadCount: 4),
    ]

    /// The open conversation in the screenshot: +27 82 228 1816 (Roosmaryn).
    static func messages(for chatJID: String) -> [Message] {
        guard chatJID == "27822281816@s.whatsapp.net" else {
            return genericThread(for: chatJID)
        }
        let me = "me@s.whatsapp.net"
        let them = chatJID
        return [
            Message(chatJID: chatJID, id: "m1", senderJID: them, senderName: "Roosmaryn",
                    fromMe: false, text: "Roosmaryn Menu - New - 2025.pdf", mediaType: "document",
                    ts: daysAgo(2, 12, 48)),
            Message(chatJID: chatJID, id: "m2", senderJID: me, senderName: "",
                    fromMe: true, text: "wat is die specials vir vandag ?", mediaType: "",
                    ts: daysAgo(2, 15, 52)),
            Message(chatJID: chatJID, id: "m3", senderJID: them, senderName: "Roosmaryn",
                    fromMe: false, text: "Hello\nVandag se special is 50% af van alle waffles.\nVriendelike groete Roosmaryn",
                    mediaType: "", ts: daysAgo(2, 16, 8)),
            Message(chatJID: chatJID, id: "m4", senderJID: me, senderName: "",
                    fromMe: true, text: "hi wat is vandag se specials ?", mediaType: "",
                    ts: daysAgo(1, 12, 17)),
            Message(chatJID: chatJID, id: "m5", senderJID: them, senderName: "Roosmaryn",
                    fromMe: false, text: "Goeie dag\nVandag se special is ñ sny kaas koek en ñ cappuccino teen slegs R75 of 50% af van alle melkskommels.\nVriendelike groete Roosmaryn",
                    mediaType: "", ts: daysAgo(1, 12, 20)),
            Message(chatJID: chatJID, id: "m6", senderJID: me, senderName: "",
                    fromMe: true,
                    text: "Goeie Middag.\n\nEk wil graag hoor , ons kantoor is hier reg-oorkant julle oor die straat, Agri-Alert.\nOp vrydae bestel die company take-aways vir almal, en ek het nou vir die dame wat dit gewoonlik reël gesê, ons moet van julle burgers en chips dalk probeer.\n\nSo wat ons graag sal wil hê is 'n Beef of Chicken burger met Chips. Ons het 'n begroting van +- R85 per persoon   , More (vrydag) sal ons minimum van 11 persone wees wat bestel as ons bestel\n\nSou julle vir ons die opsie kan gee met daardie prysklas ?\nAs die mense by die kantoor, daarvan hou kan ons moontlik meer gereeld by julle eet op vrydae.\n\nLaat weet my terug so teen 17:00.\nGroete\nPaul",
                    mediaType: "", ts: today(14, 51)),
            Message(chatJID: chatJID, id: "m7", senderJID: them, senderName: "Roosmaryn",
                    fromMe: false, text: "Friday Lunch Tasting", mediaType: "event",
                    event: EventDetails(
                        name: "Friday Lunch Tasting",
                        description: "Come try the new burger & chips combo before we add it to the office order.",
                        startTS: today(12, 30) + 86_400_000,
                        endTS: today(13, 30) + 86_400_000,
                        joinLink: "https://call.whatsapp.com/video/example",
                        latitude: -26.7145, longitude: 27.0970,
                        locationName: "Roosmaryn, Potchefstroom",
                        isCall: false,
                        responses: [
                            EventResponse(responderJID: "wiets@s.whatsapp.net", responderName: "Wiets", response: "going", ts: today(14, 0)),
                            EventResponse(responderJID: "mone@s.whatsapp.net", responderName: "Moné", response: "maybe", ts: today(14, 5)),
                        ]),
                    ts: today(14, 55)),
        ]
    }

    private static func genericThread(for chatJID: String) -> [Message] {
        let me = "me@s.whatsapp.net"
        return [
            Message(chatJID: chatJID, id: "g1", senderJID: chatJID, senderName: "",
                    fromMe: false, text: "Hi there 👋", mediaType: "", ts: today(9, 10)),
            Message(chatJID: chatJID, id: "g2", senderJID: me, senderName: "",
                    fromMe: true, text: "Hey! How are you?", mediaType: "", ts: today(9, 12)),
            Message(chatJID: chatJID, id: "g3", senderJID: chatJID, senderName: "",
                    fromMe: false, text: "All good thanks 🙂", mediaType: "", ts: today(9, 15)),
        ]
    }

    static let selfName = "Paul"
}
