// SPDX-License-Identifier: GPL-3.0-only
// One scan from the menu app. Supports WebRTC data channels or a private socket.
// A frame is requested after the previous one decodes, bounding latency on
// slower networks. Camera images and audio never go to the pairing service.
export type ListeningState = "off" | "idle" | "starting" | "listening" | "stopping" | "stopped" | "unknown"
// A WebRTC data channel or one logical stream on the private WebSocket.
export interface PocketChannel {
  readonly label: string
  readonly readyState: string
  readonly bufferedAmount: number
  binaryType: BinaryType
  onmessage: ((event: MessageEvent) => void) | null
  onopen: ((event: Event) => void) | null
  onerror: ((event: RTCErrorEvent) => void) | null
  onclose: ((event: Event) => void) | null
  send(data: string): void
  send(data: ArrayBuffer): void
  send(data: Uint8Array<ArrayBuffer>): void
  close(): void
}

type Welcome = {
  count: number
  voice: boolean
  resume?: string
  rejoin?: boolean
  camera?: boolean
}
// Coordinates on the selected display, in ten-thousandths of its extent.
export type Region = { x: number; y: number; width: number; height: number }
export class Pocket {
  private sync = false
  private pendingStop = ""
  private statusTimer?: number
  private control?: PocketChannel
  private images?: PocketChannel
  private ready = false
  private live = false
  private selected = 0
  private view?: HTMLImageElement
  private url = ""
  supportsDetail = false
  private detail?: HTMLImageElement
  private detailURL = ""
  private region?: Region
  private serial = 0
  private marker?: number
  private pending?: { serial: number; region?: Region; decoding?: HTMLImageElement }
  private parts: ArrayBuffer[] = []
  private length = 0
  private heartbeat?: number
  private lastPong = 0
  private lastRequest = 0
  private lastFrame = 0
  private ctx?: AudioContext
  private mic?: AudioWorkletNode
  private micSource?: MediaStreamAudioSourceNode
  private micTimer?: number
  private remoteMeter = false
  private turn = ""
  private lastLevel = 0
  private peak = 0
  private cameraTimer?: number
  private source?: HTMLVideoElement
  private closed = false
  constructor(
    private verify: (code: string) => void,
    private welcome: (info: Welcome) => void,
    private warn: (text: string) => void,
    private end: () => void,
    private lost: () => void,
    private muted: (reason?: string) => void,
    private status: (state: ListeningState) => void,
  ) {}
  bind(channel: PocketChannel) {
    if (this.closed) return channel.close()
    if (channel.label === "pocketdive" && !this.control) {
      this.control = channel
      channel.onmessage = ({ data }) => {
        if (this.closed) return
        if (data === "pong") {
          this.lastPong = Date.now()
          return
        }
        if (data === "screen-error") {
          this.lastFrame = Date.now()
          const crop = this.pending?.region
          this.pending = this.marker = undefined
          if (crop) {
            // Retry the overview before treating a failed crop as loss of capture.
            this.focus()
            this.requestFrame()
            return
          }
          return this.warn("Allow screen sharing in Pocketdive on your Mac, then reconnect.")
        }
        if (this.supportsDetail && typeof data === "string" && data.startsWith("detail ")) {
          const serial = /^detail ([1-9][0-9]{0,9})$/.exec(data)?.[1]
          if (!serial || +serial > 2147483647 || this.marker !== undefined || this.length) return this.end()
          this.marker = +serial
          return
        }
        if (data === "muted") {
          if (this.mic) this.muted()
          return
        }
        if (typeof data === "string" && data.startsWith("level ")) {
          const match = /^level ([1-9][0-9]{0,9}) ([0-9]{1,5})$/.exec(data)
          if (this.mic && match && match[1] === this.turn && +match[2] <= 32768) {
            this.lastLevel = performance.now()
            this.peak = +match[2]
          }
          return
        }
        if (data === "ended" || data === "audio-error") return this.end()
        try {
          const msg = JSON.parse(data)
          if (
            !this.live &&
            msg.type === "verify" &&
            typeof msg.code === "string" &&
            /^[0-9]{6}$/.test(msg.code)
          ) {
            this.verify(msg.code)
            return
          }
          if (this.live && this.sync && msg.type === "skydive") {
            if (msg.state === "idle" && this.mic && this.turn && msg.id === this.turn) {
              // Skydive was muted on the Mac. It already stopped playback for
              // this turn. Never let a delayed idle notice mute a later turn.
              this.stopMic(false, false)
              this.status("stopped")
            } else if (
              msg.state === "listening" &&
              this.mic &&
              !this.pendingStop &&
              (msg.id === this.turn || msg.id === "" || msg.id === undefined)
            ) {
              clearTimeout(this.statusTimer)
              this.status("listening")
            } else if (
              !this.mic &&
              this.pendingStop &&
              msg.id === this.pendingStop &&
              (msg.state === "stopped" || msg.state === "unknown")
            ) {
              this.pendingStop = ""
              clearTimeout(this.statusTimer)
              this.status(msg.state)
            }
            return
          }
          if (
            !this.live &&
            msg.type === "welcome" &&
            Number.isInteger(msg.count) &&
            msg.count > 0 &&
            msg.count <= 16
          ) {
            this.live = true
            this.supportsDetail = msg.detail === true
            this.lastPong = Date.now()
            this.heartbeat = window.setInterval(() => {
              if (Date.now() - this.lastPong > 15000) return this.lost()
              this.send("ping")
              // A dropped image load event must not freeze an otherwise healthy view.
              if (!document.hidden && this.view) {
                if (Date.now() - this.lastFrame > 20000) return this.lost()
                if (Date.now() - this.lastRequest > 5500) this.requestFrame()
              }
            }, 4000)
            this.remoteMeter = msg.voice === true && msg.micMeter === true
            this.sync = msg.voice === true && msg.sync === true
            this.status(this.sync ? "idle" : "off")
            this.welcome({
              count: msg.count,
              voice: msg.voice === true,
              camera: msg.camera === true,
              resume: msg.resume,
              rejoin: msg.rejoin === true,
            })
            this.send("ping")
          }
        } catch {
          this.end()
        }
      }
    } else if (channel.label === "pictures" && !this.images) {
      this.images = channel
      channel.binaryType = "arraybuffer"
      channel.onmessage = ({ data }) => this.image(data)
    } else return channel.close()
    channel.onclose = channel.onerror = () => {
      if (!this.closed) this.lost()
    }
    channel.onopen = () => this.hello()
    this.hello()
  }
  connected() {
    this.ready = true
    this.hello()
  }
  private hello() {
    if (this.closed) return
    if (this.ready && this.control?.readyState === "open" && this.images?.readyState === "open") {
      this.ready = false
      this.send("ready")
    }
  }
  private send(msg: string) {
    if (this.control?.readyState === "open") {
      try {
        this.control.send(msg)
      } catch {
        if (!this.closed) this.lost()
      }
    }
  }
  foreground() {
    if (this.closed || !this.live) return
    if (Date.now() - this.lastPong > 15000) return this.lost()
    this.send("ping")
    this.lastFrame = Date.now()
    this.requestFrame()
  }
  private requestFrame() {
    if (!this.view || this.closed || !this.live || document.hidden || this.pending) return
    this.lastRequest = Date.now()
    if (this.detail) {
      // Each response consumes exactly one request, including stale crops.
      const region = this.region
      if (region) this.serial = (this.serial % 2147483647) + 1
      this.pending = { serial: region ? this.serial : 0, region }
      if (region) {
        const { x, y, width, height } = region
        this.send(["detail", this.selected, this.serial, x, y, width, height].join(" "))
        return
      }
    }
    this.send("frame " + this.selected)
  }
  focus(region?: Region) {
    const detail = this.detail
    if (!detail || this.region === region) return
    this.region = region
    detail.hidden = true
    detail.onload = detail.onerror = null
    detail.removeAttribute("src")
    URL.revokeObjectURL(this.detailURL)
    this.detailURL = ""
    // A decode can be abandoned immediately. Drain outstanding network
    // chunks before requesting the next region on the same connection.
    if (this.pending?.decoding === detail) this.pending = undefined
    this.requestFrame()
  }
  attach = (index: number, element: HTMLImageElement | null, detail?: HTMLImageElement | null) => {
    this.view = undefined
    this.focus()
    this.detail = this.supportsDetail && element && detail ? detail : undefined
    this.pending = undefined
    this.view = element || undefined
    this.selected = index
    if (element) {
      this.lastFrame = Date.now()
      this.requestFrame()
    }
  }
  private image(data: ArrayBuffer) {
    if (!(data instanceof ArrayBuffer) || data.byteLength < 3 || data.byteLength > 12290) return this.end()
    const msg = new Uint8Array(data)
    if (msg[0] !== this.selected || !this.view) {
      if (msg[1] === 1) this.marker = undefined
      this.parts = []
      this.length = 0
      return
    }
    this.length += data.byteLength - 2
    if (this.length > 2097152) return this.end()
    this.parts.push(data.slice(2))
    if (msg[1] !== 1) return
    const parts = this.parts
    this.parts = []
    this.length = 0
    const marker = this.marker
    this.marker = undefined
    const pending = this.pending
    if (pending?.decoding || (this.detail && !pending) || (marker ?? 0) !== (pending?.serial ?? 0)) return
    this.lastFrame = Date.now()
    const crop = pending?.region
    if (crop && crop !== this.region) {
      this.pending = undefined
      return this.requestFrame()
    }
    const target = crop ? this.detail! : this.view
    const next = URL.createObjectURL(new Blob(parts, { type: "image/jpeg" }))
    URL.revokeObjectURL(crop ? this.detailURL : this.url)
    if (crop) this.detailURL = next
    else this.url = next
    if (pending) pending.decoding = target
    target.onload = target.onerror = (event) => {
      if (this.closed || this.pending !== pending) return
      if (crop) {
        if (this.region !== crop || next !== this.detailURL) return
        target.hidden = typeof event === "string" || event.type !== "load"
      } else if (target !== this.view || next !== this.url) return
      this.pending = undefined
      this.requestFrame()
    }
    target.src = next
  }

