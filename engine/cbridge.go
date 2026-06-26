// cbridge.go exposes the engine over a tiny C ABI so it can be statically
// linked into the SwiftUI app as a single binary (go build -buildmode=c-archive).
//
// Strings cross the boundary as UTF-8 C strings. Every *C.char this package
// returns is malloc-allocated and MUST be released by the caller with
// WAEngineFree. List/object results are returned as JSON the Swift side decodes.
//
// The event model is a single blocking consumer: the app spins one background
// thread that loops on WAEngineNextEvent, which blocks until the next engine
// event (qr / auth / message / chats_updated) is available.
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"log"
	"os"
	"strconv"
	"strings"
	"sync"
	"unsafe"
)

var (
	gMu     sync.Mutex
	gEngine *Engine
	gLogger = log.New(os.Stderr, "[wa-engine] ", log.LstdFlags|log.Lmsgprefix)
)

func engine() *Engine {
	gMu.Lock()
	defer gMu.Unlock()
	return gEngine
}

// cstr copies a Go string into a malloc'd C string (freed via WAEngineFree).
func cstr(s string) *C.char { return C.CString(s) }

// jsonResult marshals v and returns it as a C string.
func jsonResult(v any) *C.char {
	b, err := json.Marshal(v)
	if err != nil {
		b, _ = json.Marshal(map[string]string{"error": err.Error()})
	}
	return cstr(string(b))
}

//export WAEngineStart
//
// Initializes the engine against the given SQLite path and begins the WhatsApp
// connection / QR pairing flow. Returns 0 on success, non-zero on failure.
func WAEngineStart(dbPath *C.char) C.int {
	gMu.Lock()
	defer gMu.Unlock()
	if gEngine != nil {
		return 0
	}
	eng, err := NewEngine(context.Background(), C.GoString(dbPath), gLogger)
	if err != nil {
		gLogger.Printf("start: %v", err)
		return 1
	}
	gEngine = eng
	eng.Start(context.Background())
	return 0
}

//export WAEngineNextEvent
//
// Blocks until the next engine event and returns it as a JSON envelope
// {"type":"...","data":{...}}. Returns {"type":"closed"} if not started.
func WAEngineNextEvent() *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"type":"closed"}`)
	}
	return jsonResult(e.hub.Next())
}

//export WAEngineHealth
func WAEngineHealth() *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"ok":false,"authenticated":false,"jid":"","auth_state":""}`)
	}
	return jsonResult(map[string]any{
		"ok":            true,
		"authenticated": e.Authenticated(),
		"jid":           e.SelfJID(),
		"auth_state":    e.hub.AuthState(),
	})
}

//export WAEngineChats
//
// Returns the chat list as a JSON array.
func WAEngineChats() *C.char {
	e := engine()
	if e == nil {
		return cstr("[]")
	}
	chats, err := listChats(context.Background(), e.db)
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(chats)
}

//export WAEngineMessages
//
// Returns up to `limit` messages for a chat (oldest-first) as a JSON array.
func WAEngineMessages(chatJID *C.char, limit C.int) *C.char {
	e := engine()
	if e == nil {
		return cstr("[]")
	}
	msgs, err := listMessages(context.Background(), e.db, C.GoString(chatJID), e.SelfJID(), int(limit))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(msgs)
}

//export WAEngineMessagesBefore
//
// Returns up to `limit` messages for a chat strictly older than `beforeTS`
// (Unix ms), oldest-first, as a JSON array. Used to page further back as the
// user scrolls up.
func WAEngineMessagesBefore(chatJID *C.char, beforeTS C.longlong, limit C.int) *C.char {
	e := engine()
	if e == nil {
		return cstr("[]")
	}
	msgs, err := listMessagesBefore(context.Background(), e.db, C.GoString(chatJID), e.SelfJID(), int64(beforeTS), int(limit))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(msgs)
}

