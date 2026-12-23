// SPDX-License-Identifier: GPL-3.0-only
// Simulate Safari and installed launch modes against the production bundle.
// All HTTP and WebSocket traffic is intercepted. No real device or tailnet.
import assert from "node:assert/strict"
import { randomBytes, webcrypto } from "node:crypto"
import { readFileSync } from "node:fs"
import { setTimeout as wait } from "node:timers/promises"
import { chromium, webkit } from "playwright"

const origin = "https://mac.example.ts.net:9443"
const app = origin + "/app"
const manifest = JSON.parse(readFileSync("dist-private/manifest.webmanifest", "utf8"))
assert.equal(manifest.start_url, "/app")
assert.equal(manifest.id, "/app")
assert.equal(manifest.display, "standalone")
assert(!readFileSync("dist-private/index.html", "utf8").includes("manifest.webmanifest"))
const code = "00123456"
const nonce = () => randomBytes(32).toString("base64url")
const browser = process.argv.includes("--webkit")
  ? await webkit.launch()
  : await chromium.launch({ executablePath: process.env.CHROMIUM_PATH })
const context = await browser.newContext({
  viewport: { width: 320, height: 568 },
  isMobile: true,
  hasTouch: true,
})
context.setDefaultTimeout(6000)
const tickets = new Map()
const sockets = []
const errors = []
let invitation
let publicKey
let installs = 0
let resumes = 0
let expired = false
let rejected = 0
const current = () => sockets.at(-1)
const welcome = () =>
  current().socket.send(
    JSON.stringify({ type: "welcome", count: 1, voice: true, sync: true, camera: true, rejoin: true }),
  )

async function proof(action, challenge, signature) {
  if (action !== "auth") {
    assert(tickets.get(challenge) === action, "Unknown or reused challenge")
    tickets.delete(challenge)
  }
  assert(
    await webcrypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      publicKey,
      Buffer.from(signature, "base64url"),
      Buffer.from(["Pocketdive/1", origin, action, challenge].join("\n")),
    ),
  )
}
async function until(test, description) {
  for (let i = 0; i < 120; i++) {
    if (await test()) return
    await wait(40)
  }
  throw Error("Timeout waiting for " + description)
}

// Read only the key's properties. Never extract a credential into the test.
const hasKey = (page) =>
  page.evaluate(async () => {
    if (localStorage.length || sessionStorage.length) throw Error("Unexpected browser token")
    const databases = await indexedDB.databases()
    if (!databases.length) return false
    if (databases.length !== 1 || databases[0].name !== "pocketdive") throw Error("Unexpected database")
    const read = (req) =>
      new Promise((resolve, reject) => {
        req.onsuccess = () => resolve(req.result)
        req.onerror = () => reject(req.error)
      })
    const db = await read(indexedDB.open("pocketdive"))
    try {
      const store = db.transaction("keys").objectStore("keys")
      const [names, key] = await Promise.all([read(store.getAllKeys()), read(store.get("pairing"))])
      if (!names.length) return false
      if (
        names.length !== 1 ||
        !(key instanceof CryptoKey) ||
        key.extractable ||
        key.type !== "private" ||
        key.algorithm.name !== "ECDSA" ||
        key.algorithm.namedCurve !== "P-256" ||
        key.usages.join() !== "sign"
      )
        throw Error("Expected only one non-extractable signing key")
      return true
    } finally {
      db.close()
    }
  })

