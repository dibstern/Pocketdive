// SPDX-License-Identifier: GPL-3.0-only

package main

import (
	"bytes"
	"image"
	"image/jpeg"
	"math"
	"strconv"
	"strings"
)

const (
	maxPicture      = 2 * 1024 * 1024
	regionUnits     = 10000
	minRegion       = 500
	maxDetailWidth  = 2560
	maxDetailPixels = 3500000
)

// A serial of zero selects an overview. A detail request uses the same
// approved display index and has no ability to address desktop coordinates.
type frameRequest struct {
	index, serial int
	x, y, w, h    int
}

func parseFrame(msg string, count int, detail bool) (frameRequest, bool) {
	if raw, ok := strings.CutPrefix(msg, "frame "); ok {
		index, err := strconv.Atoi(raw)
		return frameRequest{index: index}, err == nil && index >= 0 && index < count
	}
	raw, ok := strings.CutPrefix(msg, "detail ")
	if !ok || !detail {
		return frameRequest{}, false
	}
	parts := strings.Split(raw, " ")
	if len(parts) != 6 {
		return frameRequest{}, false
	}
	var r frameRequest
	for i, value := range []*int{&r.index, &r.serial, &r.x, &r.y, &r.w, &r.h} {
		n, err := strconv.ParseUint(parts[i], 10, 31)
		if err != nil {
			return frameRequest{}, false
		}
		*value = int(n)
	}
	return r, r.index < count && r.serial > 0 && r.w >= minRegion && r.h >= minRegion &&
		r.x <= regionUnits-r.w && r.y <= regionUnits-r.h
}

// Work in the selected display's own physical pixels. Round each boundary
// independently so a crop touching the right or bottom edge stays on screen.
// The phone scales up the result once it has all the pixels the Mac can see.
func (r frameRequest) geometry(width, height int) (image.Rectangle, image.Point) {
	screen := image.Rect(0, 0, width, height)
	if r.serial == 0 {
		w := min(width, 1280)
		return screen, image.Pt(w, max(1, height*w/width))
	}
	edge := func(n, length int) int { return (n*length + regionUnits/2) / regionUnits }
	area := image.Rect(edge(r.x, width), edge(r.y, height), edge(r.x+r.w, width), edge(r.y+r.h, height))
	w, h := float64(area.Dx()), float64(area.Dy())
	factor := min(1, maxDetailWidth/w, math.Sqrt(maxDetailPixels/(w*h)))
	return area, image.Pt(max(1, int(w*factor)), max(1, int(h*factor)))
}

// Synthetic ultrawide display used by the private loopback tests. Draw a
// repeating 5K label at a single source pixel per stroke so a crop can be
// distinguished from an enlarged overview without capturing a real display.
func syntheticDisplay(r frameRequest) []byte {
	area, size := r.geometry(5120, 2160)
	img := image.NewGray(image.Rectangle{Max: size})
	glyph := [...]uint16{0b11111010001, 0b10000010010, 0b10000010100, 0b11111011000, 0b00001010100, 0b00001010010, 0b11111010001}
	for j := 0; j < size.Y; j++ {
		y := area.Min.Y + j*area.Dy()/size.Y
		for i := 0; i < size.X; i++ {
			x := area.Min.X + i*area.Dx()/size.X
			v := byte(40 + x/64 + y/32)
			if y%64 < len(glyph) && x%64 < 11 && glyph[y%64]&(1<<(10-x%64)) != 0 {
				v = 255
			}
			img.Pix[j*img.Stride+i] = v
		}
	}
	var b bytes.Buffer
	_ = jpeg.Encode(&b, img, &jpeg.Options{Quality: 92})
	return b.Bytes()
}