//export WAEngineSend
//
// Sends a text message. Returns {"message":{...}} on success or {"error":"..."}.
func WAEngineSend(to *C.char, text *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	m, err := e.SendText(context.Background(), C.GoString(to), C.GoString(text))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

//export WAEngineSendLocation
//
// Sends a static location (pin) message with the given coordinates and an
// optional place name. Returns {"message":{...}} on success or {"error":"..."}.
// Network-backed; call off the main thread.
func WAEngineSendLocation(to *C.char, lat C.double, lng C.double, name *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	m, err := e.SendLocation(context.Background(), C.GoString(to), float64(lat), float64(lng), C.GoString(name))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

//export WAEngineSendMedia
//
// Uploads a local file and sends it to the chat — images as image messages,
// everything else as a document — with an optional caption. Returns
// {"message":{...}} on success or {"error":"..."}. Network-backed; call off the
// main thread.
func WAEngineSendMedia(to *C.char, filePath *C.char, caption *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	m, err := e.SendMedia(context.Background(), C.GoString(to), C.GoString(filePath), C.GoString(caption))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

//export WAEngineSendVoice
//
// Uploads a local Opus-in-Ogg file and sends it as a voice note (PTT
// AudioMessage). `seconds` is the clip length; `waveformCSV` is a comma-
// separated list of up to 64 amplitude values (each 0–100) for the rendered
// waveform — pass "" to omit it. Returns {"message":{...}} on success or
// {"error":"..."}. Network-backed; call off the main thread.
func WAEngineSendVoice(to *C.char, filePath *C.char, seconds C.int, waveformCSV *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	waveform := parseWaveformCSV(C.GoString(waveformCSV))
	m, err := e.SendVoice(context.Background(), C.GoString(to), C.GoString(filePath), int(seconds), waveform)
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

// parseWaveformCSV turns a comma-separated list of amplitude values into the
// byte slice whatsmeow's AudioMessage.Waveform expects. Values are clamped to
// 0–255 and capped at 64 entries; a blank/garbled input yields a nil slice.
func parseWaveformCSV(csv string) []byte {
	csv = strings.TrimSpace(csv)
	if csv == "" {
		return nil
	}
	parts := strings.Split(csv, ",")
	out := make([]byte, 0, len(parts))
	for _, p := range parts {
		n, err := strconv.Atoi(strings.TrimSpace(p))
		if err != nil {
			continue
		}
		if n < 0 {
			n = 0
		}
		if n > 255 {
			n = 255
		}
		out = append(out, byte(n))
		if len(out) == 64 {
			break
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

//export WAEngineSendEvent
//
// Creates and sends a WhatsApp event message. `eventJSON` is the event payload
// in EventDetails JSON shape (name, description, start_ts, end_ts, join_link,
// latitude, longitude, location_name); name and start_ts are required. Returns
// {"message":{...}} with the sent event on success or {"error":"..."}.
// Network-backed; call off the main thread.
func WAEngineSendEvent(to *C.char, eventJSON *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	m, err := e.SendEvent(context.Background(), C.GoString(to), C.GoString(eventJSON))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

//export WAEngineSendEventResponse
//
// Sends an RSVP to an event message. `response` is "going", "maybe" or
// "not_going". Returns {"message":{...}} with the refreshed event (including the
// user's own response and the latest tally) on success, or {"error":"..."}.
// Network-backed; call off the main thread.
func WAEngineSendEventResponse(chatJID *C.char, eventID *C.char, response *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	m, err := e.SendEventResponse(context.Background(), C.GoString(chatJID), C.GoString(eventID), C.GoString(response))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

//export WAEngineAvatarURL
//
// Returns {"url":"https://…"} for a chat's profile photo, or {"url":""} when
// none is available. Network-backed; call off the main thread.
func WAEngineAvatarURL(chatJID *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"url":""}`)
	}
	return cstr(e.AvatarURL(C.GoString(chatJID)))
}

//export WAEngineDownloadMedia
//
// Downloads a downloadable message's media (image/sticker/audio/document/video)
// on demand, caches it to disk, and returns {"message":{...}} with media_path
// filled in, or {"error":"..."}. Network-backed; call off the main thread.
func WAEngineDownloadMedia(chatJID *C.char, id *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	m, err := e.DownloadMedia(C.GoString(chatJID), C.GoString(id))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]any{"message": m})
}

//export WAEngineMarkRead
func WAEngineMarkRead(chatJID *C.char) C.int {
	e := engine()
	if e == nil {
		return 1
	}
	if err := clearUnread(context.Background(), e.db, C.GoString(chatJID)); err != nil {
		return 1
	}
	return 0
}

//export WAEngineSetWallpaper
//
// Stores a chat's custom wallpaper from a local image file (PNG/JPEG). Returns
// {"path":"…"} pointing at the cached copy on disk, or {"error":"…"}.
func WAEngineSetWallpaper(chatJID *C.char, filePath *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"error":"engine not started"}`)
	}
	path, err := e.SetWallpaper(C.GoString(chatJID), C.GoString(filePath))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]string{"path": path})
}

//export WAEngineWallpaperPath
//
// Returns {"path":"…"} with the on-disk path of a chat's stored wallpaper (empty
// when none is set), or {"error":"…"}.
func WAEngineWallpaperPath(chatJID *C.char) *C.char {
	e := engine()
	if e == nil {
		return cstr(`{"path":""}`)
	}
	path, err := e.WallpaperPath(C.GoString(chatJID))
	if err != nil {
		return jsonResult(map[string]string{"error": err.Error()})
	}
	return jsonResult(map[string]string{"path": path})
}

//export WAEngineClearWallpaper
//
// Removes a chat's custom wallpaper. Returns 0 on success, non-zero on failure.
func WAEngineClearWallpaper(chatJID *C.char) C.int {
	e := engine()
	if e == nil {
		return 1
	}
	if err := e.ClearWallpaper(C.GoString(chatJID)); err != nil {
		return 1
	}
	return 0
}

//export WAEngineLogout
func WAEngineLogout() C.int {
	e := engine()
	if e == nil {
		return 1
	}
	if err := e.Logout(context.Background()); err != nil {
		return 1
	}
	return 0
}

//export WAEngineFree
//
// Frees a C string previously returned by this library.
func WAEngineFree(p *C.char) {
	C.free(unsafe.Pointer(p))
}

// main is required for a `package main` c-archive build but is never invoked
// when the archive is linked into a host application.
func main() {}
