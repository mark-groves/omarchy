import QtQuick
import qs.Commons
import "../../../../shell/Ui" as Ui

// A hidden window is a surface that is not presenting: Qt keeps ticking
// animations on its own timer, but nothing is swapped. That is the lock
// surface after resume, before the compositor asks for a frame.
Window {
  id: win
  width: 160
  height: 160
  visible: false

  property int playedCount: 0
  property double shownAt: 0
  property double playedAt: 0

  function report(phase) {
    console.log("RESULT " + phase
      + " ticks=" + card.animationTicks
      + " swaps=" + card.presentedSwaps
      + " elapsed=" + Math.round(card.elapsed)
      + " played=" + win.playedCount
      + " afterShowMs=" + (win.playedAt > 0 ? Math.round(win.playedAt - win.shownAt) : -1))
  }

  Ui.FaceChromeCanvas {
    id: card
    anchors.fill: parent
    cardState: "recognized"
    active: true
    onResultPlayed: {
      win.playedCount += 1
      win.playedAt = Date.now()
    }
  }

  Timer {
    interval: 700
    running: true
    onTriggered: {
      win.report("frozen")
      win.shownAt = Date.now()
      win.visible = true
      presented.start()
    }
  }

  Timer {
    id: presented
    interval: 1200
    onTriggered: {
      win.report("presented")
      card.active = false
      win.playedAt = 0
      win.shownAt = Date.now()
      card.playbackEpoch += 1
      inactive.start()
    }
  }

  Timer {
    id: inactive
    interval: 700
    onTriggered: {
      win.report("inactive")
      if (!card.gpuEffects) {
        console.log("RESULT software")
        Qt.quit()
        return
      }
      // A tiny PPM stands in for the field. The shell's shader and swap
      // handling are real. No plugin checkout is needed to test either.
      FaceChrome.volumeUrl = "data:image/x-portable-pixmap," + encodeURIComponent("P3\n1 1\n255\n128 128 128\n")
      if (card.volumeOn) win.startVolume()
    }
  }

  Connections {
    target: card
    function onVolumeOnChanged() { if (card.volumeOn) win.startVolume() }
  }

  function startVolume() {
    if (card.active) return
    Style.reduceMotion = true
    FaceChrome.frameCalls = 0
    win.shownAt = Date.now()
    card.active = true
    card.playbackEpoch++
    volumeDone.start()
  }

  Timer {
    id: volumeDone
    interval: 1100
    onTriggered: {
      win.report("volume")
      console.log("RESULT layers frames=" + FaceChrome.frameCalls
        + " raster=" + Number(!!card.canvas || card.glowOn))
      Style.reduceMotion = false
      win.checkHandoff("recognized", 1542)
    }
  }

  // In polkit the lane can publish its next epoch before the canvas
  // receives the verdict. Exercise the host clock in that exact order.
  function checkHandoff(result, scanMs) {
    card.cardState = "scanning"
    card.advanceArt(card.artWallMs + scanMs)
    card.playbackEpoch++
    card.cardState = result
    Qt.callLater(() => {
      console.log("RESULT " + result + " origin=" + Math.round(card.artClock - card.artElapsed))
      if (result === "recognized") win.checkHandoff("notRecognized", 737)
      else {
        // An epoch alone is still a real scan restart after resume.
        card.cardState = "scanning"
        card.advanceArt(card.artWallMs + 4000)
        card.playbackEpoch++
        Qt.callLater(() => {
          console.log("RESULT restart clock=" + Math.round(card.artClock))
          Qt.quit()
        })
      }
    })
  }

  Timer {
    running: true
    interval: 8000
    onTriggered: {
      console.log("volume renderer did not start")
      Qt.exit(1)
    }
  }
}
