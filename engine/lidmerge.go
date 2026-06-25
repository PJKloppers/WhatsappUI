package main

import (
	"context"
	"database/sql"
	"strings"

	"go.mau.fi/whatsmeow/types"
)

// isPlaceholderChatName reports whether a stored chat name is not a real human
// name — either empty or just the bare digits of a phone/LID JID, which is the
// fallback the engine persists when no contact name is known.
func isPlaceholderChatName(name string) bool {
	name = strings.TrimSpace(name)
	if name == "" {
		return true
	}
	for _, r := range name {
		if r < '0' || r > '9' {
			return false
		}
	}
	return true
}

// mergeLIDChats collapses chats stored under an opaque @lid (linked-identity)
// JID into the phone-number (@s.whatsapp.net) JID of the same contact, using
// the LID↔phone mapping whatsmeow persists in whatsmeow_lid_map.
//
// WhatsApp addresses a 1:1 conversation by either form interchangeably — older
// history and outgoing messages tend to use the phone number, while newer
// inbound traffic increasingly uses the LID. Storing both yields two chat rows
// (and two split message histories) for a single thread. This one-time repair
// runs at startup so existing databases heal; canonicalChatJID prevents new
// splits going forward.
//
// It is a no-op when the lid_map table is absent (a brand-new store) or holds
// no mappings.
func mergeLIDChats(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx, `SELECT lid, pn FROM whatsmeow_lid_map`)
	if err != nil {
		// Table not created yet (fresh store): nothing to merge.
		return nil
	}
	type pair struct{ lid, pn string }
	var pairs []pair
	for rows.Next() {
		var p pair
		if err := rows.Scan(&p.lid, &p.pn); err != nil {
			rows.Close()
			return err
		}
		pairs = append(pairs, p)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return err
	}
	rows.Close()

	for _, p := range pairs {
		lidJID := types.NewJID(p.lid, types.HiddenUserServer).String()
		pnJID := types.NewJID(p.pn, types.DefaultUserServer).String()
		if err := mergeOneLIDChat(ctx, db, lidJID, pnJID); err != nil {
			return err
		}
	}
	return nil
}

// mergeOneLIDChat moves everything stored under lidJID onto pnJID and removes
// the LID rows. The surviving chat row keeps the newer of the two previews and
// the summed unread count.
func mergeOneLIDChat(ctx context.Context, db *sql.DB, lidJID, pnJID string) error {
	// Skip quickly when nothing is stored under the LID jid.
	var lidMsgs, lidChats int
	if err := db.QueryRowContext(ctx,
		`SELECT (SELECT COUNT(*) FROM app_messages WHERE chat_jid=?),
		        (SELECT COUNT(*) FROM app_chats    WHERE jid=?)`,
		lidJID, lidJID).Scan(&lidMsgs, &lidChats); err != nil {
		return err
	}
	if lidMsgs == 0 && lidChats == 0 {
		return nil
	}

	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	// Move messages to the phone-number jid. UPDATE OR IGNORE skips any row that
	// would collide with an existing (chat_jid, id); the follow-up DELETE clears
	// those leftovers so no LID-keyed rows survive.
	if _, err := tx.ExecContext(ctx,
		`UPDATE OR IGNORE app_messages SET chat_jid=? WHERE chat_jid=?`, pnJID, lidJID); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`DELETE FROM app_messages WHERE chat_jid=?`, lidJID); err != nil {
		return err
	}

	// Merge the two chat rows. Read whichever exist, then write the combined
	// state onto the phone-number row.
	type chatRow struct {
		name    string
		text    string
		ts      int64
		fromMe  int64
		unread  int64
		present bool
	}
	read := func(jid string) (chatRow, error) {
		var c chatRow
		err := tx.QueryRowContext(ctx,
			`SELECT name, last_message_text, last_message_ts, last_message_from_me, unread_count
			 FROM app_chats WHERE jid=?`, jid).
			Scan(&c.name, &c.text, &c.ts, &c.fromMe, &c.unread)
		if err == sql.ErrNoRows {
			return c, nil
		}
		if err != nil {
			return c, err
		}
		c.present = true
		return c, nil
	}
	lid, err := read(lidJID)
	if err != nil {
		return err
	}
	pn, err := read(pnJID)
	if err != nil {
		return err
	}

	// Compose the merged row: newest preview wins, unread counts sum, and a
	// human name is preferred over an empty one.
	merged := pn
	if lid.ts >= pn.ts {
		merged.text, merged.ts, merged.fromMe = lid.text, lid.ts, lid.fromMe
	}
	merged.unread = pn.unread + lid.unread
	// Keep the most human name. WhatsApp may resolve the real contact name on
	// only one of the two forms while the other holds a bare phone-number
	// placeholder, so prefer whichever row has a non-placeholder name.
	if isPlaceholderChatName(merged.name) && !isPlaceholderChatName(lid.name) {
		merged.name = lid.name
	}

	if _, err := tx.ExecContext(ctx,
		`INSERT INTO app_chats (jid, name, is_group, last_message_text, last_message_ts, last_message_from_me, unread_count)
		 VALUES (?, ?, 0, ?, ?, ?, ?)
		 ON CONFLICT(jid) DO UPDATE SET
		   name=excluded.name,
		   last_message_text=excluded.last_message_text,
		   last_message_ts=excluded.last_message_ts,
		   last_message_from_me=excluded.last_message_from_me,
		   unread_count=excluded.unread_count`,
		pnJID, merged.name, merged.text, merged.ts, merged.fromMe, merged.unread); err != nil {
		return err
	}

	if _, err := tx.ExecContext(ctx, `DELETE FROM app_chats WHERE jid=?`, lidJID); err != nil {
		return err
	}

	return tx.Commit()
}
