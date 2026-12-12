import QtQuick
import qs.Commons
import qs.Commons as Commons

// V1 uses the shell's own shader and a fixed-size distance field. Never
// instantiate plugin QML or bind a plugin-supplied shader on this surface.
ShaderEffect {
  id: root
  readonly property bool available: field.status === Image.Ready && status !== ShaderEffect.Error

  property color accent: Commons.Color.polkit.accent
  property color errorColor: Commons.Color.polkit.textError
  property real seconds: -1 // Unlit first pose while waiting for a request.
  property real result: 0 // Elapsed seconds, positive on match and negative on miss.
  readonly property real mode: FaceChrome.volumeMode
  readonly property var volume: Image {
    id: field
    visible: false
    source: root.GraphicsInfo.api === GraphicsInfo.Software ? "" : FaceChrome.volumeUrl
    sourceSize: Qt.size(1536, 2048)
    asynchronous: true
  }

  fragmentShader: Qt.resolvedUrl("scan.frag.qsb")
}
