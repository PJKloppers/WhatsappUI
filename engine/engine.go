package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log"
	"mime"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/store/sqlstore"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	waLog "go.mau.fi/whatsmeow/util/log"
	"google.golang.org/protobuf/proto"

	_ "modernc.org/sqlite"
)

// Engine owns the SQLite store, the whatsmeow client, and the event hub.
type Engine struct {
	db     *sql.DB
	cont   *sqlstore.Container
	client *whatsmeow.Client
	hub    *Hub
	logger *log.Logger

	mediaDir string        // where downloaded image/sticker files are cached
	mediaSem chan struct{} // bounds concurrent media downloads

	mu        sync.Mutex
	qrStarted bool

	syncMu    sync.Mutex
	syncCount int
	syncTimer *time.Timer

	backfillOnce sync.Once // guards the background history-backfill loop
}

// NewEngine opens the store and wires a whatsmeow client to it. It does not yet
// connect to WhatsApp — call Start for that.
func NewEngine(ctx context.Context, dbPath string, logger *log.Logger) (*Engine, error) {
	// modernc's pure-Go driver registers under the name "sqlite". whatsmeow's
	// sqlstore only needs the *sql.DB plus a dialect string, so we open the
	// modernc driver and tell sqlstore the dialect is "sqlite3".
	dsn := "file:" + dbPath + "?_pragma=foreign_keys(1)&_pragma=busy_timeout(5000)&_pragma=journal_mode(WAL)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	// modernc + a single shared connection avoids "database is locked" between
	// whatsmeow's writes and the engine's own queries.
	db.SetMaxOpenConns(1)

	if err := initSchema(ctx, db); err != nil {
		db.Close()
		return nil, err
	}

	// Purge any status/broadcast rows stored before this filtering existed.
	_, _ = db.ExecContext(ctx, `DELETE FROM app_messages WHERE chat_jid LIKE '%@broadcast'`)
	_, _ = db.ExecContext(ctx, `DELETE FROM app_chats WHERE jid LIKE '%@broadcast'`)

	cont := sqlstore.NewWithDB(db, "sqlite3", waLog.Noop)
	if err := cont.Upgrade(ctx); err != nil {
		db.Close()
		return nil, err
	}

	// One-time repair: collapse chats stored under both their @lid and phone
	// (@s.whatsapp.net) JIDs into a single phone-keyed thread. Runs after the
	// store upgrade so whatsmeow_lid_map (the LID↔phone mapping) exists.
	if err := mergeLIDChats(ctx, db); err != nil {
		logger.Printf("merge lid chats: %v", err)
	}

	device, err := cont.GetFirstDevice(ctx)
	if err != nil {
		db.Close()
		return nil, err
	}

	// Cache downloaded media alongside the SQLite store (…/WhatsAppUI/media).
	mediaDir := filepath.Join(filepath.Dir(dbPath), "media")
	if err := os.MkdirAll(mediaDir, 0o755); err != nil {
		logger.Printf("media dir: %v", err)
	}

	client := whatsmeow.NewClient(device, waLog.Noop)
	eng := &Engine{
		db:       db,
		cont:     cont,
		client:   client,
		hub:      NewHub(),
		logger:   logger,
		mediaDir: mediaDir,
		mediaSem: make(chan struct{}, 4),
	}
	client.AddEventHandler(eng.handleEvent)
	return eng, nil
}

func (e *Engine) Close() {
	if e.client != nil {
		e.client.Disconnect()
	}
	if e.db != nil {
		e.db.Close()
	}
}

// Authenticated reports whether the store already holds a paired session.
func (e *Engine) Authenticated() bool {
	return e.client.Store.ID != nil
}

// SelfJID returns the paired account's JID, if any.
func (e *Engine) SelfJID() string {
	if e.client.Store.ID == nil {
		return ""
	}
	return e.client.Store.ID.String()
}

// Start connects to WhatsApp. If the store is unpaired it begins the QR flow,
// streaming codes through the hub; otherwise it just reconnects the session.
func (e *Engine) Start(ctx context.Context) {
	if e.Authenticated() {
		e.hub.setAuthState("connecting")
		if err := e.client.Connect(); err != nil {
			e.logger.Printf("connect: %v", err)
		}
		return
	}
	e.beginQR(ctx)
}

// beginQR kicks off QR pairing exactly once per unpaired lifetime.
func (e *Engine) beginQR(ctx context.Context) {
	e.mu.Lock()
	if e.qrStarted || e.Authenticated() {
		e.mu.Unlock()
		return
	}
	e.qrStarted = true
	e.mu.Unlock()

	qrChan, err := e.client.GetQRChannel(ctx)
	if err != nil {
		// Already paired in a race, or another error.
		if errors.Is(err, whatsmeow.ErrQRStoreContainsID) {
			e.client.Connect()
			return
		}
		e.logger.Printf("qr channel: %v", err)
		e.mu.Lock()
		e.qrStarted = false
		e.mu.Unlock()
		return
	}
	if err := e.client.Connect(); err != nil {
		e.logger.Printf("connect (qr): %v", err)
		return
	}
	go func() {
		for item := range qrChan {
			switch item.Event {
			case whatsmeow.QRChannelEventCode:
				e.logger.Printf("qr code refreshed")
				e.hub.setQR(item.Code)
			case "success":
				e.logger.Printf("pairing success")
				e.hub.setAuthState("paired")
			case "timeout":
				e.hub.setAuthState("qr_timeout")
			default:
				e.logger.Printf("qr event: %s", item.Event)
			}
		}
	}()
}

// avatarCache memoizes profile-picture URL lookups (including misses) so the UI
// can ask per-row without hammering WhatsApp.
var avatarCache sync.Map // chatJID -> string (url, possibly "")

// AvatarURL returns a JSON object {"url":"…"} with the chat's profile photo URL,
// or an empty url when none is available or the lookup fails.
func (e *Engine) AvatarURL(chatJID string) string {
	url := ""
	if v, ok := avatarCache.Load(chatJID); ok {
		url = v.(string)
	} else {
		if jid, err := types.ParseJID(chatJID); err == nil {
			ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
			defer cancel()
			if info, err := e.client.GetProfilePictureInfo(ctx, jid, nil); err == nil && info != nil {
				url = info.URL
			}
		}
		avatarCache.Store(chatJID, url)
	}
	b, _ := json.Marshal(map[string]string{"url": url})
	return string(b)
}

// Logout unlinks the device and clears the session.
func (e *Engine) Logout(ctx context.Context) error {
	err := e.client.Logout(ctx)
	if err == nil {
		e.hub.setAuthState("logged_out")
	}
	return err
}

