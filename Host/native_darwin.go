// SPDX-License-Identifier: GPL-3.0-only

package main

/*
#cgo CFLAGS: -mmacosx-version-min=14.0
#cgo LDFLAGS: -framework Foundation -framework ApplicationServices -framework ScreenCaptureKit -framework AudioToolbox -framework CoreAudio -framework ImageIO
#include <stdlib.h>
int prepareDisplay(unsigned int, int *, int *);
void *grab(int *, int, int, int, int, int, int, int, int);
int cableAvailableNative(void);
int audio(void*,int);
void silence(void);
int takeRenderPeak(void);
*/
import "C"
import (
	"context"
	"sync"
	"unsafe"
)

func cableAvailable() bool { return C.cableAvailableNative() != 0 }
func capture() []byte      { return captureDisplay(context.Background(), 0, frameRequest{}) }

// A connection may close during an asynchronous screenshot, just as a
// returning viewer starts a new capture. Serialize only the native display
// calls. Control traffic and microphone playback never take this lock.
var displayLock sync.Mutex

func captureDisplay(ctx context.Context, id uint32, request frameRequest) []byte {
	displayLock.Lock()
	defer displayLock.Unlock()
	var n, width, height C.int
	if ctx.Err() != nil || C.prepareDisplay(C.uint(id), &width, &height) == 0 || ctx.Err() != nil {
		return nil
	}
	area, size := request.geometry(int(width), int(height))
	p := C.grab(&n, C.int(request.serial), C.int(area.Min.X), C.int(area.Min.Y),
		C.int(area.Dx()), C.int(area.Dy()), C.int(size.X), C.int(size.Y), maxPicture)
	if p == nil {
		return nil
	}
	defer C.free(p)
	return C.GoBytes(p, n)
}
func play(b []byte) bool { return C.audio(unsafe.Pointer(&b[0]), C.int(len(b))) != 0 }
func stopAudio()         { C.silence() }

func takeRenderPeak() int { return int(C.takeRenderPeak()) }
