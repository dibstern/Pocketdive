// SPDX-License-Identifier: GPL-3.0-only
// Run against the production bundle. Playwright handles every request and
// WebSocket in-process. No live pairing secrets, tailnet or real devices.
import assert from "node:assert/strict"
import { randomBytes, webcrypto } from "node:crypto"
import { readFileSync, readdirSync } from "node:fs"
import { setTimeout as wait } from "node:timers/promises"
import { chromium } from "playwright"

// The shared bundle allows exactly the installed /app viewer's database.
// private-ios and private-home also guard against any access outside that mode.
let homeStorage = 0
for (const file of readdirSync("dist-private/assets").filter((path) => path.endsWith(".js"))) {
  const code = readFileSync("dist-private/assets/" + file, "utf8")
  assert(
    !/pocketdive\.ai|\/api\/pair|stun:|RTCPeerConnection|sessionStorage|localStorage/i.test(code),
    "Unexpected hosted pairing or storage code",
  )
  const other = code.replace(/indexedDB\.open\((["'`])pocketdive\1,\s*1\)/g, () => {
    homeStorage++
    return ""
  })
  assert(!/indexedDB/i.test(other), "Unexpected IndexedDB access")
}
assert.equal(homeStorage, 1)
for (const source of [
  "private.tsx",
  "privateSession.ts",
  "challenge.ts",
  "pocket.ts",
  "media.ts",
  "Live.tsx",
]) {
  assert(!/indexedDB/i.test(readFileSync("src/" + source, "utf8")), "Keep device storage in home.ts")
}
const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM_PATH,
  args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"],
})
const origin = "https://mac.example.ts.net:9443"
const endpoint = "wss://mac.example.ts.net:9443/session"
const invite = "a".repeat(43)
const algorithm = { name: "ECDSA", namedCurve: "P-256" }
const tickets = new Map()
let publicKey
const keys = new Set()
async function verify(action, challenge, signature) {
  assert(/^[A-Za-z0-9_-]{86}$/.test(signature))
  const proof = Buffer.from(signature, "base64url")
  const valid = (purpose, nonce) =>
    webcrypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      publicKey,
      proof,
      Buffer.from(["Pocketdive/1", origin, purpose, nonce].join("\n")),
    )
  assert(await valid(action, challenge))
  assert(!(await valid(action === "resume" ? "close" : "resume", challenge)))
  assert(!(await valid(action, randomBytes(32).toString("base64url"))))
  if (action !== "auth") {
    assert(tickets.get(challenge) === action, "Missing, wrong or reused ticket")
    tickets.delete(challenge)
  }
}
const until = async (test, what) => {
  for (let i = 0; i < 150; i++) {
    if (test()) return
    await wait(40)
  }
  throw Error("Timeout waiting for " + what)
}
try {
  const page = await browser.newPage({
    viewport: { width: 393, height: 852 },
    hasTouch: true,
    isMobile: true,
  })
  page.setDefaultTimeout(6000)
  const button = (name) => page.getByRole("button", { name, exact: true })
  const errors = []
  let revocations = 0
  let resumed = 0
  let resumeRequests = 0
  let ticketStatus = 200
  let delayResume = false
  const sockets = []
  const messages = []
  page.on("pageerror", (e) => errors.push(e.message))
  await page.route("**/*", async (route) => {
    const req = route.request()
    const url = new URL(req.url())
    if (url.origin !== origin || url.search || url.hash) {
      errors.push("unexpected network request")
      return route.abort()
    }
    if (url.pathname === "/ticket" || url.pathname === "/close") {
      assert.equal(req.method(), "POST")
      assert.equal(req.headers().origin, origin)
      assert.equal(req.headers()["content-type"], "text/plain")
      const body = req.postData()
      if (url.pathname === "/close") {
        const [challenge, proof] = body.split(" ")
        await verify("close", challenge, proof)
        revocations++
        return route.fulfill({ status: 204 })
      }
      assert(body === "resume" || body === "close")
      if (body === "resume") {
        resumeRequests++
        if (delayResume) await wait(300)
        if (ticketStatus !== 200) return route.fulfill({ status: ticketStatus })
      }
      const ticket = randomBytes(32).toString("base64url")
      tickets.set(ticket, body)
      return route.fulfill({ body: ticket, contentType: "text/plain" })
    }
    return route.fulfill({
      path: "dist-private" + (url.pathname === "/" ? "/index.html" : url.pathname),
      headers: {
        "Content-Security-Policy":
          "default-src 'self'; script-src 'self' blob:; style-src 'self' 'unsafe-inline'; img-src 'self' blob: data:; connect-src 'self' wss://mac.example.ts.net:9443",
      },
    })
  })
  // Chromium loads worklets outside Playwright's request interceptor. Run
  // the actual bundled processor from a local blob instead of using DNS.
  await page.addInitScript(
    (source) => {
      if (location.href === "about:blank") return
      const generateKey = crypto.subtle.generateKey.bind(crypto.subtle)
      crypto.subtle.generateKey = async (...args) => {
        const pair = await generateKey(...args)
        window.nonExtractable = pair.privateKey.extractable === false && pair.privateKey.type === "private"
        return pair
      }
      const load = AudioWorklet.prototype.addModule
      const capture = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices)
      navigator.mediaDevices.getUserMedia = async (settings) => {
        const stream = await capture(settings)
        if (settings.audio) window.lastMic = stream.getAudioTracks()[0]
        return stream
      }
      AudioWorklet.prototype.addModule = async function (path) {
        if (path !== "/voice-worklet.js") throw Error("Unexpected worklet")
        const url = URL.createObjectURL(new Blob([source], { type: "text/javascript" }))
        try {
          return await load.call(this, url)
        } finally {
          URL.revokeObjectURL(url)
        }
      }
    },
    readFileSync("dist-private/voice-worklet.js", "utf8"),
  )
  await page.routeWebSocket("**/*", (socket) => {
    assert.equal(socket.url(), endpoint)
    sockets.push(socket)
    socket.onMessage(async (data) => {
      if (typeof data === "string" && data.startsWith("auth ")) {
        const [, nonce, point, signature] = data.split(" ")
        assert(nonce === invite && !keys.has(point))
        const raw = Buffer.from(point, "base64url")
        assert(raw.length === 65 && raw[0] === 4)
        keys.add(point)
        publicKey = await webcrypto.subtle.importKey("raw", raw, algorithm, false, ["verify"])
        await verify("auth", nonce, signature)
        messages.push("auth")
        socket.send(JSON.stringify({ type: "verify", code: "123456" }))
      } else if (typeof data === "string" && data.startsWith("resume ")) {
        const [, ticket, signature] = data.split(" ")
        await verify("resume", ticket, signature)
        resumed++
        messages.push("resume")
      } else {
        messages.push(data)
        if (data === "ping") socket.send("pong")
      }
    })
  })
  const pair = async () => {
    await page.goto("about:blank")
    await page.goto(origin + "/#tail=" + invite)
    await page.locator(".digits").waitFor()
    assert.equal(page.url(), origin + "/")
    assert.equal(await page.locator(".digits").innerText(), "123 456")
    assert(await page.evaluate(() => window.nonExtractable))
  }
  const welcome = (voice = true, camera = true, sync = voice) =>
    sockets.at(-1).send(
      JSON.stringify({
        type: "welcome",
        count: 1,
        voice,
        camera,
        sync,
        micMeter: voice,
        rejoin: true,
      }),
    )
  await pair()
  assert.deepEqual(messages, ["auth"])
  await page.setViewportSize({ width: 320, height: 568 })
  assert(
    await page.locator(".digits").evaluate((el) => {
      const range = document.createRange()
      range.selectNodeContents(el)
      const text = range.getBoundingClientRect()
      const box = el.getBoundingClientRect()
      return text.height < 1.5 * parseFloat(getComputedStyle(el).lineHeight) && text.width < box.width
    }),
    "The six digits should fit on one line with room around them",
  )
  welcome()
  await button("Connect with mic on").click()
  await until(
    () => messages.some((d) => Buffer.isBuffer(d) && d[0] === 0 && d.length === 961),
    "synthetic PCM",
  )
  assert(messages.some((d) => typeof d === "string" && /^mic \d+$/.test(d)))
  assert(messages.includes("frame 0"))
  const jpeg = await page.evaluate(
    () => document.createElement("canvas").toDataURL("image/jpeg").split(",")[1],
  )
  sockets[0].send(Buffer.concat([Buffer.from([0, 1]), Buffer.from(jpeg, "base64")]))
  await page.waitForFunction(() => document.querySelector(".screenVideo img")?.naturalWidth > 0)
  await button("Expand screen").click()
  assert((await button("Close").isVisible()) && (await button("Mute").isVisible()))
  await button("Exit full screen").click()
  await button("Camera").click()
  await until(() => messages.some((d) => Buffer.isBuffer(d) && d[0] === 1 && d.length > 3), "camera packet")
  await sockets[0].close()
  await until(() => resumed === 1, "signed resume request")
  welcome()
  await button("Unmute").waitFor()
  await button("Start listening").waitFor()
  assert.equal(await button("Stop listening").count(), 0)
  assert.equal(await button("Camera").getAttribute("aria-pressed"), "false")
  assert.equal(await button("Connect with mic on").count(), 0)
  assert(!messages.slice(messages.indexOf("resume")).some(Buffer.isBuffer))
  const visibleAction = (name) =>
    button(name).evaluate((el) => {
      const box = el.getBoundingClientRect()
      return (
        box.height >= 44 &&
        box.width >= 44 &&
        box.left >= 0 &&
        box.right <= innerWidth &&
        box.bottom <= innerHeight &&
        el.contains(document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2))
      )
    })
  for (const viewport of [
    { width: 320, height: 568 },
    { width: 568, height: 320 },
  ]) {
    await page.setViewportSize(viewport)
    assert(await visibleAction("Start listening"))
    await button("Expand screen").click()
    assert(await visibleAction("Start listening"))
    await button("Exit full screen").click()
  }
  await page.setViewportSize({ width: 393, height: 852 })
  const skydive = (state, id) => sockets.at(-1).send(JSON.stringify({ type: "skydive", state, id }))
  const lastID = (prefix) =>
    messages.findLast((data) => typeof data === "string" && data.startsWith(prefix + " "))?.split(" ")[1]
  const turnBefore = lastID("mic")
  await button("Start listening").click()
  await until(() => lastID("mic") !== turnBefore, "Start listening opened a fresh microphone turn")
  const turn = lastID("mic")
  skydive("listening", turn)
  await page.getByText("Skydive is listening").waitFor()
  assert(await visibleAction("Stop listening"))
  skydive("idle", turnBefore)
  await button("Stop listening").click()
  await until(() => !!lastID("stop-listening"), "stop request")
  assert(await button("Stopping…").isDisabled())
  assert(await page.evaluate(() => window.lastMic.readyState === "ended"))
  const stop = lastID("stop-listening")
  skydive("unknown", stop)
  await button("Retry stop").click()
  await until(() => lastID("stop-listening") !== stop, "fresh stop request")
  assert.equal(lastID("mic"), turn, "Retry stop must never reopen the mic")
  skydive("stopped", lastID("stop-listening"))
  await button("Start listening").click()
  await until(() => lastID("mic") !== turn, "restart after confirmed stop")
  const current = lastID("mic")
  skydive("listening", current)
  await page.getByText("Skydive is listening").waitFor()
  skydive("idle", current)
  await button("Start listening").waitFor()
  assert(await page.evaluate(() => window.lastMic.readyState === "ended"))
  assert.equal(await button("Unmute").getAttribute("aria-pressed"), "false")
  await button("Unmute").click()
  await button("Mute").waitFor()
  sockets[1].send("voice-disabled")
  await page.getByRole("alert").waitFor()
  assert.equal((await button("Mute").count()) + (await button("Unmute").count()), 0)
  assert.equal((await button("Start listening").count()) + (await button("Stop listening").count()), 0)
  await button("Close").click()
  await until(() => revocations === 1 && messages.includes("bye"), "signed revocation")
  assert(
    await page.evaluate(
      async () => !localStorage.length && !sessionStorage.length && !(await indexedDB.databases()).length,
    ),
  )
  await page.reload()
  await page.getByText("Session closed").waitFor()
  assert.equal(sockets.length, 2)
  await pair()
  welcome(false, false)
  await button("Close").waitFor()
  assert.equal((await button("Unmute").count()) + (await button("Camera").count()), 0)
  delayResume = true
  await sockets.at(-1).close()
  await page.getByText("Reconnecting…").waitFor()
  await until(() => resumeRequests === 2, "pending ticket")
  await button("Close").click()
  await until(() => revocations === 2, "revocation during reconnect")
  delayResume = false
  await wait(800)
  assert.equal(sockets.length, 3)
  await page.reload()
  await page.getByText("Session closed").waitFor()
  await pair()
  welcome(true, true, false)
  await button("Stay muted").click()
  await button("Unmute").waitFor()
  assert.equal((await button("Start listening").count()) + (await button("Stop listening").count()), 0)
  // A page unloading may not wait on the mocked network. Exercise its
  // pagehide callback while Playwright can still inspect the request.
  await page.evaluate(() => dispatchEvent(new PageTransitionEvent("pagehide")))
  await page.getByText("Session closed").waitFor()
  await until(() => revocations === 3, "pagehide revocation")
  await page.addInitScript(() => {
    if (location.href === "about:blank") return
    navigator.mediaDevices.getUserMedia = async () => {
      throw new Error("Denied")
    }
  })
  await pair()
  welcome()
  await button("Connect with mic on").click()
  await page.getByRole("alert").waitFor()
  await button("Unmute").waitFor()
  assert(await page.locator(".screenVideo img").isVisible())
  sockets.at(-1).send("ended")
  await page.getByText("Session closed").waitFor()
  await pair()
  welcome(false, false)
  await button("Close").waitFor()
  ticketStatus = 410
  await sockets.at(-1).close()
  await page.getByText("Session closed").waitFor()
  assert.equal(revocations, 3, "The Mac already ended its session")
  assert.deepEqual(errors, [])
  console.log(
    "PASS private phone, signed enrollment and reconnect, synthetic media, voice revocation and close",
  )
} finally {
  await browser.close()
}
