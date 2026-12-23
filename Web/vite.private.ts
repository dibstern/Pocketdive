// SPDX-License-Identifier: GPL-3.0-only
import { readFileSync } from "node:fs"
import { defineConfig } from "vite"
import react from "@vitejs/plugin-react"

// The private viewer never imports public pairing, redirects or WebRTC.
// Only the opt-in /app document advertises a permanent, credential-free URL.
export default defineConfig({
  root: "private",
  publicDir: "../public",
  plugins: [
    react(),
    {
      name: "home-screen-assets",
      generateBundle() {
        const asset = (fileName: string, from: string) =>
          this.emitFile({ type: "asset", fileName, source: readFileSync(from) })
        asset("manifest.webmanifest", "private/manifest.webmanifest")
        asset("apple-touch-icon.png", "../Assets.xcassets/AppIcon.appiconset/Pocketdive.png")
      },
    },
  ],
  build: {
    outDir: "../dist-private",
    emptyOutDir: true,
    rolldownOptions: { input: ["private/index.html", "private/home.html"] },
  },
})
