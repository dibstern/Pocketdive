// SPDX-License-Identifier: GPL-3.0-only
import { device, enroll, resume, revoke } from "./challenge"
import { homePage, install, pairingKey, standalone } from "./home"
import { init, MediaSession, stopped } from "./media"
import { Pocket, type PocketChannel } from "./pocket"

// The Mac sends only text and display chunks. In the other direction distinguish
// microphone PCM (0) from camera chunks (1), including the camera stop packet.
function stream(socket: WebSocket, tag: 0 | 1): PocketChannel {
  return {
    label: tag ? "pictures" : "pocketdive",
    binaryType: "arraybuffer",
    get readyState() {
      return socket.readyState === WebSocket.OPEN ? "open" : "closed"
    },
    get bufferedAmount() {
      return socket.bufferedAmount
    },
    onopen: null,
    onclose: null,
    onerror: null,
    onmessage: null,
    send(data: string | ArrayBuffer | Uint8Array) {
      if (typeof data === "string") return socket.send(data)
      const packet = new Uint8Array(data.byteLength + 1)
      packet[0] = tag
      packet.set(data instanceof ArrayBuffer ? new Uint8Array(data) : data, 1)
      socket.send(packet)
    },
    close: () => socket.close(),
  }
}

export class PrivateSession extends MediaSession {
  private socket?: WebSocket
  private timer?: number
  private failures = 0
  private key?: CryptoKey
  private approved = false
  private attempt?: AbortController
  offerMic = false
  paused = false
  removingKey?: Promise<boolean>

  constructor() {
    super(true)
    this.cameraAllowed = false
  }
  get permissions() {
    return { voice: !!this.state.route, camera: this.cameraAllowed }
  }
  selectDisplay(label: string) {
    this.display = label
  }
  chooseMic(enabled: boolean) {
    this.offerMic = false
    this.patch({})
    // AudioContext and iOS microphone permission need a user gesture.
    if (enabled && this.state.route) void this.toggle("microphone")
  }
  private disableVoice() {
    this.offerMic = false
    if (this.state.busy === "microphone") ++this.mediaVersion
    stopped(this.state.microphone)
    this.pocket?.disableVoice()
    this.patch({
      route: "",
      microphone: undefined,
      listening: "off",
      busy: this.state.busy === "microphone" ? "" : this.state.busy,
      alert: "Voice was turned off on your Mac.",
    })
  }
  private receiver() {
    return new Pocket(
      (code) => {
        if (this.state.phase !== "connecting") return this.end("Unexpected pairing request.")
        this.patch({ phase: "check", code })
        clearTimeout(this.timer)
        this.timer = window.setTimeout(() => this.end("Pairing expired."), 61000)
      },
      ({ count, voice, camera, rejoin }) => {
        const initial = this.state.phase === "check"
        if ((!initial && this.state.phase !== "reconnecting") || !rejoin || (!this.key && !device))
          return this.end("Invalid session approval.")
        clearTimeout(this.timer)
        if (device) {
          // Save only after the host has verified the local six-digit answer.
          void device.postMessage({ action: "approved" }).catch(() => this.end("Couldn't save pairing."))
        }
        if (standalone && initial) {
          // iOS may still evict storage. A lost key requires fresh Mac approval.
          void navigator.storage?.persist?.().catch(() => {})
          void pairingKey(this.key!).catch(() => this.end("Couldn’t save the pairing on this iPhone."))
        }
        this.failures = 0
        this.approved = true
        // The phone may have gone into the background while the user was
        // entering the code on the Mac. Don't request even the first frame.
        if (document.hidden) return this.suspend()
        this.offerMic = initial && voice
        this.cameraAllowed = camera === true
        this.patch({
          phase: "live",
          code: "",
          route: voice ? "Voice ready" : "",
          screen: Array.from({ length: count }, (_, i) => ({ mid: String(i), label: "Screen " + (i + 1) })),
        })
        void this.keepAwake()
      },
      this.warn,
      this.remoteEnd,
      this.interrupted,
      (reason) => {
        this.pocket?.stopMic(true)
        stopped(this.state.microphone)
        this.patch({
          microphone: undefined,
          alert: reason || "Your microphone paused. Tap Unmute to resume.",
        })
      },
      this.listeningChanged,
    )
  }

