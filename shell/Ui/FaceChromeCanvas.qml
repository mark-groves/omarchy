import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../Commons/FacePlayback.js" as Playback

// The shared face-scan card, rendered by the host's volume shader.
// The plugin supplies timing and a local signed-distance-field texture; it
// never receives an Item, a context or a window.
Item {
  id: root

  // "scanning" | "recognized" | "notRecognized". Anything else paints nothing.
  property string cardState: "scanning"
  property bool active: true
  // Which face surface this card is ("lock", "lock-preview", "polkit",
  // "polkit-preview").
  property string surface: ""

  property color accent: Commons.Color.polkit.accent
  property color foreground: Commons.Color.polkit.text
  property color errorColor: Commons.Color.polkit.textError
  readonly property bool gpuEffects: root.GraphicsInfo.api !== GraphicsInfo.Software

  readonly property bool painting: FaceChrome.ready && root.known
  readonly property bool known: cardState === "scanning"
    || cardState === "recognized" || cardState === "notRecognized"

  // How long the surface should hold the current result before tearing down.
  readonly property int holdMs: FaceChrome.holdMs(cardState)

  // Milliseconds of presented frames since this card cycle began. A result
  // hold starts at the first presented frame of the cycle, which is 0 until
  // the frame clock actually runs.
  property real elapsed: 0

  // The shader clocks. They follow the wall clock while the card presents,
  // so a frame that lands late skips ahead instead of playing in slow motion.
  // Only presented swaps count towards a result hold.
  property real artClock: 0
  property real artElapsed: 0
  property real artWallMs: 0

  function advanceArt(now) {
    if (root.artWallMs > 0 && root.presenting && (root.volumeOn || root.cyclePresented)) {
      var step = now - root.artWallMs
      if (step > 0) {
        root.artClock += step
        root.artElapsed += step
      }
    }
    root.artWallMs = now
  }

  // Surfaces bump this when a new result should play, including a repeat of
  // the same state string. PAM time is not part of the cycle.
  property int playbackEpoch: 0
  property int cycleEpoch: 0
  // The lock bumps this when the surface must commit a new buffer after resume.
  property int presentEpoch: 0
  property bool resultLatched: false

  signal resultPlayed()
  // The scanning sequence has presented FaceChrome.scanMs() of frames this
  // cycle, so a result may now replace it without cutting the scan short.
  signal scanShown()
  property bool scanShownLatched: false

  // A volume presents directly on the scene graph. Software/offscreen Qt
  // sessions lack the shader backend, so they still drive result holds from
  // hostWindow frameSwapped events.
  readonly property bool volumeOn: scan.available
  readonly property bool shown: root.active && root.painting && root.visible
  readonly property bool presenting: root.shown && (root.volumeOn || !root.gpuEffects)
  // The QQuickWindow, which emits frameSwapped. QsWindow.window is
  // Quickshell's wrapper: it has no frameSwapped, and on a session lock
  // surface it is null.
  readonly property var hostWindow: root.Window.window

  // Milliseconds of the last frameSwapped that counted. A result cycle
  // starts this at 0 so the first presented frame does not include the
  // gap since the previous swap.
  property real lastSwapMs: 0
  property int animationTicks: 0
  property int presentedSwaps: 0

  function finishResult(why) {
    if (root.resultLatched || !Playback.isHeldState(root.cardState)) return
    root.resultLatched = true
    console.log("face hold played", root.cardState, "by", why, "surface", root.surface || "-", "swaps", root.presentedSwaps,
      "ticks", root.animationTicks, "elapsed", Math.round(root.elapsed), "kicks", root.stallKicks,
      "artStartMs", Math.round(root.artClock - root.artElapsed))
    root.resultPlayed()
  }

  // Polkit can publish the epoch before the new state in the same turn.
  // Restarting the old scan here would zero the pose clock at the verdict.
  // State changes apply immediately. Only replay an epoch left unhandled
  // after the bindings settle (e.g. resuming a scan after suspend).
  function replayIfNeeded() {
    if (root.cycleEpoch !== root.playbackEpoch) root.beginCycle()
  }

  function beginCycle() {
    cycleEpoch = playbackEpoch
    elapsed = 0
    if (root.cardState === "scanning") artClock = 0
    artElapsed = 0
    artWallMs = Date.now()
    lastSwapMs = 0
    resultLatched = false
    scanShownLatched = false
    cyclePresented = false
    if (stallCeiling.running) stallCeiling.restart()
    if (!root.volumeOn && root.hostWindow) root.hostWindow.update()
  }

  function notePresentedFrame() {
    root.presentedSwaps += 1
    if (!root.presenting) {
      root.lastSwapMs = 0
      return
    }
    var now = Date.now()
    var gap = root.lastSwapMs > 0 ? now - root.lastSwapMs : 0
    root.lastSwapMs = now
    root.advanceArt(now)
    root.cyclePresented = true
    var next = Playback.creditSwap(root.elapsed, gap, true)
    if (next !== root.elapsed) root.elapsed = next
    if (Playback.resultComplete(root.cardState, root.elapsed, root.holdMs)) root.finishResult("frames")
    if (root.cardState === "scanning" && !root.scanShownLatched && root.elapsed >= FaceChrome.scanMs()) {
      root.scanShownLatched = true
      root.scanShown()
    }
  }

  // True once this cycle has presented a frame.
  property bool cyclePresented: false
  readonly property bool holding: Playback.isHeldState(root.cardState) && !root.resultLatched && root.holdMs > 0

  // The wall-clock ceilings (FacePlayback.js). Each pauses, and restarts in
  // full, while the card is not presenting, so a blank or suspended panel
  // still cannot spend a hold.
  Timer {
    id: presentedCeiling
    interval: Math.max(1, Playback.presentedCeilingMs(root.holdMs))
    running: root.holding && root.presenting && root.cyclePresented
    onTriggered: root.finishResult("ceiling")
  }

  Timer {
    id: stallCeiling
    interval: Math.max(1, Playback.stallCeilingMs(root.holdMs))
    running: root.holding && root.presenting && !root.cyclePresented
    onTriggered: root.finishResult("stall ceiling")
  }

  onVolumeOnChanged: if (root.volumeOn && root.shown && root.cardState === "scanning") root.artClock = 0
  onCardStateChanged: beginCycle()
  onPlaybackEpochChanged: Qt.callLater(root.replayIfNeeded)
  onPresentEpochChanged: if (root.hostWindow) root.hostWindow.update()
  onPresentingChanged: {
    root.lastSwapMs = 0
    root.artWallMs = Date.now()
  }
  onShownChanged: if (root.shown) {
    root.lastKickMs = 0
    if (root.cardState === "scanning") root.artClock = 0
  }

  // Ticks keep the draw requested. They do not move the hold: after resume
  // they run while the lock surface is still showing its pre-suspend buffer.
  FrameAnimation {
    running: root.active && root.painting && root.visible
      && (!Style.reduceMotion || root.holding || !root.cyclePresented)
    onTriggered: {
      root.animationTicks += 1
      root.advanceArt(Date.now())
      if ((Style.reduceMotion || !root.volumeOn) && root.hostWindow) root.hostWindow.update()
      root.kickIfStalled()
    }
  }

  // The card is animating but the window has stopped swapping: after resume,
  // or when the compositor dropped a frame callback, the surface sits on its
  // last buffer until something else damages it (pointer motion, a key).
  // Ask the window for a frame, at most once per stallKickMs.
  readonly property int stallKickMs: 500
  property real lastAnySwapMs: 0
  property real lastKickMs: 0
  property int stallKicks: 0

  function kickIfStalled() {
    if (!root.presenting || !root.hostWindow) return
    var now = Date.now()
    var since = Math.max(root.lastAnySwapMs, root.lastKickMs)
    if (since === 0) {
      root.lastKickMs = now
      return
    }
    if (now - since < root.stallKickMs) return
    root.lastKickMs = now
    root.stallKicks += 1
    root.hostWindow.update()
  }

  Connections {
    target: root.hostWindow
    function onFrameSwapped() {
      root.lastAnySwapMs = Date.now()
      root.notePresentedFrame()
    }
  }

  FaceVolume {
    id: scan
    anchors.fill: parent
    visible: root.volumeOn && root.painting
    accent: root.accent
    errorColor: root.errorColor
    seconds: Style.reduceMotion ? .31 : root.artClock / 1000
    result: (root.cardState === "recognized" ? 1 : root.cardState === "notRecognized" ? -1 : 0)
      * (Style.reduceMotion ? .70 : root.artElapsed / 1000)
  }
}