// SendText sends a plain text message and persists the outgoing copy.
func (e *Engine) SendText(ctx context.Context, to, text string) (Message, error) {
	jid, err := resolveJID(to)
	if err != nil {
		return Message{}, err
	}
	jid = e.canonicalChatJID(ctx, jid)
	resp, err := e.client.SendMessage(ctx, jid, &waE2E.Message{
		Conversation: proto.String(text),
	})
	if err != nil {
		return Message{}, err
	}
	m := Message{
		ChatJID:    jid.String(),
		ID:         resp.ID,
		SenderJID:  e.SelfJID(),
		SenderName: "",
		FromMe:     true,
		Text:       text,
		TS:         resp.Timestamp.UnixMilli(),
	}
	if m.TS == 0 {
		m.TS = nowMillis()
	}
	name := e.chatDisplayName(jid, "")
	if err := upsertMessage(ctx, e.db, m, nil, name, jid.Server == types.GroupServer); err != nil {
		e.logger.Printf("persist sent message: %v", err)
	}
	e.hub.Broadcast(Event{Type: "message", Data: m})
	return m, nil
}

// SendLocation sends a static location (pin) message with the given coordinates
// and an optional place name, persists it, and returns the stored Message. Used
// by the composer's "+" → Location picker. Mirrors SendText.
func (e *Engine) SendLocation(ctx context.Context, to string, lat, lng float64, name string) (Message, error) {
	jid, err := resolveJID(to)
	if err != nil {
		return Message{}, err
	}
	jid = e.canonicalChatJID(ctx, jid)
	loc := &waE2E.LocationMessage{
		DegreesLatitude:  proto.Float64(lat),
		DegreesLongitude: proto.Float64(lng),
	}
	if name != "" {
		loc.Name = proto.String(name)
	}
	resp, err := e.client.SendMessage(ctx, jid, &waE2E.Message{
		LocationMessage: loc,
	})
	if err != nil {
		return Message{}, err
	}
	m := Message{
		ChatJID:    jid.String(),
		ID:         resp.ID,
		SenderJID:  e.SelfJID(),
		SenderName: "",
		FromMe:     true,
		Text:       name,
		MediaType:  "location",
		Latitude:   lat,
		Longitude:  lng,
		TS:         resp.Timestamp.UnixMilli(),
	}
	if m.TS == 0 {
		m.TS = nowMillis()
	}
	displayName := e.chatDisplayName(jid, "")
	if err := upsertMessage(ctx, e.db, m, nil, displayName, jid.Server == types.GroupServer); err != nil {
		e.logger.Printf("persist sent location: %v", err)
	}
	e.hub.Broadcast(Event{Type: "message", Data: m})
	return m, nil
}

// SendEvent creates and sends a WhatsApp event (a scheduled gathering members
// can RSVP to). The payload arrives as JSON in the same shape as EventDetails —
// name, optional description, Unix-ms start/end, optional location and join
// link. Name and a start time are required; everything else is optional. The
// returned Message carries the event back (media_type == "event") so the
// outgoing bubble renders immediately. Network-backed; call off the main thread.
func (e *Engine) SendEvent(ctx context.Context, to, eventJSON string) (Message, error) {
	var d EventDetails
	if err := json.Unmarshal([]byte(eventJSON), &d); err != nil {
		return Message{}, err
	}
	if strings.TrimSpace(d.Name) == "" {
		return Message{}, errors.New("event name is required")
	}
	if d.StartTS == 0 {
		return Message{}, errors.New("event start time is required")
	}
	jid, err := resolveJID(to)
	if err != nil {
		return Message{}, err
	}
	jid = e.canonicalChatJID(ctx, jid)

	ev := &waE2E.EventMessage{
		Name:      proto.String(d.Name),
		StartTime: proto.Int64(d.StartTS / 1000),
	}
	if d.Description != "" {
		ev.Description = proto.String(d.Description)
	}
	if d.EndTS != 0 {
		ev.EndTime = proto.Int64(d.EndTS / 1000)
	}
	if d.JoinLink != "" {
		ev.JoinLink = proto.String(d.JoinLink)
	}
	// WhatsApp events carry their location as a place name only — attaching a
	// coordinate pin (DegreesLatitude/Longitude) makes the server reject the
	// event, so send just the name. The map picker still supplies the name.
	if d.LocationName != "" {
		ev.Location = &waE2E.LocationMessage{Name: proto.String(d.LocationName)}
	}

	// BuildEvent wraps the EventMessage with the message secret recipients need to
	// encrypt their RSVPs against (whatsmeow stores it automatically on send).
	resp, err := e.client.SendMessage(ctx, jid, e.client.BuildEvent(ev))
	if err != nil {
		return Message{}, err
	}

	// Normalize the stored event: drop transient fields, the responder's own
	// (empty) RSVP, and the coordinates (not sent) so the persisted/broadcast
	// copy matches what recipients receive.
	stored := d
	stored.Responses = nil
	stored.MyResponse = ""
	stored.Latitude = 0
	stored.Longitude = 0
	m := Message{
		ChatJID:    jid.String(),
		ID:         resp.ID,
		SenderJID:  e.SelfJID(),
		SenderName: "",
		FromMe:     true,
		Text:       d.Name,
		MediaType:  "event",
		Event:      &stored,
		TS:         resp.Timestamp.UnixMilli(),
	}
	if m.TS == 0 {
		m.TS = nowMillis()
	}
	displayName := e.chatDisplayName(jid, "")
	if err := upsertMessage(ctx, e.db, m, nil, displayName, jid.Server == types.GroupServer); err != nil {
		e.logger.Printf("persist sent event: %v", err)
	}
	e.hub.Broadcast(Event{Type: "message", Data: m})
	return m, nil
}

// SendEventResponse sends an RSVP (response: "going" | "maybe" | "not_going") to
// a previously-received event message, records the user's own response locally,
// and returns the refreshed event message. The RSVP is encrypted against the
// original event's message secret, so the event must already be stored.
func (e *Engine) SendEventResponse(ctx context.Context, chatJID, eventID, response string) (Message, error) {
	chat, err := types.ParseJID(chatJID)
	if err != nil {
		return Message{}, err
	}
	m, err := getMessage(ctx, e.db, chatJID, eventID, e.SelfJID())
	if err != nil {
		return Message{}, err
	}
	if m.Event == nil {
		return Message{}, errors.New("message is not an event")
	}
	sender, err := types.ParseJID(m.SenderJID)
	if err != nil {
		return Message{}, err
	}
	// Reconstruct the event's MessageInfo so whatsmeow can look up its secret and
	// build the EventCreationMessageKey the response points back to.
	info := &types.MessageInfo{
		MessageSource: types.MessageSource{
			Chat:     chat,
			Sender:   sender,
			IsFromMe: m.FromMe,
			IsGroup:  chat.Server == types.GroupServer,
		},
		ID: eventID,
	}
	respMsg, err := e.client.BuildEventResponse(ctx, info, eventResponseEnum(response))
	if err != nil {
		return Message{}, err
	}
	if _, err := e.client.SendMessage(ctx, chat, respMsg); err != nil {
		return Message{}, err
	}
	own := EventResponse{
		ResponderJID: e.SelfJID(),
		Response:     response,
		TS:           nowMillis(),
	}
	if err := upsertEventResponse(ctx, e.db, chatJID, eventID, own); err != nil {
		e.logger.Printf("persist own event response: %v", err)
	}
	updated, err := getMessage(ctx, e.db, chatJID, eventID, e.SelfJID())
	if err != nil {
		return m, nil
	}
	e.hub.Broadcast(Event{Type: "message", Data: updated})
	return updated, nil
}