  start() {
    const key = /^#tail=([A-Za-z0-9_-]{43})$/.exec(location.hash)?.[1]
    const invalidHome = homePage && (device || location.hash || location.search)
    history.replaceState(null, "", location.pathname)
    if (
      invalidHome ||
      (!homePage && !key && !device) ||
      (device && key) ||
      location.protocol !== "https:" ||
      !/^[a-z0-9-]+\.[a-z0-9-]+\.ts\.net$/.test(location.hostname) ||
      location.port !== "9443"
    )
      return this.end("Open the private link from your Mac.")
    if (homePage && !standalone) return this.patch({ phase: "waiting" })
    this.patch({ phase: "connecting" })
    window.addEventListener("online", this.visible)
    window.addEventListener("offline", this.interrupted)
    window.addEventListener("pagehide", this.exit)
    if (device) window.addEventListener("pocketdive-suspend", this.suspend)
    document.addEventListener("visibilitychange", this.visible)
    if (standalone) void this.restore()
    else void this.connect(key)
  }
  private async restore() {
    try {
      const key = await pairingKey()
      if (this.closed) return
      if (!key) return this.patch({ phase: "waiting" })
      if (
        !(key instanceof CryptoKey) ||
        key.type !== "private" ||
        key.extractable ||
        key.algorithm.name !== "ECDSA" ||
        (key.algorithm as EcKeyAlgorithm).namedCurve !== "P-256" ||
        !key.usages.includes("sign")
      ) {
        return this.replacePairing()
      }
      this.key = key
      this.approved = true
      this.patch({ phase: "reconnecting" })
      this.retry()
    } catch {
      this.end("Can’t open pairing storage. Check the website data settings on this iPhone.")
    }
  }
  private async replacePairing() {
    this.detach(false)
    this.approved = false
    this.key = undefined
    this.offerMic = false
    void this.activate?.release()
    try {
      await pairingKey(null)
      this.patch({ ...init(true), phase: "waiting", microphone: undefined, camera: undefined })
    } catch {
      this.end("Couldn’t clear your previous pairing. End the session on your Mac.")
    }
  }
  pair(code: string) {
    if (this.closed || !standalone || this.state.phase !== "waiting" || !/^\d{8}$/.test(code)) return
    this.patch({ phase: "connecting" })
    void this.connect(undefined, code)
  }
  private async connect(invitation?: string, code?: string) {
    if (this.closed) return
    const { signal } = (this.attempt = new AbortController())
    clearTimeout(this.timer)
    this.timer = window.setTimeout(this.interrupted, 15000)
    try {
      let auth: string | null
      if (code) {
        invitation = await install(code, signal)
        if (signal.aborted) return
      }
      if (device && !this.approved) {
        auth = await device.postMessage({ action: "begin" })
        if (signal.aborted) return
        if (auth === "resume") {
          this.approved = true
          this.patch({ phase: "reconnecting" })
          if (document.hidden) return this.suspend()
          auth = await resume(device, signal)
          if (signal.aborted) return
          if (!auth) return this.remoteEnd()
        } else if (!/^auth [\w-]{43} [\w-]{87} [\w-]{86}$/.test(auth)) {
          return this.end("Couldn't start pairing.")
        }
      } else if (invitation) {
        const enrollment = await enroll(invitation)
        if (signal.aborted) return
        this.key = enrollment.key
        auth = enrollment.auth
      } else {
        auth = await resume(device ?? this.key!, signal)
        if (signal.aborted) return
        if (!auth) return standalone ? this.replacePairing() : this.remoteEnd()
      }
      const socket = (this.socket = new WebSocket("wss://" + location.host + "/session"))
      socket.binaryType = "arraybuffer"
      const control = stream(socket, 0)
      const pictures = stream(socket, 1)
      this.pocket = this.receiver()
      this.pocket.bind(control)
      this.pocket.bind(pictures)
      socket.onopen = () => {
        socket.onopen = null
        socket.send(auth!)
        auth = ""
      }
      socket.onmessage = (event) => {
        if (event.data === "voice-disabled") return this.disableVoice()
        if (typeof event.data === "string") control.onmessage?.(event)
        else if (this.state.phase === "live") pictures.onmessage?.(event)
        else this.end("Unexpected screen data.")
      }
      socket.onerror = socket.onclose = this.interrupted
    } catch {
      if (signal.aborted) return
      if (code) return this.end("Couldn’t pair. Check Tailscale and get a fresh code on your Mac.")
      this.interrupted()
    }
  }
  private visible = () => {
    if (this.closed) return
    if (document.hidden && this.approved) return this.suspend()
    if (!document.hidden) {
      this.retry()
      this.pocket?.foreground()
    }
    void this.keepAwake()
  }
  private retry = () => {
    if (!this.closed && this.approved && !this.attempt && !document.hidden && navigator.onLine)
      void this.connect()
  }
  private detach(notify: boolean) {
    this.attempt?.abort()
    this.attempt = undefined
    ++this.mediaVersion
    clearTimeout(this.timer)
    stopped(this.state.microphone)
    stopped(this.state.camera)
    if (this.socket) {
      this.socket.onopen = this.socket.onmessage = this.socket.onerror = this.socket.onclose = null
      this.pocket?.close(notify)
      this.socket.close()
    }
    this.socket = this.pocket = undefined
  }
  private interrupted = () => {
    if (this.closed) return
    if (!this.approved) return this.end("Couldn’t connect. Check Tailscale on both devices.")
    this.detach(false)
    this.patch({ ...init(true), phase: "reconnecting", microphone: undefined, camera: undefined })
    this.timer = window.setTimeout(this.retry, 500 * 2 ** Math.min(this.failures++, 5))
  }
  private suspend = () => {
    if (this.closed) return
    this.offerMic = false
    this.detach(false)
    this.patch({ ...init(true), phase: "reconnecting", microphone: undefined, camera: undefined })
    void this.activate?.release()
  }
  // Closing the iOS viewer tears down media and the socket, while the Mac
  // keeps the approved public key. Browser approval lasts only for the tab.
  private exit = () => (device || (standalone && this.approved) ? this.suspend() : this.end())
  disconnect = () => {
    if ((device || standalone) && this.approved) this.finish("Disconnected.", false, true)
  }
  private remoteEnd = () => this.finish("Your Mac ended the session.", false)
  end = (message = "Sharing stopped.") => this.finish(message, true)
  private finish(message: string, notify: boolean, keepPairing = false) {
    if (this.closed) return
    this.paused = keepPairing
    const revokeKey = notify && this.approved && this.key
    if (standalone && !keepPairing && this.approved)
      this.removingKey = pairingKey(null).then(
        () => true,
        () => false,
      )
    this.key = undefined
    this.approved = false
    window.removeEventListener("pagehide", this.exit)
    window.removeEventListener("pocketdive-suspend", this.suspend)
    window.removeEventListener("online", this.visible)
    window.removeEventListener("offline", this.interrupted)
    document.removeEventListener("visibilitychange", this.visible)
    this.detach(notify)
    this.patch({ ...init(true), phase: "ended", message, microphone: undefined, camera: undefined })
    this.closed = true
    void this.activate?.release()
    // HTTPS fallback covers a lost socket. An offline phone can only drop
    // its own ability to reconnect. The Mac always controls local revocation.
    if (revokeKey) void revoke(revokeKey).catch(() => {})
    if (device) void device.postMessage({ action: keepPairing ? "disconnect" : "forget" }).catch(() => {})
  }
}