try {
  context.on("weberror", () => errors.push("page error"))
  await context.route("**/*", async (route) => {
    const req = route.request()
    const url = new URL(req.url())
    assert(url.origin === origin && !url.search && !url.hash)
    if (req.method() === "GET") {
      return route.fulfill({ path: "dist-private" + (url.pathname === "/app" ? "/home.html" : url.pathname) })
    }
    assert.equal(req.method(), "POST")
    assert.equal(req.headers().origin, origin)
    assert.match(req.headers()["content-type"], /^text\/plain/i)
    const body = req.postData()
    if (url.pathname === "/install") {
      assert(body === code, "Send exactly eight digits including leading zeros")
      installs++
      invitation = nonce()
      return route.fulfill({ body: invitation, contentType: "text/plain" })
    }
    if (url.pathname === "/close") {
      const [challenge, signature] = body.split(" ")
      await proof("close", challenge, signature)
      return route.fulfill({ status: 204 })
    }
    assert(url.pathname === "/ticket" && (body === "resume" || body === "close"))
    if (expired && body === "resume") {
      rejected++
      return route.fulfill({ status: 410 })
    }
    const ticket = nonce()
    tickets.set(ticket, body)
    return route.fulfill({ body: ticket, contentType: "text/plain" })
  })
  await context.routeWebSocket("**/*", (socket) => {
    assert.equal(socket.url(), "wss://mac.example.ts.net:9443/session")
    const session = { socket, closed: false, bye: false }
    sockets.push(session)
    socket.onClose(() => {
      session.closed = true
    })
    socket.onMessage(async (data) => {
      assert.equal(typeof data, "string", "Media must not start automatically")
      if (data.startsWith("auth ")) {
        const [, challenge, point, signature] = data.split(" ")
        assert(invitation && challenge === invitation)
        invitation = undefined
        publicKey = await webcrypto.subtle.importKey(
          "raw",
          Buffer.from(point, "base64url"),
          { name: "ECDSA", namedCurve: "P-256" },
          false,
          ["verify"],
        )
        await proof("auth", challenge, signature)
        socket.send(JSON.stringify({ type: "verify", code: "123456" }))
      } else if (data.startsWith("resume ")) {
        const [, ticket, signature] = data.split(" ")
        await proof("resume", ticket, signature)
        resumes++
        welcome()
      } else if (data === "bye") session.bye = true
      else if (data === "ping") socket.send("pong")
    })
  })
  const safari = await context.newPage()
  await safari.addInitScript(() => {
    window.touched = false
    IDBFactory.prototype.open = IDBFactory.prototype.deleteDatabase = () => {
      window.touched = true
      throw Error("Safari must not access Home Screen storage")
    }
  })
  const checkSafari = async () => {
    const before = sockets.length
    await safari.goto(app)
    await safari
      .getByText(/Add to Home Screen/i)
      .first()
      .waitFor()
    assert(!(await safari.evaluate(() => window.touched)))
    assert.equal(await safari.locator("input").count(), 0)
    assert.equal(sockets.length, before)
  }
  await checkSafari()
  const page = await context.newPage()
  await page.addInitScript(() => Object.defineProperty(navigator, "standalone", { value: true }))
  const button = (name) => page.getByRole("button", { name, exact: true })
  const entry = page.locator('input[inputmode="numeric"]')
  const pair = async () => {
    await entry.fill(code.slice(0, 7))
    assert(await button("Pair").isDisabled())
    await entry.fill(code)
    assert(await entry.evaluate((field) => field.scrollWidth <= field.clientWidth))
    await button("Pair").click()
    assert.equal(await page.locator("div.digits").innerText(), "123 456")
    assert.equal(page.url(), app)
    assert(!(await hasKey(page)), "An unapproved pairing must not persist")
    welcome()
    await button("Stay muted").click()
    await button("Disconnect").waitFor()
    await until(() => hasKey(page), "approved signing key")
  }
  const resumed = async (expected) => {
    await button("Start listening").waitFor()
    assert.equal(resumes, expected)
    assert.equal(installs, 1)
    assert.equal(await button("Unmute").getAttribute("aria-pressed"), "false")
    assert.equal(await button("Camera").getAttribute("aria-pressed"), "false")
    assert(await hasKey(page))
  }
  const visibility = (hidden) =>
    page.evaluate((value) => {
      Object.defineProperty(document, "hidden", { configurable: true, value })
      document.dispatchEvent(new Event("visibilitychange"))
    }, hidden)

  await page.goto(app)
  await entry.waitFor()
  await pair()
  await visibility(true)
  await until(() => current().closed, "background disconnect")
  assert(!current().bye)
  await visibility(false)
  await resumed(1)
  await page.reload()
  await resumed(2)
  await button("Disconnect").click()
  await button("Reconnect").waitFor()
  await until(() => current().closed, "manual disconnect")
  assert(!current().bye && (await hasKey(page)))
  await checkSafari()
  await button("Reconnect").click()
  await resumed(3)
  await button("Help").click()
  await button("End pairing").click()
  await until(async () => current().bye && !(await hasKey(page)), "revocation and key removal")
  await page.reload()
  await pair()
  assert.equal(installs, 2)
  expired = true
  await page.reload()
  await entry.waitFor()
  assert.equal(rejected, 1)
  assert(!(await hasKey(page)))
  assert.equal(resumes, 3)
  assert.deepEqual(errors, [])
  console.log("PASS Home Screen installation, confirmed key persistence, resume, disconnect and revocation")
} finally {
  await browser.close()
}
