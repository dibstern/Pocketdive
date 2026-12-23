// SPDX-License-Identifier: GPL-3.0-only
// Only the public point and one-use proofs leave the tab. The private key
// cannot be exported. Only a Home Screen install retains it across launches.
function encode(data: ArrayBuffer) {
  return btoa(String.fromCharCode(...new Uint8Array(data)))
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/=+$/, "")
}

// Available only in the pinned main frame of the iPhone viewer. Native
// enrollment never puts the QR fragment in the web view's URL or history.
export interface Device {
  postMessage(
    message:
      { action: "begin" | "approved" | "disconnect" | "forget" } | { action: "resume"; ticket: string },
  ): Promise<string>
}
export const device = (
  window as Window & {
    webkit?: { messageHandlers?: { pocketdive?: Device } }
  }
).webkit?.messageHandlers?.pocketdive

async function sign(key: CryptoKey | Device, action: "auth" | "resume" | "close", challenge: string) {
  if ("postMessage" in key) {
    if (action !== "resume") throw Error("Unsupported device proof")
    const proof = await key.postMessage({ action, ticket: challenge })
    if (!/^[A-Za-z0-9_-]{86}$/.test(proof)) throw Error("Invalid device proof")
    return proof
  }
  const message = ["Pocketdive/1", location.origin, action, challenge].join("\n")
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(message),
  )
  return encode(signature)
}

export async function enroll(invitation: string) {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, false, [
    "sign",
    "verify",
  ])
  const point = encode(await crypto.subtle.exportKey("raw", pair.publicKey))
  const proof = await sign(pair.privateKey, "auth", invitation)
  return { key: pair.privateKey, auth: ["auth", invitation, point, proof].join(" ") }
}

function post(path: string, body: string, signal: AbortSignal, keepalive: boolean) {
  return fetch(path, {
    method: "POST",
    headers: { "Content-Type": "text/plain" },
    body,
    credentials: "omit",
    redirect: "error",
    cache: "no-store",
    signal,
    keepalive,
  })
}

async function challenge(key: CryptoKey | Device, action: "resume" | "close", signal: AbortSignal) {
  const response = await post("/ticket", action, signal, action === "close")
  if (response.status === 410) return null
  if (!response.ok) throw Error("Ticket unavailable")
  const ticket = await response.text()
  signal.throwIfAborted()
  if (!/^[A-Za-z0-9_-]{43}$/.test(ticket)) throw Error("Invalid ticket")
  return ticket + " " + (await sign(key, action, ticket))
}

export async function resume(key: CryptoKey | Device, signal: AbortSignal) {
  const proof = await challenge(key, "resume", signal)
  return proof && "resume " + proof
}

export async function revoke(key: CryptoKey) {
  const signal = AbortSignal.timeout(15000)
  const proof = await challenge(key, "close", signal)
  if (proof) await post("/close", proof, signal, true)
}
