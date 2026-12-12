import QtQuick
import QtQuick.Effects
import qs.Commons
import qs.Commons as Commons
import "../Commons/FaceCardPainter.js" as Painter
import "../Commons/FacePlayback.js" as Playback
import "../Commons/FaceProbe.js" as Probe
import "../Commons/FaceTheme.js" as FaceTheme

// The shared face-scan card, painted by the host.
//
// Both the volume renderer and the fallback Canvas belong to the shell.
// The module never receives an Item, a context or a window.
Item {
  id: root

  // "scanning" | "recognized" | "notRecognized". Anything else paints nothing.
  property string cardState: "scanning"
  property bool active: true
  // Which face surface this card is ("lock", "lock-preview", "polkit",
  // "polkit-preview"). It only names the card in the probe lines.
  property string surface: ""

  property color accent: Commons.Color.polkit.accent
  property color foreground: Commons.Color.polkit.text
  property color errorColor: Commons.Color.polkit.textError
  // What the card is composited over. Additive light only reads on a dark
  // backdrop; on a light theme the card paints normally, and its bloom is a
  // coloured halo that needs nearly full opacity to read against the light.
  property color backdrop: Commons.Color.polkit.background
  // The GPU bloom behind the strokes. Off paints exactly the sharp layer.
  property bool glowEnabled: true
  // The software scene graph draws no shader effects, so there the painter
  // falls back to faint halos on the sharp layer instead of a bloom.
  readonly property bool gpuEffects: root.GraphicsInfo.api !== GraphicsInfo.Software

  // From op level 3 the card carries its own dark glass panel, so the
  // instrument is lit on dark on every theme, and a light card no longer
  // turns its bloom into a haze. The panel and all six roles are resolved
  // against it from the theme: see FaceTheme.glass.
  readonly property bool glass: FaceChrome.opLevel >= 3
  readonly property var glassTheme: FaceTheme.glass(String(root.accent), String(root.foreground),
    String(root.errorColor), String(Commons.Color.background), Commons.Color.palette)

  // Role colours 3..5 follow the theme: see FaceTheme.js.
  readonly property var roleColors: root.glass ? root.glassTheme.roles
    : FaceTheme.roles(String(root.accent), String(root.foreground), String(root.errorColor), Commons.Color.palette)
  readonly property bool darkSurface: root.glass || FaceTheme.luminance(String(root.backdrop)) < 0.5
  readonly property var paintPalette: ({
    accent: root.roleColors[0], foreground: root.roleColors[1], errorColor: root.roleColors[2],
    roles: root.roleColors, additive: root.darkSurface,
    glowFallback: root.glowEnabled && !root.gpuEffects
  })

  readonly property bool painting: FaceChrome.ready && root.known
  readonly property bool known: cardState === "scanning"
    || cardState === "recognized" || cardState === "notRecognized"

  // How long the surface should hold the current result before tearing down.
  readonly property int holdMs: FaceChrome.holdMs(cardState)

  // Milliseconds of presented frames since this card cycle began. A result
  // hold starts at the first presented frame of the cycle, which is 0 until
  // the frame clock actually runs.
  property real elapsed: 0

  // The plugin's clocks. They follow the wall clock while the card presents,
  // so a frame that lands late shows the art where it should be by then:
  // a slow card skips ahead, it never plays in slow motion. Both start
  // counting at the canvas's first presented frame. A ready volume needs
  // no first raster and can start moving immediately. Only presented swaps
  // count towards a result hold in either case.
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

  // A volume presents directly on the scene graph. A legacy card needs
  // the 2D context, which can be dropped across suspend.
  readonly property bool volumeOn: scan.available
  readonly property bool presenting: root.shown && (root.volumeOn || (root.canvas !== null && root.canvas.available))
  // Shown to the user, whatever state its layers are in. A layer rebuild
  // interrupts presenting but not this.
  readonly property bool shown: root.active && root.painting && root.visible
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

  // Both layers paint the same frame, and the plugin runs once per frame
  // dispatched: repaint() marks a frame due, and whichever layer paints
  // first asks the plugin for it at the art clock's time then. A layer that
  // repaints on its own (a new context, a resize) redraws the frame it has.
  property var frameKey: ""
  property var frameOps: []
  property bool frameDue: false
  // frame()'s cost inside the current onPaint, so the replay can be timed
  // apart from it.
  property real frameCostMs: 0
  function currentOps(side) {
    var key = side + "|" + root.cardState + "|" + FaceChrome.revision
    if (root.frameDue || key !== root.frameKey) {
      root.frameDue = false
      root.frameKey = key
      var started = Date.now()
      root.advanceArt(started)
      root.frameOps = FaceChrome.frame(side, root.cardState, Style.reduceMotion ? 310 : root.artClock, Style.reduceMotion ? root.holdMs : root.artElapsed)
      root.frameCostMs = Date.now() - started
      root.dispatchJsMs += root.frameCostMs
      if (root.showing) Probe.note(root.showing.frame, root.frameCostMs)
    }
    return root.frameOps
  }

  function noteReplay(ms) {
    root.dispatchJsMs += ms
    if (root.showing) Probe.note(root.showing.replay, ms)
  }

  // Rasterising a frame of a few thousand antialiased segments costs tens
  // of milliseconds on the CPU, whatever the scene graph backend. Both layers
  // rasterise on Qt's canvas thread so the window keeps presenting and the
  // password field keeps taking keys. Each layer keeps at most one frame in
  // flight, and the next frame (the plugin's frame() and the replay on this
  // thread) is only made once the last one has landed: a slow raster drops
  // frames instead of queueing them, and costs the GUI thread nothing while
  // it runs.
  readonly property int paintStallMs: 500

  // Quality levels, each cheaper than the last: the sharp layer rasterises
  // at a fraction of the card's size and is scaled up on the GPU, and the
  // bloom source, with its replay, repaints less often.
  //
  // Qt's Canvas already rasterises at the window's device pixel ratio, so
  // sizes here are logical: a 220 px card on a scale 2 panel rasterises its
  // sharp layer at 440 device pixels at level 0, and at 330 and 220 below.
  readonly property var qualityLevels: [
    { sharp: 1, glowEvery: 1 },
    { sharp: 0.75, glowEvery: 2 },
    { sharp: 0.5, glowEvery: 3 }
  ]
  // The level a card paints at is chosen when it is shown and kept for the
  // whole showing: changing it rebuilds both layers and the bloom, which
  // stops the card presenting for a moment. The showing measures its frames
  // and leaves a recommendation in FaceChrome.qualityLevel, which is where
  // the next showing on any surface starts.
  //
  // Two costs are measured apart, because a level mostly changes only one
  // of them: the canvas thread landing a sharp frame (raster, which shrinks
  // with the layer), and the GUI thread making it (the plugin's frame() and
  // the replay of both layers, which only the bloom's cadence trims). Either
  // one smoothed over budget for qualitySamples frames in a row steps down.
  // recoverSamples frames in a row with the level above predicted to fit,
  // with room to spare, step back up. A showing makes one such call. Its
  // first frames pay for V4 warm-up and image allocation and are not judged.
  readonly property int slowPaintMs: 40
  readonly property int slowJsMs: 40
  readonly property real recoverMargin: 0.75
  readonly property int warmupFrames: 2
  readonly property int qualitySamples: 6
  readonly property int recoverSamples: 30
  property int qualityLevel: 0
  property real rasterLatencyMs: 0
  property real jsLatencyMs: 0
  property int paintSamples: 0
  property int overBudgetFrames: 0
  property int roomyFrames: 0
  property bool qualityJudged: false
  property int sharpDispatches: 0
  property real dispatchJsMs: 0
  readonly property real sharpScale: root.qualityLevels[root.qualityLevel].sharp
  readonly property int glowEvery: root.qualityLevels[root.qualityLevel].glowEvery

  function resetQuality() {
    root.qualityLevel = Math.max(0, Math.min(root.qualityLevels.length - 1, FaceChrome.qualityLevel))
    root.rasterLatencyMs = 0
    root.jsLatencyMs = 0
    root.paintSamples = 0
    root.overBudgetFrames = 0
    root.roomyFrames = 0
    root.qualityJudged = false
  }

  // Remember a level for the next showing. This showing keeps its layers.
  function setQuality(level) {
    root.qualityJudged = true
    FaceChrome.qualityLevel = level
    console.log("face card paint raster", Math.round(root.rasterLatencyMs), "ms, js", Math.round(root.jsLatencyMs),
      "ms at quality level", root.qualityLevel + ": level", level, "from the next showing")
  }

  // Raster at another level, from this one. About a quarter of a frame's
  // raster is per stroke whatever the size (measured: 31, 22 and 13 ms for
  // the same frames at 440, 330 and 220 px), and the rest scales with area.
  function rasterAt(level) {
    var ratio = root.qualityLevels[level].sharp / root.qualityLevels[root.qualityLevel].sharp
    return root.rasterLatencyMs * (0.25 + 0.75 * ratio * ratio)
  }

  function notePaintLatency(rasterMs, jsMs) {
    root.paintSamples += 1
    var judged = root.paintSamples - root.warmupFrames
    if (judged < 1) return
    root.rasterLatencyMs = judged === 1 ? rasterMs : root.rasterLatencyMs * 0.7 + rasterMs * 0.3
    root.jsLatencyMs = judged === 1 ? jsMs : root.jsLatencyMs * 0.7 + jsMs * 0.3
    if (root.qualityJudged) return
    var level = root.qualityLevel
    var over = root.rasterLatencyMs > root.slowPaintMs || root.jsLatencyMs > root.slowJsMs
    var roomy = level > 0 && root.rasterAt(level - 1) < root.slowPaintMs * root.recoverMargin
      && root.jsLatencyMs < root.slowJsMs * root.recoverMargin
    root.overBudgetFrames = over ? root.overBudgetFrames + 1 : 0
    root.roomyFrames = roomy ? root.roomyFrames + 1 : 0
    if (root.overBudgetFrames >= root.qualitySamples && level < root.qualityLevels.length - 1) {
      root.setQuality(level + 1)
    } else if (root.roomyFrames >= root.recoverSamples) {
      root.setQuality(root.qualityLevel - 1)
    }
  }

  function requestLayer(layer) {
    if (!layer) return false
    var now = Date.now()
    if (layer.inFlightSince > 0 && now - layer.inFlightSince < root.paintStallMs) {
      // The bloom source only follows a sharp frame; a busy one skips it.
      if (layer === root.canvas) layer.pending = true
      return false
    }
    layer.pending = false
    layer.inFlightSince = now
    layer.jsDoneAt = 0
    layer.requestPaint()
    return true
  }

  function layerPainted(layer) {
    if (layer === root.canvas && root.painting && root.shown && root.side > 0) root.glassLit = true
    if (layer === root.canvas && layer.inFlightSince > 0) root.noteLanding(layer)
    layer.inFlightSince = 0
    if (layer.pending) root.repaint()
  }

  // A dispatched sharp frame landed.
  function noteLanding(layer) {
    var now = Date.now()
    var rasterMs = layer.jsDoneAt > 0 ? now - layer.jsDoneAt : -1
    if (root.showing) {
      root.showing.paints += 1
      Probe.note(root.showing.raster, rasterMs)
    }
    if (rasterMs >= 0) root.notePaintLatency(rasterMs, root.dispatchJsMs)
  }

  function repaint() {
    if (root.volumeOn) return
    if (!root.requestLayer(root.canvas)) return
    // A frame is due. Whichever layer paints first makes it.
    root.frameDue = true
    root.dispatchJsMs = 0
    root.sharpDispatches += 1
    if (root.showing) root.showing.dispatches += 1
    if (root.glowOn && root.sharpDispatches % root.glowEvery === 0) root.requestLayer(root.glowCanvas)
  }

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
    if (root.volumeOn && root.cardState === "scanning") artClock = 0
    artElapsed = 0
    artWallMs = Date.now()
    lastSwapMs = 0
    resultLatched = false
    scanShownLatched = false
    cyclePresented = false
    if (stallCeiling.running) stallCeiling.restart()
    root.repaint()
    root.probeEvent(root.cardState)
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
    if (root.volumeOn && root.showing) root.showing.paints++
    root.noteProbeSwap(now)
    var next = Playback.creditSwap(root.elapsed, gap, true)
    if (next !== root.elapsed) root.elapsed = next
    if (!root.volumeOn && !Style.reduceMotion) root.repaint()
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

  onVolumeOnChanged: if (root.volumeOn && root.shown) root.glassLit = true
  onCardStateChanged: beginCycle()
  onPlaybackEpochChanged: Qt.callLater(root.replayIfNeeded)
  onPresentEpochChanged: root.repaint()
  onPresentingChanged: {
    root.lastSwapMs = 0
    root.artWallMs = Date.now()
    if (root.presenting) root.repaint()
  }
  // The glass lights with the first frame of the instrument, so a slow first
  // raster never shows an empty panel.
  property bool glassLit: false

  onShownChanged: {
    if (root.shown) root.beginShowing()
    else {
      root.glassLit = false
      root.endShowing()
    }
  }
  Component.onCompleted: if (root.shown) root.beginShowing()
  Component.onDestruction: root.endShowing()

  // ---- probes: one showing at a time, read by the face dev tools.
  property var showing: null
  readonly property string probeWindow: Probe.windowFor(root.surface)

  // Where the card is laid out in its window: the sum of its ancestors'
  // positions. Scale and other transforms are left out, so a card growing
  // in from 0.97 has not moved; a card whose column reflows has.
  function layoutRect() {
    var x = 0
    var y = 0
    for (var item = root; item; item = item.parent) {
      x += item.x
      y += item.y
    }
    return { x: Math.round(x), y: Math.round(y), w: Math.round(root.width), h: Math.round(root.height) }
  }

  // A state the card entered, kept until its first presented frame: a
  // column lays the card out in its next polish, so only a presented frame
  // shows where the card is for that state. The line keeps the time the
  // state was entered.
  property var probePending: null

  function probeEvent(state) {
    if (!root.showing) return
    var pending = root.probePending
    if (pending && pending.state === state) return
    if (pending) root.flushProbeEvent()
    root.probePending = { state: state, t: Date.now() }
  }

  function flushProbeEvent() {
    var pending = root.probePending
    if (!pending || !root.showing) return
    root.probePending = null
    var rect = root.layoutRect()
    Probe.noteRect(root.showing, rect)
    console.log(Probe.eventLine(root.surface, pending.state, pending.t, rect, root.probeWindow))
  }

  function noteProbeSwap(now) {
    var s = root.showing
    if (!s) return
    s.swaps += 1
    if (s.firstSwapAt === 0) s.firstSwapAt = now
    if (s.lastSwapAt > 0) Probe.noteGap(s.gaps, now - s.lastSwapAt)
    s.lastSwapAt = now
    if (root.probePending) root.flushProbeEvent()
    else Probe.noteRect(s, root.layoutRect())
  }

  function beginShowing() {
    if (root.showing) return
    root.lastKickMs = 0
    if (root.volumeOn) {
      root.glassLit = true
      if (root.cardState === "scanning") root.artClock = 0
    }
    root.resetQuality()
    root.showing = Probe.newShowing(Date.now(), root.qualityLevel)
    console.log("face card shown:", root.surface || "-", "quality level", root.qualityLevel,
      "renderer", root.volumeOn ? "volume" : "canvas", "scene graph api", root.GraphicsInfo.api, "bloom", root.glowOn ? "gpu" : "off",
      "backdrop", String(root.backdrop), root.darkSurface ? "dark" : "light")
    root.probeEvent(root.cardState)
  }

  function endShowing() {
    var s = root.showing
    if (!s) return
    root.flushProbeEvent()
    root.showing = null
    s.hiddenAt = Date.now()
    console.log(Probe.summaryLine(root.surface, s, FaceChrome.qualityLevel))
  }

  // The current showing's costs, for the offscreen bench.
  function perfSnapshot() {
    var s = root.showing || Probe.newShowing(0, root.qualityLevel)
    return {
      frameMs: Probe.mean(s.frame), replayMs: Probe.mean(s.replay), rasterMs: Probe.mean(s.raster),
      jsMs: s.dispatches ? (s.frame.sum + s.replay.sum) / s.dispatches : 0,
      frameCalls: s.frame.n, dispatches: s.dispatches, landed: s.paints
    }
  }

  // Ticks keep the draw requested. They do not move the hold: after resume
  // they run while the lock surface is still showing its pre-suspend buffer.
  FrameAnimation {
    running: root.active && root.painting && root.visible
      && (!Style.reduceMotion || root.holding || !root.cyclePresented)
    onTriggered: {
      root.animationTicks += 1
      if (root.showing) root.showing.ticks += 1
      if (root.volumeOn) {
        // Keep the next frame requested even at t=0 or on a still result.
        root.advanceArt(Date.now())
        if (Style.reduceMotion && root.hostWindow) root.hostWindow.update()
      } else {
        root.repaint()
      }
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

  // The glow layer: ops that carry a glow value, at half the sharp layer's
  // resolution, blurred on the GPU twice (a tight halo and a wide bloom) and
  // laid under the sharp strokes. Every item here is host-owned; the plugin
  // only chose numbers.
  readonly property real glowScale: 0.5 * root.qualityLevels[root.qualityLevel].sharp
  readonly property bool glowOn: !root.volumeOn && root.painting && root.glowEnabled && root.gpuEffects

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

  // The glass: the panel colour, a faint sheen toward the top, and an edge
  // in the panel's own accent-tinted tone.
  Rectangle {
    anchors.fill: parent
    visible: !root.volumeOn && root.glass && root.painting
    opacity: root.glassLit ? 1 : 0
    Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
    radius: Math.round(root.side * 0.045)
    border.width: Math.max(1, Math.round(root.side / 220))
    border.color: root.glassTheme.edge
    gradient: Gradient {
      GradientStop { position: 0; color: Qt.tint(root.glassTheme.panel, Qt.alpha(root.glassTheme.edge, 0.55)) }
      GradientStop { position: 0.45; color: root.glassTheme.panel }
      GradientStop { position: 1; color: root.glassTheme.panel }
    }
  }

  // Nothing here is resized while live. A MultiEffect keeps the size its
  // source had when it started, so a smaller bloom source after a quality
  // step is drawn shrunk into its top-left corner, and a larger one spills
  // past the card. Both layers, and the bloom with them, are rebuilt
  // whenever the card's side or its quality level changes, and the level
  // only changes as a showing begins.
  readonly property int side: Math.min(root.width, root.height)
  readonly property string layerKey: root.side + ":" + root.qualityLevel
  property Canvas canvas: null
  property Canvas glowCanvas: null

  Repeater {
    model: root.glowOn ? [root.layerKey] : []
    delegate: Item {
      width: root.side
      height: root.side

      Canvas {
        id: glowLayer
        width: Math.max(1, Math.round(root.side * root.glowScale))
        height: width
        renderTarget: Canvas.Image
        renderStrategy: Canvas.Threaded
        visible: false

        property real inFlightSince: 0
        property real jsDoneAt: 0
        property bool pending: false

        Component.onCompleted: root.glowCanvas = glowLayer
        Component.onDestruction: if (root.glowCanvas === glowLayer) root.glowCanvas = null

        onPaint: {
          var ctx = getContext("2d")
          if (!root.glowOn || root.side <= 0) {
            ctx.reset()
            return
          }
          // Qt polishes the most recently requested layer first, so this often
          // paints before the sharp layer and makes the frame for both.
          root.frameCostMs = 0
          var started = Date.now()
          Painter.paintGlow(ctx, root.side, root.currentOps(root.side), root.paintPalette, width / root.side)
          root.noteReplay(Date.now() - started - root.frameCostMs)
        }
        onPainted: root.layerPainted(glowLayer)

        onAvailableChanged: {
          inFlightSince = 0
          if (available) root.requestLayer(glowLayer)
        }
      }

      MultiEffect {
        anchors.fill: parent
        source: glowLayer
        autoPaddingEnabled: true
        blurEnabled: true
        blur: 1.0
        blurMax: 48
        blurMultiplier: 0.6
        opacity: root.darkSurface ? 0.95 : 0.85
      }

      MultiEffect {
        anchors.fill: parent
        source: glowLayer
        autoPaddingEnabled: true
        blurEnabled: true
        blur: 0.55
        blurMax: 12
        opacity: 1
      }
    }
  }

  Repeater {
    model: root.volumeOn ? [] : [root.layerKey]
    delegate: Canvas {
      id: sharpLayer
      width: Math.max(1, Math.round(root.side * root.sharpScale))
      height: width
      scale: root.side > 0 ? root.side / width : 1
      transformOrigin: Item.TopLeft
      smooth: true
      renderTarget: Canvas.Image
      renderStrategy: Canvas.Threaded
      visible: root.painting

      property real inFlightSince: 0
      // When this frame's replay finished and its commands went to the
      // canvas thread: the start of its raster.
      property real jsDoneAt: 0
      property bool pending: false

      Component.onCompleted: root.canvas = sharpLayer
      Component.onDestruction: if (root.canvas === sharpLayer) root.canvas = null

      onPaint: {
        var ctx = getContext("2d")
        if (!root.painting || root.side <= 0) {
          ctx.reset()
          return
        }
        var ops = root.currentOps(root.side)
        var started = Date.now()
        Painter.paint(ctx, root.side, ops, root.paintPalette, width / root.side)
        sharpLayer.jsDoneAt = Date.now()
        root.noteReplay(sharpLayer.jsDoneAt - started)
      }
      onPainted: root.layerPainted(sharpLayer)

      onAvailableChanged: {
        inFlightSince = 0
        if (available) root.repaint()
      }
    }
  }

  Connections {
    target: FaceChrome
    function onRevisionChanged() { root.repaint() }
  }

  onPaintPaletteChanged: root.repaint()
}
