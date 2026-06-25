package main

import (
	"context"
	"database/sql"
	"testing"

	_ "modernc.org/sqlite"
)

// newTestDB opens an in-memory SQLite store with the engine's app tables plus a
// minimal whatsmeow_lid_map table, mirroring the production schema closely
// enough to exercise the LID→PN chat merge.
func newTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", "file::memory:?cache=shared")
	if err != nil {
		t.Fatalf("open db: %v", err)
	}
	db.SetMaxOpenConns(1)
	ctx := context.Background()
	if err := initSchema(ctx, db); err != nil {
		t.Fatalf("init schema: %v", err)
	}
	if _, err := db.ExecContext(ctx,
		`CREATE TABLE whatsmeow_lid_map (lid TEXT PRIMARY KEY, pn TEXT UNIQUE NOT NULL)`); err != nil {
		t.Fatalf("create lid_map: %v", err)
	}
	t.Cleanup(func() { db.Close() })
	return db
}

func mustExec(t *testing.T, db *sql.DB, q string, args ...any) {
	t.Helper()
	if _, err := db.ExecContext(context.Background(), q, args...); err != nil {
		t.Fatalf("exec %q: %v", q, err)
	}
}

func countRows(t *testing.T, db *sql.DB, q string, args ...any) int {
	t.Helper()
	var n int
	if err := db.QueryRowContext(context.Background(), q, args...).Scan(&n); err != nil {
		t.Fatalf("count %q: %v", q, err)
	}
	return n
}

// A conversation present under BOTH its @lid and @s.whatsapp.net JID must
// collapse into a single chat keyed by the phone number, with every message and
// the newest preview/unread state preserved.
func TestMergeLIDChats_UnifiesDuplicateThread(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	const (
		lidJID = "80242941108289@lid"
		pnJID  = "27747758922@s.whatsapp.net"
	)
	mustExec(t, db, `INSERT INTO whatsmeow_lid_map (lid, pn) VALUES (?, ?)`,
		"80242941108289", "27747758922")

	// PN chat: older history, 2 messages, last preview "[document]" at ts 100.
	mustExec(t, db, `INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count) VALUES (?,?,?,?,?,?,?)`,
		pnJID, "Paul Kloppers", 0, "[document]", 100, 1, 1)
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, pnJID, "p1", 90, "hi")
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, pnJID, "p2", 100, "")

	// LID chat: newer messages, last preview "🤮" at ts 200, 2 unread.
	mustExec(t, db, `INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count) VALUES (?,?,?,?,?,?,?)`,
		lidJID, "Paul Kloppers", 0, "🤮", 200, 0, 2)
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, lidJID, "l1", 150, "yo")
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, lidJID, "l2", 200, "🤮")

	if err := mergeLIDChats(ctx, db); err != nil {
		t.Fatalf("mergeLIDChats: %v", err)
	}

	// The LID chat row and its messages must be gone.
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_chats WHERE jid=?`, lidJID); n != 0 {
		t.Errorf("lid chat row still present: %d", n)
	}
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_messages WHERE chat_jid=?`, lidJID); n != 0 {
		t.Errorf("lid messages still present: %d", n)
	}

	// Exactly one chat row remains, keyed by the phone number.
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_chats`); n != 1 {
		t.Errorf("expected 1 chat row, got %d", n)
	}

	// All four messages now live under the PN jid.
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_messages WHERE chat_jid=?`, pnJID); n != 4 {
		t.Errorf("expected 4 messages under pn, got %d", n)
	}

	// The surviving chat row carries the NEWEST message's preview + summed unread.
	var preview string
	var ts, unread, fromMe int64
	if err := db.QueryRowContext(ctx,
		`SELECT last_message_text, last_message_ts, last_message_from_me, unread_count FROM app_chats WHERE jid=?`, pnJID).
		Scan(&preview, &ts, &fromMe, &unread); err != nil {
		t.Fatalf("read merged chat: %v", err)
	}
	if preview != "🤮" {
		t.Errorf("preview = %q, want newest 🤮", preview)
	}
	if ts != 200 {
		t.Errorf("last_message_ts = %d, want 200", ts)
	}
	if fromMe != 0 {
		t.Errorf("last_message_from_me = %d, want 0", fromMe)
	}
	if unread != 3 {
		t.Errorf("unread_count = %d, want summed 3", unread)
	}
}

