// SPDX-License-Identifier: GPL-3.0-only

package main

import (
	"strings"
	"testing"
)

func TestListeningControl(t *testing.T) {
	v := &pocketVoice{updates: make(chan string, 2)}
	if v.accept("listening") || v.accept("stopped 1") {
		t.Fatal("disabled control accepted")
	}
	v.enabled = true
	for _, line := range []string{"", "turn-on 1", "listening 0123", "idle 0", "idle", "click 3", "stopped", "stopped 0", "stopped -1", "stopped 03", "unknown 1234 extra", "stopped 4294967296", "stopped 2\nvisible"} {
		if v.accept(line) {
			t.Fatal("unexpected command", line)
		}
	}
	if !v.accept("listening") || !v.accept("stopped 34") {
		t.Fatal("rejected feedback")
	}
	if listeningReply(<-v.updates, "34", false) != "" {
		t.Fatal("stale listening reply")
	}
	result := <-v.updates
	if listeningReply(result, "35", false) != "" || listeningReply(result, "34", true) != "" {
		t.Fatal("stale stop reply")
	}
	if !strings.Contains(listeningReply(result, "34", false), "stopped") || !strings.Contains(listeningReply("unknown 34", "34", false), "unknown") {
		t.Fatal("incorrect stop reply")
	}
}

func TestMacListeningTransitions(t *testing.T) {
	v := &pocketVoice{enabled: true, updates: make(chan string, 2)}
	first, second := v.nextTurn(), v.nextTurn()
	if first == second || !v.accept("listening "+first) || !v.accept("idle "+first) {
		t.Fatal("missing Mac transitions")
	}
	started, muted := <-v.updates, <-v.updates
	if msg, idle := turnFeedback(started, first, "8"); idle || !strings.Contains(msg, `"id":"8"`) || !strings.Contains(msg, "listening") {
		t.Fatal("wrong start confirmation")
	}
	if msg, idle := turnFeedback(muted, first, "8"); !idle || !strings.Contains(msg, `"id":"8"`) || !strings.Contains(msg, "idle") {
		t.Fatal("wrong mute confirmation")
	}
	for _, line := range []string{muted, started, "listening", "idle 0", "stopped " + second} {
		if reply, idle := turnFeedback(line, second, "8"); idle || reply != "" {
			t.Fatal("stale or unrelated transition")
		}
	}
}

func TestMicTurn(t *testing.T) {
	m := &micTurn{}
	if !m.active() || m.meter(7) != "" {
		t.Fatal("old browsers must keep working without meter messages")
	}
	for _, id := range []string{"0", "002", "-1", "", "1\n", "1 2", "4294967296"} {
		if m.start(id) {
			t.Fatal("accepted invalid mic id")
		}
	}
	if !m.start("7") || !m.active() || m.start("8") {
		t.Fatal("ambiguous unmute")
	}
	if m.meter(-1) != "" || m.meter(32769) != "" || m.meter(0) != "level 7 0" || m.meter(32768) != "level 7 32768" {
		t.Fatal("incorrect render level")
	}
	m.stop()
	if m.active() || m.meter(8) != "" {
		t.Fatal("late PCM accepted after stop")
	}
	if !m.start("9") || m.meter(1) != "level 9 1" {
		t.Fatal("could not resume with new mic id")
	}
}
