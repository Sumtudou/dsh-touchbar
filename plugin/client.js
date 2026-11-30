/**
 * Session HUD — browser half.
 *
 * Renders nothing. It reports the Session the page is showing to the Touch Bar
 * app over the loopback beacon, because only the browser knows which Session
 * the user is looking at; the Host plugin ranks live Sessions by activity and
 * would otherwise keep showing a busy neighbour.
 *
 * `GET http://127.0.0.1:17866/session?id=<sessionId>` — a `no-cors` simple
 * request, so no preflight, and loopback is a trustworthy origin for the
 * browser's mixed-content check. Failures are silent: the Host falls back to
 * its own pick when no beacon arrives.
 */
window.__ModuleLoader__.load({
  id: 'dsh-session-hud',
  factory(require) {
    const React = require('react')

    /** How often the mounted Session re-announces itself, in milliseconds. */
    const HEARTBEAT_MS = 15_000
    /** Loopback endpoint served by the Touch Bar app. */
    const BEACON = 'http://127.0.0.1:17866/session'

    /**
     * Invisible reporter for one Session. Mounting happens when the
     * conversation shows the Session, unmounting when it stops.
     */
    function Beacon({ sessionId }) {
      React.useEffect(() => {
        let stopped = false
        const send = () => {
          if (stopped) return
          try {
            fetch(`${BEACON}?id=${encodeURIComponent(sessionId)}`, {
              mode: 'no-cors',
              cache: 'no-store',
              keepalive: true,
            }).catch(() => {})
          } catch {
            // A blocked or refused beacon is not an error the page can fix.
          }
        }
        send()
        const timer = setInterval(send, HEARTBEAT_MS)
        return () => {
          stopped = true
          clearInterval(timer)
        }
      }, [sessionId])
      return null
    }

    return {
      name: 'session-hud',
      inject: ['slots'],
      apply(ctx) {
        ctx.slots.inject('conversation.input.dock', () => ctx.slots.register({
          name: 'conversation.input.dock',
          id: 'session-hud.beacon',
          order: 100,
        }, Beacon))
      },
    }
  },
})