// SendMedia uploads a local file and sends it to the chat. Images (by MIME) go
// out as image messages; everything else goes out as a document. The caption is
// attached to the message. The sent bytes are also copied into the local media
// cache and the persisted message's media_path is set, so the outgoing bubble
// renders immediately without a download round-trip. Network-backed; call off
// the main thread.
func (e *Engine) SendMedia(ctx context.Context, to, filePath, caption string) (Message, error) {
	jid, err := resolveJID(to)
	if err != nil {
		return Message{}, err
	}
	jid = e.canonicalChatJID(ctx, jid)
	data, err := os.ReadFile(filePath)
	if err != nil {
		return Message{}, err
	}

	fileName := filepath.Base(filePath)
	mimeType := detectMimeType(filePath, data)

	var sent *waE2E.Message
	var mediaType string
	if strings.HasPrefix(mimeType, "image/") {
		up, err := e.client.Upload(ctx, data, whatsmeow.MediaImage)
		if err != nil {
			return Message{}, err
		}
		img := &waE2E.ImageMessage{
			Mimetype:      proto.String(mimeType),
			URL:           proto.String(up.URL),
			DirectPath:    proto.String(up.DirectPath),
			MediaKey:      up.MediaKey,
			FileEncSHA256: up.FileEncSHA256,
			FileSHA256:    up.FileSHA256,
			FileLength:    proto.Uint64(up.FileLength),
		}
		if caption != "" {
			img.Caption = proto.String(caption)
		}
		sent = &waE2E.Message{ImageMessage: img}
		mediaType = "image"
	} else {
		up, err := e.client.Upload(ctx, data, whatsmeow.MediaDocument)
		if err != nil {
			return Message{}, err
		}
		doc := &waE2E.DocumentMessage{
			FileName:      proto.String(fileName),
			Mimetype:      proto.String(mimeType),
			URL:           proto.String(up.URL),
			DirectPath:    proto.String(up.DirectPath),
			MediaKey:      up.MediaKey,
			FileEncSHA256: up.FileEncSHA256,
			FileSHA256:    up.FileSHA256,
			FileLength:    proto.Uint64(up.FileLength),
		}
		if caption != "" {
			doc.Caption = proto.String(caption)
		}
		sent = &waE2E.Message{DocumentMessage: doc}
		mediaType = "document"
	}

	resp, err := e.client.SendMessage(ctx, jid, sent)
	if err != nil {
		return Message{}, err
	}

	m := Message{
		ChatJID:   jid.String(),
		ID:        resp.ID,
		SenderJID: e.SelfJID(),
		FromMe:    true,
		Text:      caption,
		MediaType: mediaType,
		TS:        resp.Timestamp.UnixMilli(),
	}
	if m.TS == 0 {
		m.TS = nowMillis()
	}

	// Copy the sent bytes into the local media cache so the bubble renders
	// without re-downloading. Best-effort: a failure here just means the
	// outgoing media shows as not-yet-downloaded.
	if path := e.mediaFilePath(m, sent); path != "" {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err == nil {
			if err := os.WriteFile(path, data, 0o644); err == nil {
				m.MediaPath = path
			} else {
				e.logger.Printf("cache sent media %s: %v", m.ID, err)
			}
		}
	}

	mediaMeta, _ := proto.Marshal(sent)
	name := e.chatDisplayName(jid, "")
	if err := upsertMessage(ctx, e.db, m, mediaMeta, name, jid.Server == types.GroupServer); err != nil {
		e.logger.Printf("persist sent media message: %v", err)
	}
	e.hub.Broadcast(Event{Type: "message", Data: m})
	return m, nil
}

// SendVoice uploads a local Opus-in-Ogg file and sends it as a WhatsApp voice
// note — an AudioMessage flagged PTT (push-to-talk) so recipients see the
// recording UI rather than a generic file. `seconds` is the clip length and
// `waveform` is the 64-byte amplitude envelope (each 0–100) WhatsApp renders
// under the play control; both are optional (the note still plays without them).
// Network-backed; call off the main thread.
func (e *Engine) SendVoice(ctx context.Context, to, filePath string, seconds int, waveform []byte) (Message, error) {
	jid, err := resolveJID(to)
	if err != nil {
		return Message{}, err
	}
	jid = e.canonicalChatJID(ctx, jid)
	data, err := os.ReadFile(filePath)
	if err != nil {
		return Message{}, err
	}

	up, err := e.client.Upload(ctx, data, whatsmeow.MediaAudio)
	if err != nil {
		return Message{}, err
	}
	audio := &waE2E.AudioMessage{
		Mimetype:      proto.String("audio/ogg; codecs=opus"),
		PTT:           proto.Bool(true),
		URL:           proto.String(up.URL),
		DirectPath:    proto.String(up.DirectPath),
		MediaKey:      up.MediaKey,
		FileEncSHA256: up.FileEncSHA256,
		FileSHA256:    up.FileSHA256,
		FileLength:    proto.Uint64(up.FileLength),
	}
	if seconds > 0 {
		audio.Seconds = proto.Uint32(uint32(seconds))
	}
	if len(waveform) > 0 {
		audio.Waveform = waveform
	}
	sent := &waE2E.Message{AudioMessage: audio}

	resp, err := e.client.SendMessage(ctx, jid, sent)
	if err != nil {
		return Message{}, err
	}

	m := Message{
		ChatJID:   jid.String(),
		ID:        resp.ID,
		SenderJID: e.SelfJID(),
		FromMe:    true,
		MediaType: "audio",
		TS:        resp.Timestamp.UnixMilli(),
	}
	if m.TS == 0 {
		m.TS = nowMillis()
	}

	// Cache the sent bytes locally so the bubble renders without re-downloading.
	// Best-effort: a failure here just shows the note as not-yet-downloaded.
	if path := e.mediaFilePath(m, sent); path != "" {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err == nil {
			if err := os.WriteFile(path, data, 0o644); err == nil {
				m.MediaPath = path
			} else {
				e.logger.Printf("cache sent voice %s: %v", m.ID, err)
			}
		}
	}

	mediaMeta, _ := proto.Marshal(sent)
	name := e.chatDisplayName(jid, "")
	if err := upsertMessage(ctx, e.db, m, mediaMeta, name, jid.Server == types.GroupServer); err != nil {
		e.logger.Printf("persist sent voice message: %v", err)
	}
	e.hub.Broadcast(Event{Type: "message", Data: m})
	return m, nil
}

// detectMimeType resolves a file's MIME type from its extension, falling back to
// content sniffing when the extension is unknown.
func detectMimeType(filePath string, data []byte) string {
	if ext := filepath.Ext(filePath); ext != "" {
		if mt := mime.TypeByExtension(ext); mt != "" {
			// mime may append "; charset=…"; keep just the media type.
			if i := strings.IndexByte(mt, ';'); i >= 0 {
				mt = mt[:i]
			}
			return strings.TrimSpace(mt)
		}
	}
	return http.DetectContentType(data)
}

