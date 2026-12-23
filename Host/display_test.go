// SPDX-License-Identifier: GPL-3.0-only

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/jpeg"
	"strconv"
	"testing"
	"testing/synctest"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"
)

func TestDetailRequest(t *testing.T) {
	const good = "detail 0 2147483647 9500 9500 500 500"
	r, ok := parseFrame(good, 1, true)
	if !ok || r != (frameRequest{0, 2147483647, 9500, 9500, 500, 500}) {
		t.Fatal("valid edge region rejected")
	}
	if _, ok := parseFrame(good, 1, false); ok {
		t.Fatal("legacy mode accepted a detail request")
	}
	if _, ok := parseFrame("frame 0", 1, false); !ok {
		t.Fatal("legacy frame rejected")
	}
	for _, bad := range []string{
		"detail 1 1 0 0 500 500", "detail 0 0 0 0 500 500", "detail 0 2147483648 0 0 500 500",
		"detail 0 1 -1 0 500 500", "detail 0 1 0 +1 500 500", "detail 0 1 0 0 1.2 500",
		"detail 0 1 0 0 499 500", "detail 0 1 0 0 500 499", "detail 0 1 0 0 500 10001",
		"detail 0 1 9501 0 500 500", "detail 0 1 0 9501 500 500", "detail 0 1 0 0 2147483647 500",
		"detail 0 1 0 0 500", "detail 0 1 0 0 500 500 extra", "detail 0 1 0 0 500 500\nclick",
	} {
		if _, valid := parseFrame(bad, 1, true); valid {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestDetailGeometry(t *testing.T) {
	for _, screen := range []image.Point{{5120, 2160}, {1513, 987}, {2160, 3840}, {6016, 3384}, {7680, 4320}} {
		for _, value := range []string{"detail 0 1 0 0 10000 10000", "detail 0 1 9500 9500 500 500", "detail 0 1 4000 0 2000 10000"} {
			r, _ := parseFrame(value, 1, true)
			area, size := r.geometry(screen.X, screen.Y)
			if area.Empty() || !area.In(image.Rectangle{Max: screen}) || size.X > area.Dx() || size.Y > area.Dy() ||
				size.X <= 0 || size.Y <= 0 || size.X > maxDetailWidth || size.X*size.Y > maxDetailPixels {
				t.Fatalf("bad crop %v for %v, output %v", area, screen, size)
			}
			if r.y == 9500 && area.Max != screen {
				t.Fatal("cropped off last pixels")
			}
		}
	}
}

func TestDetailOverSocket(t *testing.T) {
	p := syntheticTail(t)
	c := p.approve(t, true)
	defer c.Close()
	var msg struct{ Detail bool }
	if json.Unmarshal([]byte(readText(t, c)), &msg) != nil || !msg.Detail {
		t.Fatal("private viewer lacks detail capability")
	}
	for _, test := range []struct {
		request, marker string
		size            image.Point
	}{
		{"frame 0", "", image.Pt(1280, 540)},
		{"detail 0 37 2500 2500 5000 5000", "detail 37", image.Pt(2560, 1080)},
		{"detail 0 38 9500 9500 500 500", "detail 38", image.Pt(256, 108)},
		{"frame 0", "", image.Pt(1280, 540)},
	} {
		writeText(t, c, test.request)
		if test.marker != "" && readText(t, c) != test.marker {
			t.Fatal("wrong region marker")
		}
		var data bytes.Buffer
		for {
			kind, b, err := c.ReadMessage()
			if err != nil || kind != websocket.BinaryMessage || len(b) < 3 || len(b) > pictureChunk+2 || b[0] != 0 || b[1] > 1 {
				t.Fatal("invalid or unexpected image packet", err)
			}
			data.Write(b[2:])
			if data.Len() > maxPicture {
				t.Fatal("image exceeds packet budget")
			}
			if b[1] == 1 {
				break
			}
		}
		img, err := jpeg.Decode(&data)
		if err != nil || img.Bounds().Size() != test.size {
			t.Fatal("unexpected screen dimensions", err)
		}
		if test.marker == "detail 37" {
			// The crop starts at (1280, 540). A one-pixel stem of the 5K
			// glyph at (1280, 577) is bright beside a dark pixel.
			bright, _, _, _ := img.At(0, 37).RGBA()
			dark, _, _, _ := img.At(1, 37).RGBA()
			if bright <= dark+24000 {
				t.Fatal("lost single-pixel detail")
			}
		}
	}
	writeText(t, c, "detail 0 39 9501 0 500 500")
	if readText(t, c) != "ended" {
		t.Fatal("invalid crop did not revoke connection")
	}
}

func TestDetailSharesFrameBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		packets := make(chan webrtc.DataChannelMessage, 10)
		replies := make(chan string, 10)
		frames := make(chan time.Time, 4)
		gate := make(chan struct{})
		out := pocketOutput{
			private:  true,
			text:     func(s string) error { replies <- s; return nil },
			buffered: func() uint64 { return 0 },
			picture: func(serial int, b []byte) error {
				if serial != 0 {
					replies <- "detail " + strconv.Itoa(serial)
				}
				select {
				case <-gate:
				case <-ctx.Done():
					return ctx.Err()
				}
				if b[1] == 1 {
					frames <- time.Now()
				}
				return nil
			},
		}
		go servePocket(ctx, cancel, true, false, []uint32{19}, out, packets, nil, "", &pocketVoice{}, nil)
		send := func(s string) { packets <- webrtc.DataChannelMessage{IsString: true, Data: []byte(s)} }
		<-replies // welcome
		send("detail 0 1 0 0 500 500")
		if <-replies != "detail 1" {
			t.Fatal("missing first marker")
		}
		// While capture is blocked on a slow phone, an overview can wait,
		// but another detail cannot form a queue or stall the microphone.
		send("frame 0")
		send("detail 0 2 0 0 500 500")
		send("mic 3")
		packets <- webrtc.DataChannelMessage{Data: make([]byte, 960)}
		send("ping")
		if <-replies != "level 3 0" || <-replies != "pong" {
			t.Fatal("control or audio stalled")
		}
		close(gate)
		first, second := <-frames, <-frames
		time.Sleep(time.Second / 2)
		if second.Sub(first) < time.Second/15 || len(frames) > 0 || len(replies) > 0 {
			t.Fatal("detail requests bypassed frame pacing")
		}
	})
}

func TestDetailImageLimitsAndCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	sent := 0
	out := pocketOutput{picture: func(serial int, packet []byte) error {
		sent++
		if serial != 73 || len(packet) != pictureChunk+2 || packet[1] != 0 {
			t.Fatal("unexpected first packet")
		}
		cancel()
		return nil
	}}
	r := frameRequest{serial: 73}
	payload := make([]byte, maxPicture+1)
	if out.sendPicture(ctx, r, payload) == nil || sent != 0 {
		t.Fatal("sent part of an oversized image")
	}
	if out.sendPicture(ctx, r, payload[:maxPicture]) != context.Canceled || sent != 1 {
		t.Fatal("continued sending after disconnect")
	}
}