  // The menu sends only the peak of the PCM submitted by Core Audio for this
  // turn. On an older Mac measure the frames we actually send. Never run a
  // second microphone graph just to animate the phone.
  meter = () => {
    if (!this.mic || performance.now() - this.lastLevel > 450) return 0
    return Math.min(100, (this.peak * 100) / 6400)
  }

  // Call synchronously in the Unmute gesture, before awaiting iOS permissions.
  prepareMic() {
    const ctx = (this.ctx = new AudioContext())
    return Promise.all([ctx.resume(), ctx.audioWorklet.addModule("/voice-worklet.js")])
  }
  startMic(track: MediaStreamTrack) {
    const ctx = this.ctx
    if (!ctx || ctx.state !== "running") throw Error("Microphone inactive")
    const node = (this.mic = new AudioWorkletNode(ctx, "pocketdive-voice", {
      channelCount: 1,
      channelCountMode: "explicit",
    }))
    this.peak = 0
    this.lastLevel = performance.now()
    this.turn = this.remoteMeter ? String(crypto.getRandomValues(new Uint32Array(1))[0] || 1) : ""
    if (this.turn) this.send("mic " + this.turn)
    const current = () => !this.closed && this.mic === node && !document.hidden
    let lastSent = this.lastLevel
    node.port.onmessage = ({ data }) => {
      const ch = this.control
      if (!current() || ch?.readyState !== "open" || track.muted || track.readyState !== "live") return
      if (ch.bufferedAmount >= 10000) return
      try {
        ch.send(data)
      } catch {
        this.muted()
        return
      }
      lastSent = performance.now()
      if (!this.remoteMeter) {
        let peak = 0
        for (const sample of new Int16Array(data)) peak = Math.max(peak, Math.abs(sample))
        this.peak = peak
        this.lastLevel = lastSent
      }
    }
    node.onprocessorerror = () => {
      if (current()) this.muted()
    }
    this.micSource = ctx.createMediaStreamSource(new MediaStream([track]))
    this.micSource.connect(node).connect(ctx.destination)
    // Resume only the same user-approved graph during a transient iOS
    // interruption. Never request another track or reopen after mute/hide.
    let resuming = false
    this.micTimer = window.setInterval(() => {
      if (!current()) return
      const now = performance.now()
      if (now - lastSent > 1800) return this.muted()
      if (this.remoteMeter && now - this.lastLevel > 2600)
        return this.muted("Audio stopped reaching your Mac. Tap Unmute to try again.")
      if (ctx.state !== "running" && ctx.state !== "closed" && !resuming) {
        resuming = true
        void ctx
          .resume()
          .catch(() => {})
          .finally(() => {
            resuming = false
          })
      }
    }, 200)
    if (this.sync) {
      this.pendingStop = ""
      this.awaitStatus("starting")
    }
  }
  private awaitStatus(state: "starting" | "stopping") {
    clearTimeout(this.statusTimer)
    this.status(state)
    this.statusTimer = window.setTimeout(() => {
      if (!this.closed) this.status("unknown")
    }, 6500)
  }
  disableVoice() {
    this.sync = false
    this.pendingStop = ""
    clearTimeout(this.statusTimer)
    this.stopMic(false, false)
  }
  stopMic(verify = false, notify = true) {
    // A background tab may be muted already. Keep the pending stop timeout.
    if (this.closed || verify || this.mic) clearTimeout(this.statusTimer)
    clearInterval(this.micTimer)
    this.turn = ""
    this.peak = 0
    this.micSource?.disconnect()
    this.micSource = undefined
    const wasLive = !!this.mic
    if (this.mic) {
      this.mic.port.onmessage = null
      this.mic.port.close()
      this.mic.onprocessorerror = null
      this.mic.disconnect()
      this.mic = undefined
    }
    void this.ctx?.close()
    this.ctx = undefined
    if (verify && this.sync && !this.closed) {
      // Match the reply to this stop, including retries after the mic is off.
      const id = crypto.getRandomValues(new Uint32Array(1))[0] || 1
      this.pendingStop = String(id)
      this.awaitStatus("stopping")
      this.send("stop-listening " + this.pendingStop)
    } else if (wasLive && notify) {
      this.send("mute")
    }
  }
  async startCamera(track: MediaStreamTrack) {
    const video = (this.source = document.createElement("video"))
    video.muted = true
    video.playsInline = true
    video.srcObject = new MediaStream([track])
    await video.play()
    if (this.source !== video) return
    const canvas = document.createElement("canvas")
    const draw = canvas.getContext("2d")!
    let busy = false
    this.cameraTimer = window.setInterval(() => {
      const channel = this.images
      if (busy || !video.videoWidth || channel?.readyState !== "open" || channel.bufferedAmount > 32768)
        return
      // Under upload pressure skip photos first. Avoid interleaving a
      // large JPEG burst with the 20 ms audio packets on the same uplink.
      if (this.mic && (channel.bufferedAmount || (this.control?.bufferedAmount ?? 0) > 1920)) return
      const scale = Math.min(1, (this.mic ? 640 : 840) / Math.max(video.videoWidth, video.videoHeight))
      canvas.width = Math.round(video.videoWidth * scale)
      canvas.height = Math.round(video.videoHeight * scale)
      draw.drawImage(video, 0, 0, canvas.width, canvas.height)
      busy = true
      canvas.toBlob(
        async (blob) => {
          try {
            if (!blob || blob.size > 360 * 1024) return
            const data = new Uint8Array(await blob.arrayBuffer())
            if (this.source !== video || channel.readyState !== "open") return
            if (this.mic && (this.control?.bufferedAmount ?? 0) > 1920) return
            for (let offset = 0; offset < data.length; offset += 12288) {
              const chunk = data.subarray(offset, offset + 12288)
              const packet = new Uint8Array(chunk.length + 1)
              packet[0] = Number(offset + chunk.length === data.length)
              packet.set(chunk, 1)
              channel.send(packet)
            }
          } finally {
            busy = false
          }
        },
        "image/jpeg",
        0.69,
      )
    }, 115)
  }
  stopCamera() {
    clearInterval(this.cameraTimer)
    if (this.source) {
      this.source.pause()
      this.source.srcObject = null
      this.source = undefined
      if (this.images?.readyState === "open") this.images.send(new Uint8Array([2, 0]))
    }
  }
  close(notify = true) {
    this.closed = true
    clearInterval(this.heartbeat)
    this.stopMic()
    this.stopCamera()
    this.attach(this.selected, null)
    this.parts = []
    if (this.images) this.images.onmessage = null
    URL.revokeObjectURL(this.url)
    // Closing the picture channel first can look like a network loss to the
    // Mac and start a recovery instead of ending the session. Session owns
    // the peer and closes both channels after the control message drains.
    if (notify) this.send("bye")
  }
}
