// SPDX-License-Identifier: GPL-3.0-only
import { useEffect, useRef, useState, useSyncExternalStore } from "react"
import ReactDOM from "react-dom/client"
import { LoaderCircle, Mic, QrCode, ShieldCheck, Share, X } from "lucide-react"
import "@fontsource-variable/dm-sans"
import "./style.css"
import { Brand } from "./Brand"
import { Phone } from "./Live"
import { PrivateSession } from "./privateSession"
import { device } from "./challenge"
import { homePage, standalone } from "./home"

const app = device || standalone
const link = new PrivateSession()
link.start()

function Help({ close }: { close: () => void }) {
  const dialog = useRef<HTMLDialogElement>(null)
  useEffect(() => {
    const el = dialog.current!
    el.showModal()
    return () => el.close()
  }, [])
  return (
    <dialog ref={dialog} aria-label="Private connection" onCancel={close}>
      <div className="inset">
        <div className="row">
          <div className="badge">
            <ShieldCheck />
          </div>
          <button className="icon dim" aria-label="Close help" onClick={close}>
            <X />
          </button>
        </div>
        <h2>Private connection</h2>
        <p>You’re viewing your Mac over Tailscale. Pinch to zoom and drag to pan. Taps stay on your phone.</p>
        {app ? (
          <p>
            Disconnect or leave the app to pause sharing. Reopen to reconnect with mic and camera off. End
            pairing removes this iPhone’s access and requires fresh approval on your Mac.
          </p>
        ) : (
          <p>
            This tab reconnects automatically with mic and camera off. Close ends the session. Refreshing the
            page requires a new scan.
          </p>
        )}
        {link.permissions.voice && (
          <p>
            With mic sync on, Start listening unmutes your phone. Stop listening mutes it and checks Skydive.
            Other apps may hear you and Skydive can act on your instructions. Check Skydive’s mic after you
            mute or disconnect.
          </p>
        )}
        {link.permissions.camera && <p>Tap Camera to show a live preview on your Mac. Tap again to stop.</p>}
        {app && (
          <button className="danger" onClick={() => link.end()}>
            End pairing
          </button>
        )}
      </div>
    </dialog>
  )
}

function HomeSetup() {
  const [code, setCode] = useState("")
  if (!standalone)
    return (
      <>
        <h2>Add to Home Screen</h2>
        <p>
          In Safari, tap{" "}
          <strong>
            <Share size={16} /> Share
          </strong>{" "}
          and choose <strong>Add to Home Screen</strong>. Scroll down if needed.
        </p>
        <p>
          Leave <strong>Open as Web App</strong> on if shown. Tap <strong>Add</strong>, then open Pocketdive
          from your Home Screen.
        </p>
        <p>
          Keep the Mac menu open. If the code expires, get another one. You only need to add the icon once.
        </p>
      </>
    )
  return (
    <>
      <h2>Pair with your Mac</h2>
      <p>
        Choose <strong>Home Screen</strong> in the Pocketdive menu on your Mac. Enter the eight digits shown
        there.
      </p>
      <p className="mac-name">{location.host}</p>
      <form
        onSubmit={(event) => {
          event.preventDefault()
          link.pair(code)
        }}
      >
        <input
          aria-label="Eight-digit pairing code"
          className="digits install-code"
          placeholder="00000000"
          type="text"
          inputMode="numeric"
          autoComplete="off"
          spellCheck={false}
          value={code}
          onChange={(event) => setCode(event.target.value.replace(/[^0-9]/g, "").slice(0, 8))}
        />
        <button className="primary big" disabled={code.length !== 8} type="submit">
          Pair
        </button>
      </form>
      <p>You get one try. Keep the code private.</p>
    </>
  )
}

function HomeEnd({ message }: { message: string }) {
  const [removed, setRemoved] = useState<boolean | undefined>(link.removingKey ? undefined : true)
  useEffect(() => {
    void link.removingKey?.then(setRemoved)
  }, [])
  return (
    <>
      <h2>{link.paused ? "Disconnected" : "Session closed"}</h2>
      {link.paused ? (
        <p>Sharing is paused. Reconnect with your microphone and camera off.</p>
      ) : (
        <>
          <p>{message}</p>
          {removed === false && (
            <p role="alert">
              This iPhone couldn’t erase its key. Select End session on the Mac now to revoke access.
            </p>
          )}
          <p>
            End any remaining session on your Mac. Choose Home Screen and show a fresh pairing code, then tap
            below.
          </p>
        </>
      )}
      <button className="primary big" disabled={removed === undefined} onClick={() => location.reload()}>
        {link.paused ? "Reconnect" : "Pair again"}
      </button>
    </>
  )
}

function App() {
  const s = useSyncExternalStore(link.subscribe, link.get)
  const [help, show] = useState(false)
  const live = s.phase === "live"
  if (live && !link.offerMic)
    return (
      <>
        <Phone
          link={link}
          s={s}
          permissions={link.permissions}
          disconnect={app ? link.disconnect : undefined}
          show={() => show(true)}
        />
        {help && <Help close={() => show(false)} />}
      </>
    )
  const setup = homePage && s.phase === "waiting"
  const ended = s.phase === "ended"
  const check = s.phase === "check"
  const retry = s.phase === "reconnecting"
  return (
    <main className="home prompt">
      <header>
        <Brand />
      </header>
      <section className="hero">
        <div className="paper match">
          <div className="badge">{ended ? <QrCode /> : live ? <Mic /> : <ShieldCheck />}</div>
          {setup ? (
            <HomeSetup />
          ) : ended && standalone ? (
            <HomeEnd message={s.message} />
          ) : ended ? (
            <>
              <h2>Session closed</h2>
              <p>{s.message}</p>
              <p>
                If your phone was offline, end the session on your Mac. Scan a fresh code in the Pocketdive
                menu to connect again.
              </p>
            </>
          ) : live ? (
            <>
              <h2>Your Mac approved this phone</h2>
              <p>Skydive can act on your voice. Other apps using your Mac’s microphone may hear you too.</p>
              <button className="primary big" onClick={() => link.chooseMic(true)}>
                <Mic size={18} />
                Connect with mic on
              </button>
              <button className="minor" onClick={() => link.chooseMic(false)}>
                Stay muted
              </button>
            </>
          ) : (
            <>
              <h2>
                {check ? "Enter this on your Mac" : retry ? "Reconnecting…" : "Connecting over Tailscale…"}
              </h2>
              {check && (
                <>
                  <p>Type these six digits in the Pocketdive menu on your own Mac. Never share them.</p>
                  <div className="digits">
                    {s.code.slice(0, 3)} {s.code.slice(3)}
                  </div>
                </>
              )}
              {retry && <p>Check Tailscale on both devices. Your microphone and camera will stay off.</p>}
              <div className="pending">
                <LoaderCircle className="spin" />
                {check ? "Waiting for approval" : retry ? "Waiting for your Mac" : "Keep your Mac menu open"}
              </div>
            </>
          )}
          {!setup && !ended && (
            <button
              className="minor"
              onClick={() => (app && (retry || live) ? link.disconnect() : link.end())}
            >
              {retry || live ? (app ? "Disconnect" : "Close") : "Cancel"}
            </button>
          )}
        </div>
      </section>
    </main>
  )
}

ReactDOM.createRoot(document.getElementById("root")!).render(<App />)
