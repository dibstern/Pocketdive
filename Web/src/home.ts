// SPDX-License-Identifier: GPL-3.0-only
// Only the installed Home Screen viewer stores a non-exportable signing
// key. The stable app URL and manifest carry no pairing material.
export const homePage = location.pathname === "/app"
export const standalone =
  homePage &&
  (matchMedia("(display-mode: standalone)").matches ||
    (navigator as Navigator & { standalone?: boolean }).standalone === true)

// Open a short transaction per operation. Let iOS suspend the page without
// an open database and order deletes after any in-flight approval write.
function transaction(change?: CryptoKey | null) {
  return new Promise<CryptoKey | undefined>((resolve, reject) => {
    if (!standalone) return reject(Error("Only available in the installed app"))
    const request = indexedDB.open("pocketdive", 1)
    request.onupgradeneeded = () => request.result.createObjectStore("keys")
    request.onerror = request.onblocked = () => reject(Error("Storage unavailable"))
    request.onsuccess = () => {
      const db = request.result
      try {
        const tx = db.transaction("keys", change === undefined ? "readonly" : "readwrite")
        const keys = tx.objectStore("keys")
        const read = change === undefined ? keys.get("pairing") : undefined
        if (change === null) keys.delete("pairing")
        else if (change) keys.put(change, "pairing")
        tx.onabort = () => reject(Error("Could not update pairing"))
        tx.oncomplete = () => resolve(read?.result)
      } catch (error) {
        reject(error)
      } finally {
        db.close()
      }
    }
  })
}

let pending = Promise.resolve()
export function pairingKey(change?: CryptoKey | null) {
  const next = pending.then(() => transaction(change))
  pending = next.then(
    () => {},
    () => {},
  )
  return next
}

export async function install(code: string, signal: AbortSignal) {
  if (!standalone || !/^\d{8}$/.test(code)) throw Error("Invalid pairing request")
  const response = await fetch("/install", {
    method: "POST",
    headers: { "Content-Type": "text/plain" },
    body: code,
    credentials: "omit",
    redirect: "error",
    cache: "no-store",
    signal,
  })
  if (!response.ok) throw Error("Pairing unavailable")
  const invitation = await response.text()
  if (!/^[A-Za-z0-9_-]{43}$/.test(invitation)) throw Error("Invalid invitation")
  return invitation
}
