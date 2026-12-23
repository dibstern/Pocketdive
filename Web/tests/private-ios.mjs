// SPDX-License-Identifier: GPL-3.0-only
// Exercise the bundled viewer with a fake WKScriptMessageHandlerWithReply.
// The simulated native key stays outside the page, including across reloads.
// Playwright intercepts every HTTP and WebSocket request. No tailnet is used.
import assert from "node:assert/strict"
import { randomBytes } from "node:crypto"
import { readFileSync } from "node:fs"
import { setTimeout as wait } from "node:timers/promises"
import { chromium } from "playwright"

const origin = "https://mac.example.ts.net:9443"
const token = (bytes) => randomBytes(bytes).toString("base64url")
const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM_PATH,
  args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"],
})
async function until(test, description) {
  for (let i = 0; i < 150; i++) {
    if (test()) return
    await wait(40)
  }
  throw Error("Timeout waiting for " + description)
}

async function exercise(native) {
  const page = await browser.newPage({
    viewport: { width: 320, height: 568 },
    isMobile: true,
    hasTouch: true,
  })
  page.setDefaultTimeout(8000)
  const button = (name) => page.getByRole("button", { name, exact: true })
  const actions = []
  const errors = []
  const sessions = []
  const tickets = new Map()
  const current = () => sessions.at(-1)
  let approved = false
  let enrollment
  let resumes = 0
  page.on("pageerror", () => errors.push("page error"))
  await page.exposeFunction("unexpectedStorage", () => errors.push("unexpected IndexedDB access"))

  if (native) {
    await page.exposeFunction("bridge", (message) => {
      const { action, ticket } = message
      actions.push(action)
      const validShape =
        Object.keys(message).sort().join() === (action === "resume" ? "action,ticket" : "action")
      if (!validShape) errors.push("unexpected native bridge fields")
      switch (action) {
        case "begin":
          if (approved) return "resume"
          enrollment = ["auth", token(32), token(65), token(64)].join(" ")
          return enrollment
        case "approved":
          approved = true
          break
        case "resume": {
          // Opaque stand-in for the native signature. The browser can only
          // request it for the host's current one-use challenge.
          const issued = tickets.get(ticket)
          if (!approved || !issued || issued.signature || Date.now() >= issued.expires) {
            errors.push("unapproved, stale or repeated signature")
            return ""
          }
          issued.signature = token(64)
          return issued.signature
        }
        case "disconnect":
          break
        case "forget":
          approved = false
          break
        default:
          errors.push("unexpected native action")
      }
      return "ok"
    })
  }
  await page.addInitScript(
    ({ native, processor }) => {
      if (location.origin === "null") return
      IDBFactory.prototype.open = IDBFactory.prototype.deleteDatabase = () => {
        void window.unexpectedStorage()
        throw Error("The URL and native viewers must not touch browser pairing storage")
      }
      if (native) {
        window.webkit = { messageHandlers: { pocketdive: { postMessage: window.bridge } } }
        for (const name of ["generateKey", "importKey", "sign"]) {
          crypto.subtle[name] = () => {
            throw Error("Native viewer must not use a page-side signing key")
          }
        }
      }
      window.tracks = []
      const capture = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices)
      navigator.mediaDevices.getUserMedia = async (options) => {
        const stream = await capture(options)
        window.tracks.push(...stream.getTracks())
        return stream
      }
      // Worklet loads bypass Playwright's route interception in Chromium.
      const load = AudioWorklet.prototype.addModule
      AudioWorklet.prototype.addModule = async function (path) {
        if (path !== "/voice-worklet.js") throw Error("Unexpected worklet")
        const url = URL.createObjectURL(new Blob([processor], { type: "text/javascript" }))
        try {
          return await load.call(this, url)
        } finally {
          URL.revokeObjectURL(url)
        }
      }
    },
    { native, processor: readFileSync("dist-private/voice-worklet.js", "utf8") },
  )
  await page.route("**/*", (route) => {
    const request = route.request()
    const url = new URL(request.url())
    assert(url.origin === origin && !url.search && !url.hash)
    if (url.pathname === "/ticket") {
      assert(request.method() === "POST" && request.postData() === "resume" && approved)
      const ticket = token(32)
      tickets.set(ticket, { expires: Date.now() + 15000 })
      return route.fulfill({ body: ticket, contentType: "text/plain" })
    }
    assert.equal(request.method(), "GET")
    return route.fulfill({ path: "dist-private" + (url.pathname === "/" ? "/index.html" : url.pathname) })
  })
  const welcome = () =>
    current().socket.send(
      JSON.stringify({ type: "welcome", count: 1, voice: true, sync: true, camera: true, rejoin: true }),
    )
  await page.routeWebSocket("**/*", (socket) => {
    assert.equal(socket.url(), "wss://mac.example.ts.net:9443/session")
    const session = { socket, closed: false, bye: false, media: new Set() }
    sessions.push(session)
    socket.onClose(() => {
      session.closed = true
    })
    socket.onMessage((message) => {
      if (Buffer.isBuffer(message)) {
        if (message.length > 3) session.media.add(message[0])
      } else if (message.startsWith("auth ")) {
        assert(!approved && (!native || message === enrollment))
        socket.send(JSON.stringify({ type: "verify", code: "123456" }))
      } else if (message.startsWith("resume ")) {
        const [, nonce, proof] = message.split(" ")
        const ticket = tickets.get(nonce)
        assert(ticket && Date.now() < ticket.expires && approved)
        assert(/^[\w-]{86}$/.test(proof) && (!native || proof === ticket.signature))
        tickets.delete(nonce)
        resumes++
        welcome()
      } else if (message === "ping") socket.send("pong")
      else if (message === "bye") session.bye = true
    })
  })
  const visibility = (hidden) =>
    page.evaluate((value) => {
      Object.defineProperty(document, "hidden", { configurable: true, value })
      document.dispatchEvent(new Event("visibilitychange"))
    }, hidden)
  const detached = async () => {
    await until(() => current().closed, "socket close")
    assert(!current().bye && approved, "leaving must keep the pairing")
    assert(await page.evaluate(() => window.tracks.every((t) => t.readyState === "ended")))
  }
  const resumed = async (count) => {
    await button("Start listening").waitFor()
    assert.equal(resumes, count)
    assert.equal(await button("Unmute").getAttribute("aria-pressed"), "false")
    assert.equal(await button("Camera").getAttribute("aria-pressed"), "false")
    assert.equal(current().media.size, 0)
    assert.equal(await button("Connect with mic on").count(), 0)
    assert(
      await page.evaluate(
        async () =>
          !localStorage.length &&
          !sessionStorage.length &&
          !(await indexedDB.databases()).length &&
          window.tracks.every((track) => track.readyState === "ended"),
      ),
    )
  }
  await page.goto(origin + "/" + (native ? "" : "#tail=" + token(32)))
  await page.locator(".digits").waitFor()
  assert.equal(page.url(), origin + "/")
  assert.deepEqual(actions, native ? ["begin"] : [])
  assert(!approved)
  if (!native) approved = true
  welcome()
  await button("Connect with mic on").click()
  await button("Mute").waitFor()
  await button("Camera").click()
  await until(() => current().media.size === 2, "synthetic microphone and camera")
  if (native) assert.deepEqual(actions, ["begin", "approved"])
  await visibility(true)
  await detached()
  assert.equal(await page.evaluate(() => window.tracks.length), 2)
  await visibility(false)
  await resumed(1)
  if (native) {
    await page.evaluate(() => dispatchEvent(new PageTransitionEvent("pagehide")))
    await detached()
    await page.reload()
    await resumed(2)
    await page.evaluate(() => dispatchEvent(new Event("pocketdive-suspend")))
    await detached()
    await page.reload()
    await resumed(3)
    await button("Disconnect").click()
    await until(() => actions.includes("disconnect"), "native disconnect")
    await detached()
    await page.evaluate(() => dispatchEvent(new Event("online")))
    await wait(150)
    assert.equal(sessions.length, 4, "a disconnected viewer must not rejoin by itself")
    await page.reload()
    await resumed(4)
    await button("Help").click()
    await button("End pairing").click()
    await until(() => !approved && current().bye, "explicit pairing revocation")
    assert.equal(actions.at(-1), "forget")
    await page.reload()
    await page.locator(".digits").waitFor()
    welcome()
    await button("Stay muted").click()
    await button("Disconnect").waitFor()
    assert(approved)
  }
  current().socket.send("ended")
  await page.getByText("Session closed").waitFor()
  if (native) await until(() => !approved && actions.at(-1) === "forget", "remote pairing revocation")
  assert(!current().bye)
  assert.equal(tickets.size, 0)
  if (!native) {
    // Hide the tab between scanning and the Mac completing approval.
    approved = false
    await page.goto("about:blank")
    await page.goto(origin + "/#tail=" + token(32))
    await page.locator(".digits").waitFor()
    await visibility(true)
    approved = true
    welcome()
    await detached()
    assert.equal(await button("Connect with mic on").count(), 0)
    await visibility(false)
    await resumed(2)
    current().socket.send("ended")
    await page.getByText("Session closed").waitFor()
  }
  assert.deepEqual(errors, [])
  await page.close()
}

try {
  await exercise(true)
  await exercise(false)
  console.log("PASS simulated iOS bridge, URL viewer, media shutdown, reopening, disconnect and revocation")
} finally {
  await browser.close()
}
