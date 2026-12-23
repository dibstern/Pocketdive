// SPDX-License-Identifier: GPL-3.0-only
import type { Pocket, ListeningState } from "./pocket"
import type { VoiceStatus } from "./voice"

type Phase = "starting" | "waiting" | "reconnecting" | "connecting" | "check" | "live" | "ended"
export type Screen = { mid: string; label: string; track?: MediaStreamTrack }
export type State = {
  phase: Phase
  phone: boolean
  code: string
  qr: string
  expires: number
  message: string
  alert: string
  screen: Screen[]
  camera?: MediaStreamTrack
  microphone?: MediaStreamTrack
  busy: string
  route: string
  listening: ListeningState
  voice: VoiceStatus
}
export const init = (phone: boolean): State => ({
  phase: "starting",
  phone,
  code: "",
  qr: "",
  expires: 0,
  message: "",
  alert: "",
  screen: [],
  busy: "",
  voice: "off",
  listening: "off",
  route: "",
})
export const stopped = (track?: MediaStreamTrack) => track?.stop()

// Shared local media controls. Session setup and transport lifetime are
// deliberately separate so the private client never loads the public site.
export class MediaSession {
  protected mediaVersion = 0
  protected closed = false
  protected activate?: WakeLockSentinel
  protected senders: { camera?: RTCRtpSender; microphone?: RTCRtpSender } = {}
  protected cameraAllowed = true
  private camFacing = "environment"
  private listeners = new Set<() => void>()
  display = ""
  state: State
  pocket?: Pocket
  constructor(readonly phone: boolean) {
    this.state = init(phone)
  }
  protected announce() {}
  subscribe = (cb: () => void) => {
    this.listeners.add(cb)
    return () => this.listeners.delete(cb)
  }
  get = () => this.state
  protected keepAwake = async () => {
    if (document.hidden && this.phone) {
      ++this.mediaVersion
      this.pocket?.stopMic(!!this.state.microphone)
      this.pocket?.stopCamera()
      // iOS may suspend background tabs. Stop local capture before suspension.
      for (const kind of ["microphone", "camera"] as const) {
        stopped(this.state[kind])
        void this.senders[kind]?.replaceTrack(null).catch(() => {})
      }
      this.patch({ microphone: undefined, camera: undefined, busy: "" })
      this.announce()
    }
    if (
      !document.hidden &&
      (this.state.phase === "live" || this.state.phase === "reconnecting") &&
      (!this.activate || this.activate.released)
    ) {
      try {
        const lock = await navigator.wakeLock?.request("screen")
        if (this.closed) void lock?.release()
        else this.activate = lock
      } catch {
        /* Low power mode can disable wake locks. */
      }
    }
  }
  protected patch(p: Partial<State>) {
    if (this.closed) return
    this.state = { ...this.state, ...p }
    this.listeners.forEach((cb) => cb())
  }
  warn = (alert: string) => this.patch({ alert })
  protected listeningChanged = (listening: ListeningState) => {
    if (listening === "stopped" && this.state.microphone) {
      stopped(this.state.microphone)
      this.patch({ microphone: undefined, listening })
    } else this.patch({ listening })
  }
  stopListening = () => {
    if (
      this.closed ||
      !this.pocket ||
      this.state.phase !== "live" ||
      this.state.listening === "off" ||
      this.state.listening === "idle" ||
      this.state.listening === "stopping"
    )
      return
    // The browser mic is cut immediately, including when a camera request
    // is pending. This never starts a track and never ends the screen session.
    stopped(this.state.microphone)
    this.patch({ microphone: undefined, alert: "" })
    this.pocket.stopMic(true)
  }
  toggle = async (kind: "camera" | "microphone", flip = false) => {
    if (document.hidden || (kind === "camera" && !this.cameraAllowed)) return
    if (kind === "microphone" && this.state.listening === "stopping") return
    if (kind === "microphone" && this.state.microphone && this.pocket) {
      if (this.state.listening !== "off") return this.stopListening()
      // Even during a pending camera request, local mute is immediate.
      stopped(this.state.microphone)
      this.pocket.stopMic()
      this.patch({ microphone: undefined })
      return
    }
    if (!this.phone || this.state.busy || this.state.phase !== "live") return
    const version = this.mediaVersion
    const sender = this.senders[kind]
    const direct = this.pocket
    if (direct && kind === "microphone" && !this.state.route) {
      this.warn("Finish voice setup in the Pocketdive menu on your Mac, then scan again.")
      return
    }
    const stopNative = () => (kind === "camera" ? direct?.stopCamera() : direct?.stopMic())
    const prev = this.state[kind]
    this.patch({ busy: kind, alert: "" })
    let track: MediaStreamTrack | undefined
    try {
      if (prev) {
        prev.stop()
        stopNative()
        await sender?.replaceTrack(null)
        if (version !== this.mediaVersion) return
        this.patch({ [kind]: undefined })
        this.announce()
        if (!flip) return
        this.camFacing = this.camFacing === "environment" ? "user" : "environment"
      }
      if (direct && kind === "microphone") await direct.prepareMic()
      if (this.closed || version !== this.mediaVersion) return
      const stream = await navigator.mediaDevices.getUserMedia(
        kind === "camera"
          ? {
              video: {
                facingMode: { ideal: this.camFacing },
                width: { ideal: 1280 },
                height: { ideal: 720 },
                frameRate: { ideal: 24 },
              },
            }
          : { audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } },
      )
      track = stream.getTracks()[0]
      if (this.closed || version !== this.mediaVersion) {
        track.stop()
        return
      }
      if (direct) {
        if (kind === "camera") await direct.startCamera(track)
        else direct.startMic(track)
      } else await sender!.replaceTrack(track)
      if (this.closed || version !== this.mediaVersion) {
        track.stop()
        return
      }
      track.onended = () => {
        if (this.state[kind] === track) {
          if (kind === "microphone" && direct) direct.stopMic(true)
          else stopNative()
          this.patch({ [kind]: undefined })
          this.announce()
        }
      }
      this.patch({ [kind]: track })
      this.announce()
    } catch {
      stopped(track)
      if (version !== this.mediaVersion) return
      stopNative()
      this.warn("Couldn’t start the " + kind + ". Check browser permissions, then try again.")
    } finally {
      if (version === this.mediaVersion) this.patch({ busy: "" })
    }
  }
}
