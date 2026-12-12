import QtQuick
import qs.Commons

// Keep a single line of space even for an empty hint. Swap at zero opacity
// so two different instructions never occupy the same pixels.
Item {
  id: root
  property string text: ""
  property color color: "white"
  property font font
  property real lineOpacity: 1
  property bool animate: true

  readonly property bool fade: root.animate && root.visible && !Style.reduceMotion
  readonly property int fadeOutMs: Style.duration(60)

  implicitHeight: Math.ceil(metrics.height)
  implicitWidth: label.implicitWidth
  opacity: root.lineOpacity

  FontMetrics { id: metrics; font: root.font }

  Text {
    id: label
    anchors.fill: parent
    textFormat: Text.PlainText
    font: root.font
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
    elide: Text.ElideRight
    text: root.text
    color: root.color

    // Switch ink at the same instant as the text, after the hint fades.
    Behavior on color {
      enabled: root.fade
      SequentialAnimation {
        PauseAnimation { duration: root.fadeOutMs }
        PropertyAction {}
      }
    }

    Behavior on text {
      enabled: root.fade
      SequentialAnimation {
        NumberAnimation { target: label; property: "opacity"; to: 0; duration: root.fadeOutMs; easing.type: Easing.OutCubic }
        PropertyAction {}
        NumberAnimation { target: label; property: "opacity"; to: 1; duration: Style.duration(120); easing.type: Easing.OutCubic }
      }
    }
  }
}
