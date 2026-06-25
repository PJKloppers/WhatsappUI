package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"time"
)

// appSchema holds the engine's own tables. They live in the same SQLite file as
// the whatsmeow session tables (managed by sqlstore) but use distinct names so
// the two never collide.
const appSchema = `
CREATE TABLE IF NOT EXISTS app_chats (
    jid                  TEXT PRIMARY KEY,
    name                 TEXT NOT NULL DEFAULT '',
    is_group             INTEGER NOT NULL DEFAULT 0,
    last_message_text    TEXT NOT NULL DEFAULT '',
    last_message_ts      INTEGER NOT NULL DEFAULT 0,
    last_message_from_me INTEGER NOT NULL DEFAULT 0,
    unread_count         INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS app_messages (
    chat_jid    TEXT NOT NULL,
    id          TEXT NOT NULL,
    sender_jid  TEXT NOT NULL DEFAULT '',
    sender_name TEXT NOT NULL DEFAULT '',
    from_me     INTEGER NOT NULL DEFAULT 0,
    text        TEXT NOT NULL DEFAULT '',
    media_type  TEXT NOT NULL DEFAULT '',
    media_path  TEXT NOT NULL DEFAULT '',
    media_meta  BLOB,
    latitude    REAL NOT NULL DEFAULT 0,
    longitude   REAL NOT NULL DEFAULT 0,
    event_json  TEXT NOT NULL DEFAULT '',
    ts          INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (chat_jid, id)
);

CREATE INDEX IF NOT EXISTS idx_app_messages_chat_ts ON app_messages (chat_jid, ts);

-- RSVPs to event messages. One row per (event, responder); a new RSVP from the
-- same responder overwrites the old one, mirroring WhatsApp's single-choice UI.
CREATE TABLE IF NOT EXISTS app_event_responses (
    chat_jid       TEXT NOT NULL,
    event_id       TEXT NOT NULL,
    responder_jid  TEXT NOT NULL,
    responder_name TEXT NOT NULL DEFAULT '',
    response       TEXT NOT NULL DEFAULT '',
    ts             INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (chat_jid, event_id, responder_jid)
);

-- Per-chat custom wallpaper. One row per chat; the raw PNG/JPEG bytes are stored
-- as a BLOB and materialized to a cache file on disk for rendering.
CREATE TABLE IF NOT EXISTS app_chat_wallpapers (
    chat_jid   TEXT PRIMARY KEY,
    image      BLOB NOT NULL,
    mime       TEXT NOT NULL DEFAULT '',
    updated_ts INTEGER NOT NULL DEFAULT 0
);
`

// migrations bring databases created before inline-media support up to date.
// SQLite has no "ADD COLUMN IF NOT EXISTS", so the duplicate-column error each
// statement raises once the column already exists is ignored.
//
//   - media_path: absolute path to the downloaded media file.
//   - media_meta: the serialized waE2E.Message proto, kept so renderable media
//     can be downloaded on demand (it carries the media keys / direct path).
var migrations = []string{
	`ALTER TABLE app_messages ADD COLUMN media_path TEXT NOT NULL DEFAULT ''`,
	`ALTER TABLE app_messages ADD COLUMN media_meta BLOB`,
	`ALTER TABLE app_messages ADD COLUMN latitude REAL NOT NULL DEFAULT 0`,
	`ALTER TABLE app_messages ADD COLUMN longitude REAL NOT NULL DEFAULT 0`,
	`ALTER TABLE app_messages ADD COLUMN event_json TEXT NOT NULL DEFAULT ''`,
}

// Chat is the JSON shape returned to the SwiftUI app for the chat list.
type Chat struct {
	JID                string `json:"jid"`
	Name               string `json:"name"`
	IsGroup            bool   `json:"is_group"`
	LastMessageText    string `json:"last_message_text"`
	LastMessageTS      int64  `json:"last_message_ts"`
	LastMessageFromMe  bool   `json:"last_message_from_me"`
	UnreadCount        int    `json:"unread_count"`
}

