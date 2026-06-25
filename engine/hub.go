package main

import "sync"

// Event is a single message delivered to the SwiftUI app through the C bridge's
// blocking WAEngineNextEvent call.
type Event struct {
	Type string `json:"type"`
	Data any    `json:"data,omitempty"`
}

// Hub is a single-consumer event queue. The Swift app runs one background
// thread that repeatedly calls WAEngineNextEvent, which drains Next(). The
// channel is buffered so events emitted before the consumer starts (e.g. the
// first QR code) are retained rather than dropped. It also keeps a sticky
// snapshot of the latest auth/QR state for the health query.
type Hub struct {
	ch chan Event

	mu        sync.RWMutex
	lastQR    string
	authState string // "", "connecting", "qr", "paired", "connected", "logged_out", "qr_timeout"
}

func NewHub() *Hub {
	return &Hub{ch: make(chan Event, 256)}
}

// Next blocks until the next event is available. Single-consumer only.
func (h *Hub) Next() Event {
	return <-h.ch
}

// Broadcast enqueues an event, dropping it if the buffer is full so the engine
// never blocks on a stalled consumer.
func (h *Hub) Broadcast(ev Event) {
	select {
	case h.ch <- ev:
	default:
	}
}

// setAuthState records sticky auth state and emits it.
func (h *Hub) setAuthState(state string) {
	h.mu.Lock()
	h.authState = state
	if state != "qr" {
		h.lastQR = ""
	}
	h.mu.Unlock()
	h.Broadcast(Event{Type: "auth", Data: map[string]any{"state": state}})
}

// setQR records the current QR payload and emits it.
func (h *Hub) setQR(code string) {
	h.mu.Lock()
	h.authState = "qr"
	h.lastQR = code
	h.mu.Unlock()
	h.Broadcast(Event{Type: "qr", Data: map[string]any{"code": code}})
}

func (h *Hub) AuthState() string {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.authState
}

func (h *Hub) LastQR() string {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.lastQR
}