// handleEvent is the whatsmeow event sink.
func (e *Engine) handleEvent(rawEvt any) {
	ctx := context.Background()
	switch evt := rawEvt.(type) {
	case *events.Connected:
		e.hub.setAuthState("connected")
		go e.refreshContacts(ctx)
		e.startHistoryBackfill()
	case *events.PushNameSetting:
		e.hub.setAuthState("connected")
	case *events.Message:
		e.storeLiveMessage(ctx, evt)
	case *events.HistorySync:
		e.storeHistorySync(ctx, evt)
	case *events.OfflineSyncPreview:
		// WhatsApp announces how many offline events are about to arrive.
		e.emitSync("start", 0, evt.Total)
		e.scheduleSyncDone()
	case *events.OfflineSyncCompleted:
		e.finishSync(evt.Count)
	case *events.LoggedOut:
		e.hub.setAuthState("logged_out")
	case *events.Disconnected:
		e.logger.Printf("disconnected")
	}
}

// emitSync pushes a sync-progress event to the UI.
//
//	phase: "start" | "progress" | "done"
func (e *Engine) emitSync(phase string, count, total int) {
	e.hub.Broadcast(Event{Type: "sync", Data: map[string]any{
		"phase": phase, "count": count, "total": total,
	}})
}

// scheduleSyncDone (re)arms a fallback timer that declares the initial sync
// finished after a quiet period, in case WhatsApp never sends an explicit
// OfflineSyncCompleted (common for QR history sync).
func (e *Engine) scheduleSyncDone() {
	e.syncMu.Lock()
	defer e.syncMu.Unlock()
	if e.syncTimer != nil {
		e.syncTimer.Stop()
	}
	e.syncTimer = time.AfterFunc(6*time.Second, func() {
		e.syncMu.Lock()
		count := e.syncCount
		e.syncMu.Unlock()
		e.emitSync("done", count, 0)
	})
}

// finishSync stops the fallback timer and reports completion immediately.
func (e *Engine) finishSync(count int) {
	e.syncMu.Lock()
	if e.syncTimer != nil {
		e.syncTimer.Stop()
	}
	if count == 0 {
		count = e.syncCount
	}
	e.syncMu.Unlock()
	e.emitSync("done", count, 0)
}

// isStatusOrBroadcast reports whether a chat is a WhatsApp status broadcast or
// broadcast list. These are not normal conversations and must not be mixed in
// with standard messages/chats.
func isStatusOrBroadcast(jid types.JID) bool {
	return jid.Server == types.BroadcastServer
}

// startHistoryBackfill launches the background history-backfill loop exactly
// once for the engine's lifetime.
func (e *Engine) startHistoryBackfill() {
	e.backfillOnce.Do(func() { go e.runHistoryBackfill() })
}

// runHistoryBackfill walks every chat while the app is open and asks WhatsApp
// (via the primary phone) for progressively older history, so scrolling back
// eventually reveals the full conversation. It is deliberately slow: on-demand
// history sync is rate-limited and served by the phone, so requests are paced
// and the loop stops backfilling a chat once a round brings nothing older.
//
// Responses arrive asynchronously as ON_DEMAND *events.HistorySync and are
// persisted by storeHistorySync, so this function only sends requests and then
// measures progress by watching each chat's oldest stored timestamp.
func (e *Engine) runHistoryBackfill() {
	const (
		chunk       = 50               // messages requested per chat per round
		perReqDelay = 3 * time.Second  // gap between individual requests
		roundSettle = 8 * time.Second  // wait for responses to land each round
		maxRounds   = 80               // hard stop so the loop can't run forever
	)
	ctx := context.Background()

	// Let the initial offline/QR history sync settle before piling on requests.
	time.Sleep(15 * time.Second)

	done := map[string]bool{} // chats with no more history to fetch
	for round := 0; round < maxRounds; round++ {
		if !e.client.IsConnected() {
			time.Sleep(roundSettle)
			continue
		}
		chats, err := listChats(ctx, e.db)
		if err != nil {
			e.logger.Printf("history backfill: list chats: %v", err)
			return
		}

		before := map[string]int64{} // oldest ts per chat before this round
		requested := false
		for _, c := range chats {
			if done[c.JID] {
				continue
			}
			info, ok, err := oldestMessageInfo(ctx, e.db, c.JID)
			if err != nil || !ok {
				done[c.JID] = true
				continue
			}
			msg := e.client.BuildHistorySyncRequest(info, chunk)
			if msg == nil {
				done[c.JID] = true
				continue
			}
			if _, err := e.client.SendPeerMessage(ctx, msg); err != nil {
				e.logger.Printf("history backfill request %s: %v", c.JID, err)
				continue
			}
			before[c.JID] = info.Timestamp.UnixMilli()
			requested = true
			time.Sleep(perReqDelay)
		}
		if !requested {
			return // every chat is fully backfilled
		}

		// Give the ON_DEMAND responses time to be stored, then see which chats
		// actually got older messages. A chat whose oldest timestamp didn't move
		// has no more history available and is marked done.
		time.Sleep(roundSettle)
		progressed := false
		for jid, oldTS := range before {
			info, ok, _ := oldestMessageInfo(ctx, e.db, jid)
			if !ok || info.Timestamp.UnixMilli() >= oldTS {
				done[jid] = true
				continue
			}
			progressed = true
		}
		if progressed {
			// Nudge the UI to refresh chat list / counts; the open conversation
			// pulls older messages from the DB as the user scrolls up.
			e.hub.Broadcast(Event{Type: "history"})
		}
	}
}

// oldestMessageInfo reconstructs the whatsmeow MessageInfo for a chat's oldest
// stored message, used as the anchor for an on-demand history request.
func oldestMessageInfo(ctx context.Context, db *sql.DB, chatJID string) (*types.MessageInfo, bool, error) {
	row := db.QueryRowContext(ctx,
		`SELECT id, sender_jid, from_me, ts FROM app_messages WHERE chat_jid = ? ORDER BY ts ASC LIMIT 1`,
		chatJID)
	var id, senderJID string
	var fromMe int
	var ts int64
	if err := row.Scan(&id, &senderJID, &fromMe, &ts); err != nil {
		if err == sql.ErrNoRows {
			return nil, false, nil
		}
		return nil, false, err
	}
	chat, err := types.ParseJID(chatJID)
	if err != nil {
		return nil, false, err
	}
	sender := chat
	if senderJID != "" {
		if s, perr := types.ParseJID(senderJID); perr == nil {
			sender = s
		}
	}
	info := &types.MessageInfo{
		MessageSource: types.MessageSource{
			Chat:     chat,
			Sender:   sender,
			IsFromMe: fromMe != 0,
			IsGroup:  chat.Server == types.GroupServer,
		},
		ID:        id,
		Timestamp: time.UnixMilli(ts),
	}
	return info, true, nil
}