// Message is the JSON shape returned for a conversation's messages.
type Message struct {
	ChatJID    string `json:"chat_jid"`
	ID         string `json:"id"`
	SenderJID  string `json:"sender_jid"`
	SenderName string `json:"sender_name"`
	FromMe     bool   `json:"from_me"`
	Text       string `json:"text"`
	MediaType  string `json:"media_type"`
	// MediaPath is the absolute path to the downloaded media file on disk, or ""
	// when the message has no media or it has not been downloaded yet.
	MediaPath string `json:"media_path"`
	// Latitude/Longitude carry the coordinates of a "location" message; both are
	// 0 for every other message type.
	Latitude  float64 `json:"latitude"`
	Longitude float64 `json:"longitude"`
	// Event carries the details of an "event" message (media_type == "event") and
	// is nil for every other message type.
	Event *EventDetails `json:"event,omitempty"`
	TS    int64         `json:"ts"`
}

// EventDetails is the payload of a WhatsApp Events message: a scheduled event
// other members can RSVP to. The core fields are persisted as JSON in the
// app_messages.event_json column; Responses and MyResponse are not stored there
// — they are aggregated from app_event_responses each time the message loads.
type EventDetails struct {
	Name         string  `json:"name"`
	Description  string  `json:"description,omitempty"`
	StartTS      int64   `json:"start_ts,omitempty"` // Unix ms
	EndTS        int64   `json:"end_ts,omitempty"`   // Unix ms
	JoinLink     string  `json:"join_link,omitempty"`
	Latitude     float64 `json:"latitude,omitempty"`
	Longitude    float64 `json:"longitude,omitempty"`
	LocationName string  `json:"location_name,omitempty"`
	IsCanceled   bool    `json:"is_canceled,omitempty"`
	IsCall       bool    `json:"is_call,omitempty"`

	// Aggregated at load time; not stored in event_json.
	Responses  []EventResponse `json:"responses,omitempty"`
	MyResponse string          `json:"my_response,omitempty"` // "going" | "maybe" | "not_going" | ""
}

// EventResponse is one member's RSVP to an event.
type EventResponse struct {
	ResponderJID  string `json:"responder_jid"`
	ResponderName string `json:"responder_name,omitempty"`
	Response      string `json:"response"` // "going" | "maybe" | "not_going"
	TS            int64  `json:"ts"`
}

// initSchema creates the engine tables if they do not yet exist.
func initSchema(ctx context.Context, db *sql.DB) error {
	if _, err := db.ExecContext(ctx, appSchema); err != nil {
		return err
	}
	// Best-effort migrations for pre-existing databases. A duplicate-column error
	// just means the schema is already current, so it is safe to ignore.
	for _, stmt := range migrations {
		_, _ = db.ExecContext(ctx, stmt)
	}
	return nil
}

