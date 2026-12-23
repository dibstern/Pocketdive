// SPDX-License-Identifier: GPL-3.0-only
package main

import "context"

// Linux CI exercises synthetic sessions only. Fail immediately if a test
// accidentally reaches a real device path.
func capture() []byte                                             { panic("no device in tests") }
func captureDisplay(context.Context, uint32, frameRequest) []byte { panic("no display in tests") }
func cableAvailable() bool                                        { return false }
func play([]byte) bool                                            { panic("no audio in tests") }
func stopAudio()                                                  { panic("no audio in tests") }
func takeRenderPeak() int                                         { panic("no audio in tests") }