// storeLiveMessage persists an incoming/echoed live message and broadcasts it.
func (e *Engine) storeLiveMessage(ctx context.Context, evt *events.Message) {
	if isStatusOrBroadcast(evt.Info.Chat) {
		return // status@broadcast / broadcast lists are not standard chats
	}
	// An RSVP to an event arrives as its own (encrypted) message; it updates an
	// existing event bubble rather than appearing as a new one.
	if evt.Message.GetEncEventResponseMessage() != nil {
		e.storeEventResponse(ctx, evt)
		return
	}
	// An event edit/cancellation arrives as an encrypted SecretEncryptedMessage of
	// type EVENT_EDIT that points back at the original event; it updates that
	// event's bubble in place (e.g. flips it to "canceled") rather than appearing
	// as a new message.
	if evt.Message.GetSecretEncryptedMessage().GetSecretEncType() == waE2E.SecretEncryptedMessage_EVENT_EDIT {
		e.storeEventEdit(ctx, evt)
		return
	}
	text, mediaType := extractContent(evt.Message)
	if text == "" && mediaType == "" {
		return // protocol / empty message, nothing to show
	}
	chat := e.canonicalChatJID(ctx, evt.Info.Chat)
	m := Message{
		ChatJID:    chat.String(),
		ID:         evt.Info.ID,
		SenderJID:  evt.Info.Sender.String(),
		SenderName: evt.Info.PushName,
		FromMe:     evt.Info.IsFromMe,
		Text:       text,
		MediaType:  mediaType,
		TS:         evt.Info.Timestamp.UnixMilli(),
	}
	if lat, lng, placeName, ok := locationCoords(evt.Message); ok {
		m.Latitude, m.Longitude = lat, lng
		if placeName != "" {
			m.Text = placeName
		}
	}
	if mediaType == "event" {
		m.Event = eventDetails(evt.Message)
	}
	name := e.chatDisplayName(chat, evt.Info.PushName)
	if err := upsertMessage(ctx, e.db, m, mediaMeta(mediaType, evt.Message), name, evt.Info.IsGroup); err != nil {
		e.logger.Printf("persist live message: %v", err)
		return
	}
	e.hub.Broadcast(Event{Type: "message", Data: m})
}

// storeEventResponse decrypts an incoming RSVP, records it against its event,
// and rebroadcasts the refreshed event message so the UI updates in place.
func (e *Engine) storeEventResponse(ctx context.Context, evt *events.Message) {
	resp, err := e.client.DecryptEventResponse(ctx, evt)
	if err != nil {
		e.logger.Printf("decrypt event response: %v", err)
		return
	}
	eventID := evt.Message.GetEncEventResponseMessage().GetEventCreationMessageKey().GetID()
	if eventID == "" {
		return
	}
	chat := e.canonicalChatJID(ctx, evt.Info.Chat)
	r := EventResponse{
		ResponderJID:  evt.Info.Sender.String(),
		ResponderName: evt.Info.PushName,
		Response:      eventResponseString(resp.GetResponse()),
		TS:            evt.Info.Timestamp.UnixMilli(),
	}
	if r.TS == 0 {
		r.TS = resp.GetTimestampMS()
	}
	if err := upsertEventResponse(ctx, e.db, chat.String(), eventID, r); err != nil {
		e.logger.Printf("persist event response: %v", err)
		return
	}
	// Rebroadcast the parent event with its refreshed RSVPs, if we have it stored.
	if m, err := getMessage(ctx, e.db, chat.String(), eventID, e.SelfJID()); err == nil && m.Event != nil {
		e.hub.Broadcast(Event{Type: "message", Data: m})
	}
}

// storeEventEdit decrypts an EVENT_EDIT (an event cancellation or edit), applies
// it to the original event in place, and rebroadcasts the updated event so the
// bubble reflects the new state (e.g. canceled). The edit references the original
// event via the SecretEncryptedMessage's target message key.
func (e *Engine) storeEventEdit(ctx context.Context, evt *events.Message) {
	decrypted, err := e.client.DecryptSecretEncryptedMessage(ctx, evt)
	if err != nil {
		e.logger.Printf("decrypt event edit: %v", err)
		return
	}
	edit := eventDetails(decrypted)
	if edit == nil {
		return // decrypted payload wasn't an event after all
	}
	targetID := evt.Message.GetSecretEncryptedMessage().GetTargetMessageKey().GetID()
	if targetID == "" {
		return
	}
	chat := e.canonicalChatJID(ctx, evt.Info.Chat)

	// Update the original event row if we have it; otherwise synthesize one so the
	// (now edited/canceled) event still shows.
	m, err := getMessage(ctx, e.db, chat.String(), targetID, e.SelfJID())
	if err != nil {
		m = Message{
			ChatJID:   chat.String(),
			ID:        targetID,
			SenderJID: evt.Info.Sender.String(),
			FromMe:    evt.Info.IsFromMe,
			MediaType: "event",
			TS:        evt.Info.Timestamp.UnixMilli(),
		}
	}
	m.Event = applyEventEdit(m.Event, edit)
	m.MediaType = "event"
	if m.Event != nil {
		m.Text = m.Event.Name
	}
	name := e.chatDisplayName(chat, evt.Info.PushName)
	if err := upsertMessage(ctx, e.db, m, nil, name, evt.Info.IsGroup); err != nil {
		e.logger.Printf("persist event edit: %v", err)
		return
	}
	if refreshed, err := getMessage(ctx, e.db, chat.String(), targetID, e.SelfJID()); err == nil {
		e.hub.Broadcast(Event{Type: "message", Data: refreshed})
	} else {
		e.hub.Broadcast(Event{Type: "message", Data: m})
	}
}

// applyEventEdit overlays an event edit/cancellation onto the existing event.
// WhatsApp usually resends the whole event, but fields the edit leaves empty are
// preserved defensively; the edit's canceled/call flags always take effect.
func applyEventEdit(existing, edit *EventDetails) *EventDetails {
	if edit == nil {
		return existing
	}
	if existing == nil {
		return edit
	}
	merged := *existing
	if edit.Name != "" {
		merged.Name = edit.Name
	}
	if edit.Description != "" {
		merged.Description = edit.Description
	}
	if edit.StartTS != 0 {
		merged.StartTS = edit.StartTS
	}
	if edit.EndTS != 0 {
		merged.EndTS = edit.EndTS
	}
	if edit.JoinLink != "" {
		merged.JoinLink = edit.JoinLink
	}
	if edit.Latitude != 0 || edit.Longitude != 0 {
		merged.Latitude, merged.Longitude = edit.Latitude, edit.Longitude
	}
	if edit.LocationName != "" {
		merged.LocationName = edit.LocationName
	}
	merged.IsCanceled = edit.IsCanceled
	merged.IsCall = edit.IsCall
	return &merged
}