// upsertMessage stores a message and rolls the parent chat's preview/unread
// state forward when this message is newer than what we already have.
func upsertMessage(ctx context.Context, db *sql.DB, m Message, mediaMeta []byte, chatName string, isGroup bool) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	// Serialize the core event fields (RSVPs live in their own table, so clear
	// the aggregated fields before storing). Empty string for non-event messages.
	eventJSON := ""
	if m.Event != nil {
		core := *m.Event
		core.Responses = nil
		core.MyResponse = ""
		if b, err := json.Marshal(&core); err == nil {
			eventJSON = string(b)
		}
	}

	if _, err := tx.ExecContext(ctx,
		`INSERT INTO app_messages (chat_jid, id, sender_jid, sender_name, from_me, text, media_type, media_path, media_meta, latitude, longitude, event_json, ts)
		 VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(chat_jid, id) DO UPDATE SET
		   text=excluded.text, media_type=excluded.media_type, sender_name=excluded.sender_name,
		   latitude=excluded.latitude, longitude=excluded.longitude,
		   event_json = CASE WHEN excluded.event_json != '' THEN excluded.event_json ELSE app_messages.event_json END,
		   media_path = CASE WHEN excluded.media_path != '' THEN excluded.media_path ELSE app_messages.media_path END,
		   media_meta = CASE WHEN excluded.media_meta IS NOT NULL THEN excluded.media_meta ELSE app_messages.media_meta END`,
		m.ChatJID, m.ID, m.SenderJID, m.SenderName, boolToInt(m.FromMe), m.Text, m.MediaType, m.MediaPath, mediaMeta, m.Latitude, m.Longitude, eventJSON, m.TS,
	); err != nil {
		return err
	}

	preview := m.Text
	if preview == "" && m.MediaType != "" {
		preview = "[" + m.MediaType + "]"
	}

	// Insert or advance the chat row. unread_count only bumps for newer
	// inbound messages.
	unreadDelta := 0
	if !m.FromMe {
		unreadDelta = 1
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count)
		 VALUES (?, ?, ?, ?, ?, ?, ?)
		 ON CONFLICT(jid) DO UPDATE SET
		   name = CASE WHEN excluded.name != '' THEN excluded.name ELSE app_chats.name END,
		   last_message_text = CASE WHEN excluded.last_message_ts >= app_chats.last_message_ts THEN excluded.last_message_text ELSE app_chats.last_message_text END,
		   last_message_ts = MAX(app_chats.last_message_ts, excluded.last_message_ts),
		   last_message_from_me = CASE WHEN excluded.last_message_ts >= app_chats.last_message_ts THEN excluded.last_message_from_me ELSE app_chats.last_message_from_me END,
		   unread_count = app_chats.unread_count + ?`,
		m.ChatJID, chatName, boolToInt(isGroup), preview, m.TS, boolToInt(m.FromMe), unreadDelta, unreadDelta,
	); err != nil {
		return err
	}

	return tx.Commit()
}

// listChats returns chats newest-first.
func listChats(ctx context.Context, db *sql.DB) ([]Chat, error) {
	rows, err := db.QueryContext(ctx,
		`SELECT jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count
		 FROM app_chats ORDER BY last_message_ts DESC`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	chats := []Chat{}
	for rows.Next() {
		var c Chat
		var isGroup, fromMe int
		if err := rows.Scan(&c.JID, &c.Name, &isGroup, &c.LastMessageText, &c.LastMessageTS, &fromMe, &c.UnreadCount); err != nil {
			return nil, err
		}
		c.IsGroup = isGroup != 0
		c.LastMessageFromMe = fromMe != 0
		chats = append(chats, c)
	}
	return chats, rows.Err()
}

// listMessages returns the most recent `limit` messages for a chat, oldest-first.
// selfJID is used to mark the user's own RSVP on event messages.
func listMessages(ctx context.Context, db *sql.DB, chatJID, selfJID string, limit int) ([]Message, error) {
	return listMessagesBefore(ctx, db, chatJID, selfJID, 0, limit)
}

// listMessagesBefore returns up to `limit` messages for a chat strictly older
// than `beforeTS` (Unix ms), oldest-first. A beforeTS <= 0 means "from the most
// recent message", so it's used for both the initial page and paging further
// back as the user scrolls up.
func listMessagesBefore(ctx context.Context, db *sql.DB, chatJID, selfJID string, beforeTS int64, limit int) ([]Message, error) {
	if limit <= 0 || limit > 1000 {
		limit = 200
	}
	if beforeTS <= 0 {
		beforeTS = 1 << 62
	}
	rows, err := db.QueryContext(ctx,
		`SELECT chat_jid, id, sender_jid, sender_name, from_me, text, media_type, media_path, latitude, longitude, event_json, ts
		 FROM (
		   SELECT * FROM app_messages WHERE chat_jid = ? AND ts < ? ORDER BY ts DESC LIMIT ?
		 ) ORDER BY ts ASC`,
		chatJID, beforeTS, limit)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	msgs := []Message{}
	for rows.Next() {
		var m Message
		var fromMe int
		var eventJSON string
		if err := rows.Scan(&m.ChatJID, &m.ID, &m.SenderJID, &m.SenderName, &fromMe, &m.Text, &m.MediaType, &m.MediaPath, &m.Latitude, &m.Longitude, &eventJSON, &m.TS); err != nil {
			return nil, err
		}
		m.FromMe = fromMe != 0
		if eventJSON != "" {
			var ev EventDetails
			if json.Unmarshal([]byte(eventJSON), &ev) == nil {
				m.Event = &ev
			}
		}
		msgs = append(msgs, m)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	// Aggregate RSVPs for any event messages in this page (separate queries so the
	// scan above stays simple and the rows cursor is already drained).
	for i := range msgs {
		if msgs[i].Event == nil {
			continue
		}
		responses, err := loadEventResponses(ctx, db, msgs[i].ChatJID, msgs[i].ID)
		if err != nil {
			return nil, err
		}
		msgs[i].Event.Responses = responses
		for _, r := range responses {
			if r.ResponderJID == selfJID {
				msgs[i].Event.MyResponse = r.Response
				break
			}
		}
	}
	return msgs, nil
}

// upsertEventResponse records (or overwrites) one member's RSVP to an event.
func upsertEventResponse(ctx context.Context, db *sql.DB, chatJID, eventID string, r EventResponse) error {
	_, err := db.ExecContext(ctx,
		`INSERT INTO app_event_responses (chat_jid, event_id, responder_jid, responder_name, response, ts)
		 VALUES (?, ?, ?, ?, ?, ?)
		 ON CONFLICT(chat_jid, event_id, responder_jid) DO UPDATE SET
		   response=excluded.response, ts=excluded.ts,
		   responder_name = CASE WHEN excluded.responder_name != '' THEN excluded.responder_name ELSE app_event_responses.responder_name END`,
		chatJID, eventID, r.ResponderJID, r.ResponderName, r.Response, r.TS)
	return err
}

// loadEventResponses returns all RSVPs for an event, newest-first.
func loadEventResponses(ctx context.Context, db *sql.DB, chatJID, eventID string) ([]EventResponse, error) {
	rows, err := db.QueryContext(ctx,
		`SELECT responder_jid, responder_name, response, ts
		 FROM app_event_responses WHERE chat_jid = ? AND event_id = ? ORDER BY ts DESC`,
		chatJID, eventID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	out := []EventResponse{}
	for rows.Next() {
		var r EventResponse
		if err := rows.Scan(&r.ResponderJID, &r.ResponderName, &r.Response, &r.TS); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// setMediaPath records the on-disk location of a downloaded media file.
func setMediaPath(ctx context.Context, db *sql.DB, chatJID, id, path string) error {
	_, err := db.ExecContext(ctx,
		`UPDATE app_messages SET media_path = ? WHERE chat_jid = ? AND id = ?`,
		path, chatJID, id)
	return err
}

// getMessageForMedia loads a single message plus its stored download metadata,
// used to satisfy on-demand media downloads. mediaMeta is nil for messages with
// no media (or those stored before media metadata was persisted).
func getMessageForMedia(ctx context.Context, db *sql.DB, chatJID, id string) (Message, []byte, error) {
	var m Message
	var fromMe int
	var mediaMeta []byte
	err := db.QueryRowContext(ctx,
		`SELECT chat_jid, id, sender_jid, sender_name, from_me, text, media_type, media_path, media_meta, ts
		 FROM app_messages WHERE chat_jid = ? AND id = ?`,
		chatJID, id).
		Scan(&m.ChatJID, &m.ID, &m.SenderJID, &m.SenderName, &fromMe, &m.Text, &m.MediaType, &m.MediaPath, &mediaMeta, &m.TS)
	if err != nil {
		return Message{}, nil, err
	}
	m.FromMe = fromMe != 0
	return m, mediaMeta, nil
}

// getMessage loads a single message by id, hydrating its event details and
// aggregated RSVPs (with the user's own response marked via selfJID). Used to
// rebroadcast an event after its responses change.
func getMessage(ctx context.Context, db *sql.DB, chatJID, id, selfJID string) (Message, error) {
	var m Message
	var fromMe int
	var eventJSON string
	err := db.QueryRowContext(ctx,
		`SELECT chat_jid, id, sender_jid, sender_name, from_me, text, media_type, media_path, latitude, longitude, event_json, ts
		 FROM app_messages WHERE chat_jid = ? AND id = ?`,
		chatJID, id).
		Scan(&m.ChatJID, &m.ID, &m.SenderJID, &m.SenderName, &fromMe, &m.Text, &m.MediaType, &m.MediaPath, &m.Latitude, &m.Longitude, &eventJSON, &m.TS)
	if err != nil {
		return Message{}, err
	}
	m.FromMe = fromMe != 0
	if eventJSON != "" {
		var ev EventDetails
		if json.Unmarshal([]byte(eventJSON), &ev) == nil {
			responses, err := loadEventResponses(ctx, db, chatJID, id)
			if err != nil {
				return Message{}, err
			}
			ev.Responses = responses
			for _, r := range responses {
				if r.ResponderJID == selfJID {
					ev.MyResponse = r.Response
					break
				}
			}
			m.Event = &ev
		}
	}
	return m, nil
}

// clearUnread resets the unread counter for a chat (called when the UI opens it).
func clearUnread(ctx context.Context, db *sql.DB, chatJID string) error {
	_, err := db.ExecContext(ctx, `UPDATE app_chats SET unread_count = 0 WHERE jid = ?`, chatJID)
	return err
}

// setChatName updates a chat's display name if we learn a better one.
func setChatName(ctx context.Context, db *sql.DB, jid, name string, isGroup bool) error {
	if name == "" {
		return nil
	}
	_, err := db.ExecContext(ctx,
		`INSERT INTO app_chats (jid, name, is_group) VALUES (?, ?, ?)
		 ON CONFLICT(jid) DO UPDATE SET name = excluded.name`,
		jid, name, boolToInt(isGroup))
	return err
}

// setChatWallpaper stores (or replaces) a chat's custom wallpaper image blob.
func setChatWallpaper(ctx context.Context, db *sql.DB, chatJID string, image []byte, mimeType string, ts int64) error {
	_, err := db.ExecContext(ctx,
		`INSERT INTO app_chat_wallpapers (chat_jid, image, mime, updated_ts)
		 VALUES (?, ?, ?, ?)
		 ON CONFLICT(chat_jid) DO UPDATE SET
		   image=excluded.image, mime=excluded.mime, updated_ts=excluded.updated_ts`,
		chatJID, image, mimeType, ts)
	return err
}

// getChatWallpaper returns a chat's stored wallpaper image bytes, MIME type and
// update timestamp. It returns sql.ErrNoRows when the chat has no wallpaper.
func getChatWallpaper(ctx context.Context, db *sql.DB, chatJID string) ([]byte, string, int64, error) {
	var image []byte
	var mimeType string
	var ts int64
	err := db.QueryRowContext(ctx,
		`SELECT image, mime, updated_ts FROM app_chat_wallpapers WHERE chat_jid = ?`,
		chatJID).Scan(&image, &mimeType, &ts)
	if err != nil {
		return nil, "", 0, err
	}
	return image, mimeType, ts, nil
}

// deleteChatWallpaper removes a chat's stored wallpaper.
func deleteChatWallpaper(ctx context.Context, db *sql.DB, chatJID string) error {
	_, err := db.ExecContext(ctx, `DELETE FROM app_chat_wallpapers WHERE chat_jid = ?`, chatJID)
	return err
}

func boolToInt(b bool) int {
	if b {
		return 1
	}
	return 0
}

func nowMillis() int64 { return time.Now().UnixMilli() }
