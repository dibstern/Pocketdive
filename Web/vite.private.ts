// SPDX-License-Identifier: GPL-3.0-only
import { defineConfig } from "vite"
import react from "@vitejs/plugin-react"

// A distinct entry keeps public pairing, redirects, WebRTC and persistent
// recovery out of the bundle served by the Mac.
export default defineConfig({
  root: "private",
  publicDir: "../public",
  plugins: [react()],
  build: { outDir: "../dist-private", emptyOutDir: true },
})