// A LID chat whose phone number is known but which has NO competing PN row must
// still be renamed to the phone-number JID, so future PN-keyed messages don't
// fork a second thread.
func TestMergeLIDChats_RenamesLIDOnlyChat(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	const (
		lidJID = "84958848806961@lid"
		pnJID  = "27813873655@s.whatsapp.net"
	)
	mustExec(t, db, `INSERT INTO whatsmeow_lid_map (lid, pn) VALUES (?, ?)`,
		"84958848806961", "27813873655")
	mustExec(t, db, `INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count) VALUES (?,?,?,?,?,?,?)`,
		lidJID, "Bob", 0, "hello", 50, 0, 1)
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, lidJID, "x1", 50, "hello")

	if err := mergeLIDChats(ctx, db); err != nil {
		t.Fatalf("mergeLIDChats: %v", err)
	}

	if n := countRows(t, db, `SELECT COUNT(*) FROM app_chats WHERE jid=?`, lidJID); n != 0 {
		t.Errorf("lid-only chat not renamed, still present: %d", n)
	}
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_chats WHERE jid=?`, pnJID); n != 1 {
		t.Errorf("expected renamed pn chat, got %d", n)
	}
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_messages WHERE chat_jid=?`, pnJID); n != 1 {
		t.Errorf("expected message moved to pn, got %d", n)
	}
	var name string
	if err := db.QueryRowContext(ctx, `SELECT name FROM app_chats WHERE jid=?`, pnJID).Scan(&name); err != nil {
		t.Fatalf("read renamed chat: %v", err)
	}
	if name != "Bob" {
		t.Errorf("name = %q, want preserved Bob", name)
	}
}

// When the merged rows disagree on name, a real contact name must win over a
// bare phone-number placeholder, regardless of which row (LID or PN) carries
// which. WhatsApp may resolve the human name on only one of the two forms.
func TestMergeLIDChats_PrefersHumanNameOverDigits(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	const (
		lidJID = "89666166497509@lid"
		pnJID  = "27718652501@s.whatsapp.net"
	)
	mustExec(t, db, `INSERT INTO whatsmeow_lid_map (lid, pn) VALUES (?, ?)`,
		"89666166497509", "27718652501")

	// The PN row carries only the raw number as its name; the LID row has the
	// real contact name and the newest message.
	mustExec(t, db, `INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count) VALUES (?,?,?,?,?,?,?)`,
		pnJID, "27718652501", 0, "older", 100, 0, 0)
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, pnJID, "p1", 100, "older")
	mustExec(t, db, `INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count) VALUES (?,?,?,?,?,?,?)`,
		lidJID, "《 Dr Bianca 》", 0, "newer", 200, 0, 1)
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, lidJID, "l1", 200, "newer")

	if err := mergeLIDChats(ctx, db); err != nil {
		t.Fatalf("mergeLIDChats: %v", err)
	}

	var name string
	if err := db.QueryRowContext(ctx, `SELECT name FROM app_chats WHERE jid=?`, pnJID).Scan(&name); err != nil {
		t.Fatalf("read merged chat: %v", err)
	}
	if name != "《 Dr Bianca 》" {
		t.Errorf("name = %q, want human name 《 Dr Bianca 》 to win over digits", name)
	}
}

// A LID with no phone mapping must be left completely untouched.
func TestMergeLIDChats_LeavesUnmappedLIDAlone(t *testing.T) {
	db := newTestDB(t)
	ctx := context.Background()

	const lidJID = "99999999999999@lid"
	mustExec(t, db, `INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count) VALUES (?,?,?,?,?,?,?)`,
		lidJID, "Unknown", 0, "ping", 10, 0, 0)
	mustExec(t, db, `INSERT INTO app_messages (chat_jid, id, ts, text) VALUES (?,?,?,?)`, lidJID, "u1", 10, "ping")

	if err := mergeLIDChats(ctx, db); err != nil {
		t.Fatalf("mergeLIDChats: %v", err)
	}

	if n := countRows(t, db, `SELECT COUNT(*) FROM app_chats WHERE jid=?`, lidJID); n != 1 {
		t.Errorf("unmapped lid chat was touched: %d", n)
	}
	if n := countRows(t, db, `SELECT COUNT(*) FROM app_messages WHERE chat_jid=?`, lidJID); n != 1 {
		t.Errorf("unmapped lid messages were touched: %d", n)
	}
}