// storeHistorySync ingests the opportunistic history WhatsApp pushes on connect
// so the chat list and recent conversations are populated immediately.
func (e *Engine) storeHistorySync(ctx context.Context, evt *events.HistorySync) {
	if evt.Data == nil {
		return
	}
	count := 0
	for _, conv := range evt.Data.GetConversations() {
		chatJID, err := types.ParseJID(conv.GetID())
		if err != nil {
			continue
		}
		if isStatusOrBroadcast(chatJID) {
			continue // skip status broadcasts in history sync too
		}
		chatJID = e.canonicalChatJID(ctx, chatJID)
		isGroup := chatJID.Server == types.GroupServer
		convName := conv.GetName()
		if convName != "" {
			_ = setChatName(ctx, e.db, chatJID.String(), convName, isGroup)
		}
		for _, hmsg := range conv.GetMessages() {
			wmi := hmsg.GetMessage()
			if wmi == nil {
				continue
			}
			text, mediaType := extractContent(wmi.GetMessage())
			if text == "" && mediaType == "" {
				continue
			}
			key := wmi.GetKey()
			sender := key.GetParticipant()
			if sender == "" {
				sender = key.GetRemoteJID()
			}
			m := Message{
				ChatJID:    chatJID.String(),
				ID:         key.GetID(),
				SenderJID:  sender,
				SenderName: wmi.GetPushName(),
				FromMe:     key.GetFromMe(),
				Text:       text,
				MediaType:  mediaType,
				TS:         int64(wmi.GetMessageTimestamp()) * 1000,
			}
			if lat, lng, placeName, ok := locationCoords(wmi.GetMessage()); ok {
				m.Latitude, m.Longitude = lat, lng
				if placeName != "" {
					m.Text = placeName
				}
			}
			if mediaType == "event" {
				m.Event = eventDetails(wmi.GetMessage())
			}
			name := convName
			if name == "" {
				name = e.chatDisplayName(chatJID, wmi.GetPushName())
			}
			if err := upsertMessage(ctx, e.db, m, mediaMeta(mediaType, wmi.GetMessage()), name, isGroup); err != nil {
				e.logger.Printf("persist history message: %v", err)
				continue
			}
			count++
		}
	}
	if count > 0 {
		e.logger.Printf("history sync stored %d messages", count)
		e.syncMu.Lock()
		e.syncCount += count
		total := e.syncCount
		e.syncMu.Unlock()
		e.emitSync("progress", total, 0)
		e.scheduleSyncDone()
		e.hub.Broadcast(Event{Type: "chats_updated"})
	}
}

// refreshContacts pulls the contact list to give DM chats human-readable names.
func (e *Engine) refreshContacts(ctx context.Context) {
	contacts, err := e.client.Store.Contacts.GetAllContacts(ctx)
	if err != nil {
		e.logger.Printf("get contacts: %v", err)
		return
	}
	for jid, info := range contacts {
		name := contactName(info)
		if name == "" {
			continue
		}
		// WhatsApp now keys some contacts by their opaque @lid JID. Naming the
		// chat under the raw LID would fork a second, empty row for a thread the
		// messages already store under the phone number, so collapse the LID to
		// its phone JID first.
		_ = setChatName(ctx, e.db, e.canonicalChatJID(ctx, jid).String(), name, false)
	}
	// Repair any chats stored with a stale or opaque name (e.g. @lid chats that
	// were saved with the raw LID digits before their phone mapping was known).
	e.refreshChatNames(ctx)
	e.hub.Broadcast(Event{Type: "chats_updated"})
}

// canonicalChatJID collapses the two JID forms WhatsApp uses for one 1:1
// conversation into a single stable key. A chat may be addressed either by the
// contact's phone number (@s.whatsapp.net) or by an opaque @lid
// (linked-identity) JID; persisting both forks the thread into two chat rows.
// We resolve every @lid 1:1 chat to its phone-number JID when the mapping is
// known, so all of a conversation's messages land under one chat_jid. Groups
// and LIDs with no known phone number are returned unchanged.
func (e *Engine) canonicalChatJID(ctx context.Context, jid types.JID) types.JID {
	if jid.Server != types.HiddenUserServer || e.client.Store.LIDs == nil {
		return jid
	}
	if pn, err := e.client.Store.LIDs.GetPNForLID(ctx, jid); err == nil && pn.User != "" {
		return pn
	}
	return jid
}

// chatDisplayName resolves the best available name for a chat JID, falling back
// to the contact store, then the push name, then the bare phone number.
func (e *Engine) chatDisplayName(jid types.JID, pushName string) string {
	ctx := context.Background()
	if jid.Server == types.GroupServer {
		if info, err := e.client.Store.Contacts.GetContact(ctx, jid); err == nil {
			if n := contactName(info); n != "" {
				return n
			}
		}
		return "" // group name filled from history/group metadata elsewhere
	}
	// WhatsApp increasingly keys 1:1 chats by an opaque @lid (linked-identity)
	// JID instead of the phone number. The LID user part is a random ID — never
	// a phone number — and contacts are stored under the phone (@s.whatsapp.net)
	// JID, so a direct GetContact(lid) misses and we used to fall through to
	// jid.User, surfacing the meaningless LID digits as the chat's "number".
	// Resolve the LID to its phone number first, then look the contact up by it.
	pnJID := jid
	if jid.Server == types.HiddenUserServer && e.client.Store.LIDs != nil {
		if pn, err := e.client.Store.LIDs.GetPNForLID(ctx, jid); err == nil && pn.User != "" {
			pnJID = pn
		}
	}
	if info, err := e.client.Store.Contacts.GetContact(ctx, pnJID); err == nil {
		if n := contactName(info); n != "" {
			return n
		}
	}
	if pushName != "" {
		return pushName
	}
	// Prefer the real phone number; never surface the opaque LID user part.
	if pnJID.Server == types.DefaultUserServer {
		return pnJID.User
	}
	return ""
}

// refreshChatNames re-resolves display names for existing 1:1 chats. It repairs
// rows persisted before a contact or LID→phone mapping was known — most
// importantly @lid chats stored with the opaque LID digits as their name.
// Group names are left untouched (filled from group metadata elsewhere).
func (e *Engine) refreshChatNames(ctx context.Context) {
	chats, err := listChats(ctx, e.db)
	if err != nil {
		e.logger.Printf("refresh chat names: %v", err)
		return
	}
	updated := false
	for _, c := range chats {
		if c.IsGroup {
			continue
		}
		jid, err := types.ParseJID(c.JID)
		if err != nil {
			continue
		}
		// A mapped @lid row shouldn't exist after merging, but if one slipped in
		// don't reinforce it — its messages live under the phone JID.
		if e.canonicalChatJID(ctx, jid).Server == types.DefaultUserServer && jid.Server == types.HiddenUserServer {
			continue
		}
		name := e.chatDisplayName(jid, "")
		if name != "" && name != c.Name {
			if err := setChatName(ctx, e.db, c.JID, name, false); err == nil {
				updated = true
			}
		}
	}
	if updated {
		e.hub.Broadcast(Event{Type: "chats_updated"})
	}
}

// contactName picks the friendliest non-empty name from a contact record.
func contactName(info types.ContactInfo) string {
	switch {
	case info.FullName != "":
		return info.FullName
	case info.BusinessName != "":
		return info.BusinessName
	case info.PushName != "":
		return info.PushName
	case info.FirstName != "":
		return info.FirstName
	}
	return ""
}

