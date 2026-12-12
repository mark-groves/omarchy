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

    Behavior on text {
      enabled: root.animate && root.visible && !Style.reduceMotion
      SequentialAnimation {
        NumberAnimation { target: label; property: "opacity"; to: 0; duration: Style.duration(60); easing.type: Easing.OutCubic }
        PropertyAction {}
        NumberAnimation { target: label; property: "opacity"; to: 1; duration: Style.duration(120); easing.type: Easing.OutCubic }
      }
    }
  }
}
