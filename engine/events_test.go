package main

import (
	"testing"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"google.golang.org/protobuf/proto"
)

func eventMsg() *waE2E.Message {
	return &waE2E.Message{
		EventMessage: &waE2E.EventMessage{
			Name:           proto.String("Team Offsite"),
			Description:    proto.String("Annual planning"),
			JoinLink:       proto.String("https://call.whatsapp.com/video/abc"),
			StartTime:      proto.Int64(1_700_000_000),
			EndTime:        proto.Int64(1_700_003_600),
			IsCanceled:     proto.Bool(false),
			IsScheduleCall: proto.Bool(true),
			Location: &waE2E.LocationMessage{
				DegreesLatitude:  proto.Float64(-33.92),
				DegreesLongitude: proto.Float64(18.42),
				Name:             proto.String("Cape Town Office"),
			},
		},
	}
}

func TestExtractContentEvent(t *testing.T) {
	text, mediaType := extractContent(eventMsg())
	if mediaType != "event" {
		t.Fatalf("mediaType = %q, want event", mediaType)
	}
	if text != "Team Offsite" {
		t.Fatalf("text = %q, want event name", text)
	}
}

func TestEventDetails(t *testing.T) {
	d := eventDetails(eventMsg())
	if d == nil {
		t.Fatal("eventDetails returned nil for an event message")
	}
	if d.Name != "Team Offsite" || d.Description != "Annual planning" {
		t.Errorf("name/description not mapped: %+v", d)
	}
	if d.JoinLink != "https://call.whatsapp.com/video/abc" {
		t.Errorf("join link not mapped: %q", d.JoinLink)
	}
	// Seconds in the proto must become milliseconds in the engine.
	if d.StartTS != 1_700_000_000_000 || d.EndTS != 1_700_003_600_000 {
		t.Errorf("times not converted to ms: start=%d end=%d", d.StartTS, d.EndTS)
	}
	if !d.IsCall {
		t.Errorf("IsCall should reflect IsScheduleCall")
	}
	if d.LocationName != "Cape Town Office" || d.Latitude == 0 || d.Longitude == 0 {
		t.Errorf("location not mapped: %+v", d)
	}
}

func TestEventDetailsNilForNonEvent(t *testing.T) {
	if d := eventDetails(&waE2E.Message{Conversation: proto.String("hi")}); d != nil {
		t.Errorf("eventDetails should be nil for a text message, got %+v", d)
	}
}

func TestApplyEventEditCancellationPreservesFields(t *testing.T) {
	existing := &EventDetails{
		Name:         "Some event",
		StartTS:      1782406800000,
		LocationName: "Potchefstroom",
		IsCall:       false,
	}
	// A cancellation that only carries the name + canceled flag must not wipe the
	// start time or location we already know.
	edit := &EventDetails{Name: "Some event", IsCanceled: true}
	merged := applyEventEdit(existing, edit)
	if !merged.IsCanceled {
		t.Error("merged event should be canceled")
	}
	if merged.StartTS != 1782406800000 {
		t.Errorf("start time should be preserved, got %d", merged.StartTS)
	}
	if merged.LocationName != "Potchefstroom" {
		t.Errorf("location should be preserved, got %q", merged.LocationName)
	}
}

func TestApplyEventEditOverwritesChangedFields(t *testing.T) {
	existing := &EventDetails{Name: "Old name", StartTS: 1000, LocationName: "Old place"}
	edit := &EventDetails{Name: "New name", StartTS: 2000, LocationName: "New place"}
	merged := applyEventEdit(existing, edit)
	if merged.Name != "New name" || merged.StartTS != 2000 || merged.LocationName != "New place" {
		t.Errorf("edit fields should win: %+v", merged)
	}
}

func TestApplyEventEditNilHandling(t *testing.T) {
	edit := &EventDetails{Name: "x", IsCanceled: true}
	if applyEventEdit(nil, edit) != edit {
		t.Error("nil existing should return the edit unchanged")
	}
	existing := &EventDetails{Name: "y"}
	if applyEventEdit(existing, nil) != existing {
		t.Error("nil edit should return the existing event unchanged")
	}
}

func TestEventResponseStringEnumRoundTrip(t *testing.T) {
	for _, s := range []string{"going", "maybe", "not_going"} {
		if got := eventResponseString(eventResponseEnum(s)); got != s {
			t.Errorf("round-trip %q -> %q", s, got)
		}
	}
	if eventResponseEnum("garbage") != waE2E.EventResponseMessage_UNKNOWN {
		t.Errorf("unknown string should map to UNKNOWN enum")
	}
	if eventResponseString(waE2E.EventResponseMessage_UNKNOWN) != "" {
		t.Errorf("UNKNOWN enum should map to empty string")
	}
}