// extractContent flattens a whatsmeow message into display text plus a coarse
// media-type tag for the preview/bubble.
func extractContent(msg *waE2E.Message) (text string, mediaType string) {
	if msg == nil {
		return "", ""
	}
	switch {
	case msg.GetConversation() != "":
		return msg.GetConversation(), ""
	case msg.GetExtendedTextMessage().GetText() != "":
		return msg.GetExtendedTextMessage().GetText(), ""
	case msg.GetImageMessage() != nil:
		return msg.GetImageMessage().GetCaption(), "image"
	case msg.GetVideoMessage() != nil:
		return msg.GetVideoMessage().GetCaption(), "video"
	case msg.GetAudioMessage() != nil:
		return "", "audio"
	case msg.GetDocumentMessage() != nil:
		cap := msg.GetDocumentMessage().GetCaption()
		if cap == "" {
			cap = msg.GetDocumentMessage().GetFileName()
		}
		return cap, "document"
	case msg.GetStickerMessage() != nil:
		return "", "sticker"
	case msg.GetReactionMessage() != nil:
		return msg.GetReactionMessage().GetText(), "reaction"
	case msg.GetContactMessage() != nil:
		return msg.GetContactMessage().GetDisplayName(), "contact"
	case msg.GetLocationMessage() != nil:
		return "", "location"
	case msg.GetEventMessage() != nil:
		// The event name is the bubble's preview/summary text.
		return msg.GetEventMessage().GetName(), "event"
	}
	return "", ""
}

// eventDetails pulls the structured fields out of a WhatsApp Events message,
// returning nil for any other message type. Start/end times are converted from
// the proto's Unix seconds to the Unix-ms the rest of the engine uses.
func eventDetails(msg *waE2E.Message) *EventDetails {
	ev := msg.GetEventMessage()
	if ev == nil {
		return nil
	}
	d := &EventDetails{
		Name:        ev.GetName(),
		Description: ev.GetDescription(),
		JoinLink:    ev.GetJoinLink(),
		IsCanceled:  ev.GetIsCanceled(),
		IsCall:      ev.GetIsScheduleCall(),
	}
	if t := ev.GetStartTime(); t != 0 {
		d.StartTS = t * 1000
	}
	if t := ev.GetEndTime(); t != 0 {
		d.EndTS = t * 1000
	}
	if loc := ev.GetLocation(); loc != nil {
		d.Latitude = loc.GetDegreesLatitude()
		d.Longitude = loc.GetDegreesLongitude()
		d.LocationName = loc.GetName()
	}
	return d
}

// eventResponseString maps the wire RSVP enum to the engine's string form.
func eventResponseString(r waE2E.EventResponseMessage_EventResponseType) string {
	switch r {
	case waE2E.EventResponseMessage_GOING:
		return "going"
	case waE2E.EventResponseMessage_NOT_GOING:
		return "not_going"
	case waE2E.EventResponseMessage_MAYBE:
		return "maybe"
	}
	return ""
}

// eventResponseEnum maps the engine's string form back to the wire RSVP enum.
func eventResponseEnum(s string) waE2E.EventResponseMessage_EventResponseType {
	switch s {
	case "going":
		return waE2E.EventResponseMessage_GOING
	case "not_going":
		return waE2E.EventResponseMessage_NOT_GOING
	case "maybe":
		return waE2E.EventResponseMessage_MAYBE
	}
	return waE2E.EventResponseMessage_UNKNOWN
}

// locationCoords pulls the latitude/longitude and place name from a location
// message, returning ok=false for any other message type.
func locationCoords(msg *waE2E.Message) (lat, lng float64, name string, ok bool) {
	loc := msg.GetLocationMessage()
	if loc == nil {
		return 0, 0, "", false
	}
	return loc.GetDegreesLatitude(), loc.GetDegreesLongitude(), loc.GetName(), true
}

// isRenderableMedia reports whether a media type is one we download and render
// inline (images and stickers).
func isRenderableMedia(mediaType string) bool {
	return mediaType == "image" || mediaType == "sticker"
}

// isDownloadableMedia reports whether a media type is one whose bytes we can
// fetch on demand. This is broader than isRenderableMedia: documents, audio and
// video aren't rendered inline but can still be downloaded and saved to disk.
func isDownloadableMedia(mediaType string) bool {
	switch mediaType {
	case "image", "sticker", "audio", "document", "video":
		return true
	}
	return false
}

// mediaMeta serializes the message proto for downloadable media so it can be
// downloaded on demand later (it carries the media keys / direct path). Returns
// nil for non-downloadable media, so non-media rows don't store a blob.
func mediaMeta(mediaType string, src *waE2E.Message) []byte {
	if src == nil || !isDownloadableMedia(mediaType) {
		return nil
	}
	b, err := proto.Marshal(src)
	if err != nil {
		return nil
	}
	return b
}

// DownloadMedia fetches a renderable message's media on demand, caching it to
// disk and recording the path. It is idempotent: if the file already exists the
// stored message is returned unchanged. Errors when the message has no stored
// download metadata (e.g. it predates media support) — such rows can only be
// recovered by re-syncing history.
func (e *Engine) DownloadMedia(chatJID, id string) (Message, error) {
	ctx := context.Background()
	m, meta, err := getMessageForMedia(ctx, e.db, chatJID, id)
	if err != nil {
		return Message{}, err
	}
	if !isDownloadableMedia(m.MediaType) {
		return m, nil
	}
	// Already downloaded and present on disk.
	if m.MediaPath != "" {
		if _, err := os.Stat(m.MediaPath); err == nil {
			return m, nil
		}
	}
	if len(meta) == 0 {
		return m, errors.New("no media metadata stored for this message; re-sync history to fetch it")
	}
	var src waE2E.Message
	if err := proto.Unmarshal(meta, &src); err != nil {
		return m, err
	}

	e.mediaSem <- struct{}{}
	defer func() { <-e.mediaSem }()

	path := e.mediaFilePath(m, &src)
	if _, err := os.Stat(path); err != nil {
		dctx, cancel := context.WithTimeout(ctx, 60*time.Second)
		defer cancel()
		data, err := e.client.DownloadAny(dctx, &src)
		if err != nil {
			e.logger.Printf("download media %s: %v", m.ID, err)
			return m, err
		}
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			e.logger.Printf("create media dir %s: %v", m.ID, err)
			return m, err
		}
		if err := os.WriteFile(path, data, 0o644); err != nil {
			e.logger.Printf("write media %s: %v", m.ID, err)
			return m, err
		}
	}
	if err := setMediaPath(ctx, e.db, chatJID, id, path); err != nil {
		e.logger.Printf("record media path %s: %v", m.ID, err)
		return m, err
	}
	m.MediaPath = path
	return m, nil
}

// mediaFilePath derives a stable cache path for a message's media file. For
// documents the file is stored in a per-message subfolder under its original
// filename, so dragging it out of the UI lands a correctly named file.
// SetWallpaper stores a chat's custom wallpaper from a local image file: it
// reads the file, persists the raw bytes as a BLOB in app_chat_wallpapers, and
// writes a copy into the on-disk wallpaper cache, returning that cache path so
// the UI can render it immediately.
func (e *Engine) SetWallpaper(chatJID, filePath string) (string, error) {
	data, err := os.ReadFile(filePath)
	if err != nil {
		return "", err
	}
	mimeType := detectMimeType(filePath, data)
	if !strings.HasPrefix(mimeType, "image/") {
		return "", errors.New("wallpaper must be a PNG or JPEG image")
	}
	ts := nowMillis()
	if err := setChatWallpaper(context.Background(), e.db, chatJID, data, mimeType, ts); err != nil {
		return "", err
	}
	return e.writeWallpaperCache(chatJID, data, mimeType, ts)
}

