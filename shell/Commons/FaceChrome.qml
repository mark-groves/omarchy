pragma Singleton
import QtQuick
import Quickshell.Io
import qs.Commons

// Load the paint module once for polkit and lock. A volume module supplies
// timing and a local texture. The shell owns all rendering code. The value
// API below also handles plugins that return paths for the canvas.
//
// The plugin is handed nothing. Not an Item, not a window, not a drawing
// context, not a QtObject belonging to the shell, not even the theme. It
// receives four values and returns numbers.
//
// That is the whole isolation story, and it is narrow on purpose. Measured on
// Quickshell 0.3.1 / Qt 6.11.2, every softer boundary leaks: a plugin Item
// under a credential surface reaches the password field; a Loader reaches it
// even when it loads a non-Item QtObject, because the loader still injects a
// scope `parent`; a detached Item used as a ShaderEffectSource reaches it,
// because being a source attaches the host window; and a 2D context reaches it
// through `ctx.canvas`. Only numbers can safely cross.
//
// Known residual: the module is evaluated in the shell's JS engine, so it can
// see the `Qt` namespace and it is not preempted. A hostile plugin cannot read
// the password field, but it could spin and stall the shell. Moving evaluation
// to a WorkerScript would fix that at the cost of an async frame path.
QtObject {
  id: root

  // file:// URL of the plugin's entry point, resolved by the host registry.
  property string sourceUrl: ""

  // A module can opt in to the host's volume renderer with a number.
  // Only a fixed local sibling is sampled. Never resolve a plugin shader,
  // QML file or arbitrary URL on a credential surface.
  readonly property string volumeUrl: api && api.volumeVersion === 1 && sourceUrl.startsWith("file://")
    ? sourceUrl.substring(0, sourceUrl.lastIndexOf("/") + 1) + "volume.png" : ""
  property int volumeMode: 0

  // Logical side of the face card on every surface (lock and polkit), before
  // Style.space scaling.
  readonly property int cardSide: 220

  // The op level this host paints: 2 adds glow, additive blending and roles
  // 3..5 (FaceCardPainter.js); 3 paints the card on a dark glass panel with
  // every role resolved against it (FaceTheme.glass), so a plugin can design
  // for lit-on-dark on any theme. Handed to the plugin as a plain number so
  // it can degrade on an older host.
  readonly property int opLevel: 3

  // The quality level the next face card starts at (FaceChromeCanvas). It
  // is a property of this machine and this plugin: each showing reads it as
  // it begins, keeps it to the end, and leaves here the level its own frames
  // call for. A new plugin starts again at full quality.
  property int qualityLevel: 0

  property var api: null
  property string failure: ""
  property int revision: 0

  readonly property bool ready: api !== null

  onSourceUrlChanged: {
    api = null
    failure = ""
    qualityLevel = 0
    // Surfaces holding a result re-check on revision. A cleared source never
    // loads or rejects, so this is the only revision it will emit.
    revision++
    if (sourceUrl === "") pluginFile.path = ""
    else pluginFile.path = root.pathFor(sourceUrl)
  }

  // Discovery matches PolkitModel.resolveChromeSlot("face"): an enabled
  // third-party plugin with a `polkitFace` entry, whatever its kinds, lowest
  // id wins. The registry is only read here, never retained.
  function slotFromRegistry(registry) {
    if (!registry || !registry.installedPlugins) return null
    var plugins = registry.installedPlugins
    var eligible = []
    var id
    for (id in plugins) {
      var manifest = plugins[id]
      if (!manifest || typeof manifest !== "object") continue
      if (manifest.__isFirstParty) continue
      if (!manifest.entryPoints || typeof manifest.entryPoints.polkitFace !== "string") continue
      if (!manifest.entryPoints.polkitFace) continue
      if (typeof registry.isEnabled !== "function" || !registry.isEnabled(id)) continue
      var url = typeof registry.entryPointUrl === "function" ? registry.entryPointUrl(manifest, "polkitFace") : ""
      if (!url) continue
      eligible.push({ id: id, url: url })
    }
    if (!eligible.length) return null
    eligible.sort(function(a, b) {
      if (a.id < b.id) return -1
      if (a.id > b.id) return 1
      return 0
    })
    return eligible[0]
  }

  function urlFromRegistry(registry) {
    var slot = root.slotFromRegistry(registry)
    return slot ? slot.url : ""
  }

  // Point the shared loader at the installed face chrome plugin. The shell
  // calls this as the registry changes, so the lock does not wait for a polkit
  // prompt to have resolved a slot.
  function bindFromRegistry(registry) {
    var slot = root.slotFromRegistry(registry)
    var config = slot && registry.shellConfigProvider ? registry.shellConfigProvider() : null
    var entries = config && Array.isArray(config.plugins) ? config.plugins : []
    var entry = entries.find(e => e && e.id === slot.id)
    var style = entry && entry.style
    root.volumeMode = style === "radar" ? 1 : style === "holo" ? 2 : 0
    root.sourceUrl = slot ? slot.url : ""
  }

  function pathFor(url) {
    var s = String(url || "")
    if (s.indexOf("file://") === 0) s = s.substring(7)
    try {
      return decodeURIComponent(s)
    } catch (e) {
      return s
    }
  }

  function install(text) {
    var src = String(text || "")
    if (src.length === 0) {
      root.reject("empty")
      return
    }

    // `.pragma library` is a QML directive, not JavaScript, so it has to go
    // before the module is evaluated as a plain function body.
    src = src.replace(/^\s*\.pragma\s+library\s*$/m, "")

    var built = null
    try {
      // Function, not eval: the module body cannot capture anything local to
      // this file, so it has no path to `root`, the FileView, or the registry.
      // qmllint disable literal-constructor
      var factory = new Function(
        src + "\nreturn { frame: typeof frame === 'function' ? frame : null,"
        + " volumeVersion: typeof volumeVersion === 'number' ? volumeVersion : 0,"
        + " holdMs: typeof holdMs === 'function' ? holdMs : null,"
        + " scanMs: typeof scanMs === 'function' ? scanMs : null,"
        + " resultMs: typeof resultMs === 'function' ? resultMs : null };")
      // qmllint enable literal-constructor
      built = factory()
    } catch (e) {
      root.reject("did not evaluate: " + e)
      return
    }

    if (!built || !built.frame || !built.holdMs) {
      root.reject("does not export frame() and holdMs()")
      return
    }

    root.api = built
    root.failure = ""
    root.revision++
    console.log("face chrome loaded:", root.sourceUrl)
  }

  function reject(why) {
    root.api = null
    root.failure = why
    root.revision++
    console.warn("face chrome rejected,", why + ":", root.sourceUrl)
  }

  // One frame of draw ops, or an empty list. A plugin that throws is dropped
  // rather than retried every repaint, so a broken plugin degrades to the
  // first-party glyph instead of spamming the journal at 60 Hz.
  function frame(size, state, clock, elapsed) {
    if (!root.api) return []
    try {
      var spec = { state: state, clock: clock, elapsed: elapsed, host: root.opLevel }
      var beat = root.resultMs(state)
      // resultMs() drops a plugin that throws; stop here so the real cause stays in `failure`.
      if (!root.api) return []
      if (beat > 0) spec.resultMs = beat
      var ops = root.api.frame(size, spec)
      return ops && ops.length !== undefined ? ops : []
    } catch (e) {
      root.reject("threw while painting: " + e)
      return []
    }
  }

  // Optional: how much of the scanning sequence (typically its boot) a
  // surface should have presented before it moves on to a result, so a fast
  // match never cuts into a card that is still drawing itself on. Clamped like holdMs; a
  // plugin without it gets no minimum.
  function scanMs() {
    if (!root.api || !root.api.scanMs || Style.reduceMotion) return 0
    var ms = 0
    try {
      ms = Number(root.api.scanMs())
    } catch (e) {
      root.reject("threw while reporting scan timing: " + e)
      return 0
    }
    if (!isFinite(ms) || ms <= 0) return 0
    return Math.min(ms, 3000)
  }

  // Optional: a short beat for a result. A plugin that exports resultMs()
  // plays its result in that many ms when the spec carries it, so the host
  // asks for it on every result frame and holds the result that long. Clamped
  // like holdMs; 0 means the plugin's full-length result.
  function resultMs(state) {
    if (!root.api || !root.api.resultMs) return 0
    var ms = 0
    try {
      ms = Number(root.api.resultMs(state))
    } catch (e) {
      root.reject("threw while reporting result timing: " + e)
      return 0
    }
    if (!isFinite(ms) || ms <= 0) return 0
    return Math.min(ms, 2000)
  }

  // How long the host holds a result before tearing the card down: the
  // plugin's short beat when it has one, else its full result. Clamped: the
  // plugin declares its own timing, but it does not get to pin a credential
  // dialog open.
  function holdMs(state) {
    if (!root.api) return 0
    var ms = 0
    try {
      ms = Number(root.api.holdMs(state))
    } catch (e) {
      root.reject("threw while reporting timing: " + e)
      return 0
    }
    if (!isFinite(ms) || ms <= 0) return 0
    var held = Math.min(ms, 2000)
    var beat = root.resultMs(state)
    return beat > 0 ? Math.min(beat, held) : held
  }

  property FileView pluginFile: FileView {
    id: pluginFile
    path: ""
    watchChanges: true
    printErrors: false
    onLoaded: root.install(text())
    onLoadFailed: root.reject("unreadable")
    onFileChanged: reload()
  }
}
