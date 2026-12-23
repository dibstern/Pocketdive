// SPDX-License-Identifier: GPL-3.0-only
// Launched by TestPrivateBrowser. Only the test fixture receives this
// synthetic challenge over a pipe. Never print an invitation or frame.
import { chromium } from "playwright"
import { readFileSync } from "node:fs"
import assert from "node:assert/strict"
import { createServer } from "node:http"
import { connect } from "node:net"
import { once } from "node:events"

const origin = "https://mac.example.ts.net:9443"
const home = process.argv.includes("--home-screen")
// Map only the synthetic test name to the test listener. This keeps the
// browser on loopback without any global DNS or hosts-file changes.
const fixture = createServer((_, response) => response.writeHead(403).end())
fixture.on("connect", (req, client, head) => {
  if (req.url !== "mac.example.ts.net:9443") return client.destroy()
  const local = connect(9443, "127.0.0.1", () => {
    client.write("HTTP/1.1 200 Connection Established\r\n\r\n")
    local.write(head)
    client.pipe(local).pipe(client)
  })
  local.on("error", () => client.destroy())
  client.on("error", () => local.destroy())
})
fixture.listen(0, "127.0.0.1")
await once(fixture, "listening")
const browser = await chromium.launch({
  proxy: { server: "http://127.0.0.1:" + fixture.address().port },
  executablePath: process.env.CHROMIUM_PATH,
  args: ["--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream"],
})
let stage = "open"
try {
  const page = await browser.newPage({ ignoreHTTPSErrors: true, isMobile: true, hasTouch: true })
  const errors = []
  const detailRequests = []
  page.on("websocket", (ws) =>
    ws.on("framesent", ({ payload }) => {
      if (typeof payload === "string" && payload.startsWith("detail ")) {
        detailRequests.push(payload.split(" ").slice(1).map(Number))
      }
    }),
  )
  page.on("pageerror", () => errors.push("page error"))
  page.on("response", (r) => {
    if (r.url().startsWith("blob:" + origin + "/")) return
    if (stage === "close" && [origin + "/ticket", origin + "/close"].includes(r.url())) return
    if (!r.url().startsWith(origin + "/") || !r.ok()) errors.push("unexpected response " + r.status())
  })
  page.setDefaultTimeout(8000)
  const button = (name) => page.getByRole("button", { name, exact: true })
  const invitation = readFileSync(0, "utf8")
  if (home) {
    stage = "Home Screen install"
    await page.goto(origin + "/app")
    await page.getByRole("heading", { name: "Add to Home Screen" }).waitFor()
    const manifest = await page.evaluate(async () => {
      const response = await fetch(document.querySelector('link[rel="manifest"]').href)
      return response.json()
    })
    assert.equal(manifest.start_url, "/app")
    assert.equal(manifest.display, "standalone")
    assert.equal(manifest.icons[0].src, "/apple-touch-icon.png")
    await page.evaluate(async () => {
      const icon = new Image()
      icon.src = document.querySelector('link[rel="apple-touch-icon"]').href
      await icon.decode()
    })
    stage = "Home Screen pairing"
    await page.addInitScript(() => Object.defineProperty(navigator, "standalone", { value: true }))
    await page.goto(origin + manifest.start_url)
    await page.getByLabel("Eight-digit pairing code").fill(invitation)
    await button("Pair").click()
  } else {
    await page.goto(origin + "/#tail=" + invitation)
  }
  stage = "approval"
  const code = (await page.locator("div.digits").innerText()).replace(/\s/g, "")
  assert.match(code, /^\d{6}$/)
  assert.equal(page.url(), origin + (home ? "/app" : "/"))
  process.stdout.write(code + "\n")
  stage = "microphone"
  await button("Connect with mic on").click()
  await button("Mute").waitFor()
  stage = "display"
  await page.waitForFunction(() => document.querySelector("img[alt='Shared Mac display']")?.naturalWidth > 0)
  assert.equal(await button("Camera").count(), 0)
  stage = "sharp zoom on a 5K display"
  const overview = page.getByAltText("Shared Mac display")
  assert.equal(await overview.evaluate((img) => img.naturalWidth), 1280)
  assert.equal(detailRequests.length, 0)
  await button("Zoom in").click()
  const detail = page.locator("img.detail")
  await detail.waitFor({ state: "visible" })
  stage = "check initial detail size"
  const [display, serial, x, y, width, height] = detailRequests.at(-1)
  assert.equal(display, 0)
  assert(serial > 0 && x > 0 && y >= 0 && width >= 500 && height >= 500)
  assert(x + width <= 10000 && y + height <= 10000)
  // At 2.5x a full-width physical capture has 2048 source pixels
  // before the 3.5 MP cap. A scaled-up overview has only 512.
  assert(await detail.evaluate((img) => img.naturalWidth > 1600))
  const box = await page.locator(".viewport").boundingBox()
  const center = [box.x + box.width / 2, box.y + box.height / 2]
  stage = "move the zoomed display"
  await page.mouse.move(...center)
  await page.mouse.down()
  await page.mouse.move(center[0] - box.width * 0.3, center[1], { steps: 3 })
  await page.mouse.up()
  await page.waitForFunction(() => document.querySelector("img.detail")?.hidden === false)
  assert(detailRequests.at(-1)[2] > x)
  assert(detailRequests.at(-1)[1] > serial)
  stage = "reset zoom"
  await button("Reset zoom").click()
  await detail.waitFor({ state: "hidden" })
  await page.waitForFunction(() => !document.querySelector("img.detail")?.getAttribute("src"))
  stage = "check voice after zoom"
  await button("Mute").waitFor()
  stage = "Mac voice revocation"
  process.stdout.write("mute\n")
  await page.getByText("Voice was turned off on your Mac.").waitFor()
  assert.equal(await button("Mute").count(), 0)
  stage = "reconnect"
  if (home) {
    // A new document has no live socket, private JS state or QR fragment.
    // The real host must validate a fresh proof with the approved key.
    await page.reload()
  } else {
    await page.evaluate(() => window.dispatchEvent(new Event("offline")))
    await page.getByText("Reconnecting…").waitFor()
  }
  await page.waitForFunction(() => document.querySelector("img[alt='Shared Mac display']")?.naturalWidth > 0)
  assert.equal(await button("Unmute").count(), 0)
  stage = "close"
  if (home) {
    await button("Help").click()
    await button("End pairing").click()
  } else {
    await button("Close").click()
  }
  await page.getByText("Session closed").waitFor()
  assert.deepEqual(errors, [])
} catch {
  console.error("Synthetic browser test failed during " + stage)
  process.exitCode = 1
} finally {
  await browser.close()
  fixture.close()
}