// WallpaperPath returns the on-disk cache path of a chat's stored wallpaper,
// materializing it from the DB blob on first use. It returns "" (no error) when
// the chat has no custom wallpaper.
func (e *Engine) WallpaperPath(chatJID string) (string, error) {
	data, mimeType, ts, err := getChatWallpaper(context.Background(), e.db, chatJID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return "", nil
		}
		return "", err
	}
	path := e.wallpaperCachePath(chatJID, mimeType, ts)
	if _, statErr := os.Stat(path); statErr == nil {
		return path, nil
	}
	return e.writeWallpaperCache(chatJID, data, mimeType, ts)
}

// ClearWallpaper removes a chat's stored wallpaper and any cached files.
func (e *Engine) ClearWallpaper(chatJID string) error {
	if err := deleteChatWallpaper(context.Background(), e.db, chatJID); err != nil {
		return err
	}
	e.removeWallpaperCache(chatJID)
	return nil
}

func (e *Engine) wallpaperDir() string { return filepath.Join(e.mediaDir, "wallpapers") }

// wallpaperCachePath embeds the update timestamp so a changed wallpaper yields a
// new path — the SwiftUI side caches decoded images by path, so this naturally
// busts the stale image.
func (e *Engine) wallpaperCachePath(chatJID, mimeType string, ts int64) string {
	name := sanitizeFilename(chatJID) + "_" + strconv.FormatInt(ts, 10) + imageExt(mimeType)
	return filepath.Join(e.wallpaperDir(), name)
}

// writeWallpaperCache drops any prior cache files for the chat, writes the new
// image and returns its path.
func (e *Engine) writeWallpaperCache(chatJID string, data []byte, mimeType string, ts int64) (string, error) {
	if err := os.MkdirAll(e.wallpaperDir(), 0o755); err != nil {
		return "", err
	}
	e.removeWallpaperCache(chatJID)
	path := e.wallpaperCachePath(chatJID, mimeType, ts)
	if err := os.WriteFile(path, data, 0o644); err != nil {
		return "", err
	}
	return path, nil
}

// removeWallpaperCache deletes every cached wallpaper file for the chat.
func (e *Engine) removeWallpaperCache(chatJID string) {
	matches, _ := filepath.Glob(filepath.Join(e.wallpaperDir(), sanitizeFilename(chatJID)+"_*"))
	for _, m := range matches {
		_ = os.Remove(m)
	}
}

// imageExt maps an image MIME type to a file extension for the wallpaper cache.
func imageExt(mimeType string) string {
	switch {
	case strings.Contains(mimeType, "png"):
		return ".png"
	case strings.Contains(mimeType, "jpeg"), strings.Contains(mimeType, "jpg"):
		return ".jpg"
	case strings.Contains(mimeType, "webp"):
		return ".webp"
	case strings.Contains(mimeType, "gif"):
		return ".gif"
	case strings.Contains(mimeType, "heic"):
		return ".heic"
	default:
		return ".img"
	}
}

func (e *Engine) mediaFilePath(m Message, src *waE2E.Message) string {
	if m.MediaType == "document" {
		name := strings.TrimSpace(src.GetDocumentMessage().GetFileName())
		if name == "" {
			name = m.ID + mediaExt(m.MediaType, src)
		}
		dir := filepath.Join(e.mediaDir, sanitizeFilename(m.ChatJID+"_"+m.ID))
		return filepath.Join(dir, sanitizeFilename(name))
	}
	return filepath.Join(e.mediaDir, sanitizeFilename(m.ChatJID+"_"+m.ID)+mediaExt(m.MediaType, src))
}

// mediaExt picks a file extension from the media's declared MIME type, with a
// sensible per-type fallback.
func mediaExt(mediaType string, src *waE2E.Message) string {
	mime := ""
	switch mediaType {
	case "image":
		mime = src.GetImageMessage().GetMimetype()
	case "sticker":
		mime = src.GetStickerMessage().GetMimetype()
	case "audio":
		mime = src.GetAudioMessage().GetMimetype()
	case "video":
		mime = src.GetVideoMessage().GetMimetype()
		if strings.Contains(mime, "webm") {
			return ".webm"
		}
		return ".mp4"
	case "document":
		// Documents are normally saved under their original filename; this
		// extension is only the fallback when that name is missing.
		if strings.Contains(src.GetDocumentMessage().GetMimetype(), "pdf") {
			return ".pdf"
		}
		return ".bin"
	}
	switch {
	case strings.Contains(mime, "png"):
		return ".png"
	case strings.Contains(mime, "webp"):
		return ".webp"
	case strings.Contains(mime, "gif"):
		return ".gif"
	case strings.Contains(mime, "jpeg"), strings.Contains(mime, "jpg"):
		return ".jpg"
	// Audio: WhatsApp voice notes are Opus-in-Ogg ("audio/ogg; codecs=opus");
	// regular audio attachments may be AAC/MP4 or MPEG.
	case strings.Contains(mime, "ogg"), strings.Contains(mime, "opus"):
		return ".ogg"
	case strings.Contains(mime, "mp4"), strings.Contains(mime, "aac"), strings.Contains(mime, "m4a"):
		return ".m4a"
	case strings.Contains(mime, "mpeg"), strings.Contains(mime, "mp3"):
		return ".mp3"
	case strings.Contains(mime, "wav"), strings.Contains(mime, "x-wav"):
		return ".wav"
	}
	if mediaType == "sticker" {
		return ".webp"
	}
	if mediaType == "audio" {
		// Best-effort default for voice notes when the MIME type is absent.
		return ".ogg"
	}
	return ".jpg"
}

// sanitizeFilename keeps a string safe to use as a single path component.
func sanitizeFilename(s string) string {
	var b strings.Builder
	for _, r := range s {
		switch {
		case r >= 'A' && r <= 'Z', r >= 'a' && r <= 'z', r >= '0' && r <= '9', r == '.', r == '-', r == '_':
			b.WriteRune(r)
		default:
			b.WriteRune('_')
		}
	}
	return b.String()
}

// resolveJID turns a phone number or a raw JID string into a types.JID.
func resolveJID(to string) (types.JID, error) {
	to = strings.TrimSpace(to)
	if to == "" {
		return types.JID{}, errors.New("empty recipient")
	}
	if strings.ContainsRune(to, '@') {
		return types.ParseJID(to)
	}
	// Strip common phone formatting.
	var digits strings.Builder
	for _, r := range to {
		if r >= '0' && r <= '9' {
			digits.WriteRune(r)
		}
	}
	if digits.Len() == 0 {
		return types.JID{}, errors.New("invalid recipient: " + to)
	}
	return types.NewJID(digits.String(), types.DefaultUserServer), nil
}
