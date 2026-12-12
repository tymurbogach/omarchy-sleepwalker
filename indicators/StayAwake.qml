import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

BarIndicator {
  id: root

  readonly property var sleepService: bar?.shell?.serviceFor("io.github.tymurbogach.sleepwalker")

  // Screensaver picker bundled in this plugin, resolved relative to this file.
  readonly property string rainCli: decodeURIComponent(String(Qt.resolvedUrl("../bin/omarchy-rain-mode")).replace(/^file:\/\//, ""))

  property string rainMode: ""
  property var rainModes: []
  property bool rainMenuOpen: false
  property string rainError: ""

  active: sleepService ? sleepService.stayAwake : false
  activeText: ""
  inactiveText: ""
  activeTooltipText: "Allow Idle Lock & Screensaver. Right-click: screensaver."
  inactiveTooltipText: "Stay Awake. Right-click: screensaver."

  function toggle() {
    if (root.sleepService) root.sleepService.toggleIndicator("idle")
  }

  // Called by PopupCard on outside-click dismissal. Flipping the source
  // property keeps the open binding intact (assigning popup.open directly
  // would break it and the menu would never reopen).
  function close() {
    root.rainMenuOpen = false
  }

  function refreshRain() {
    console.log("Sleepwalker: rain menu opened, cli:", root.rainCli)
    rainError = ""
    if (!rainProc.running) rainProc.running = true
  }

  function useRain(which) {
    root.rainError = ""
    if (useProc.running) return
    useProc.command = [root.rainCli, "use", which]
    useProc.running = true
  }

  // Detached: the preview outlives the popup and a shell reload.
  function playRain(which) {
    root.rainMenuOpen = false
    Quickshell.execDetached([root.rainCli, "play", which])
  }

  Process {
    id: rainProc
    command: [root.rainCli, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").trim().split("\n")
        root.rainMode = lines[0] || ""
        root.rainModes = lines.length > 1 ? lines[1].split(" ") : []
      }
    }
    onExited: function(code) {
      if (code !== 0) { root.rainMode = ""; root.rainModes = []; root.rainError = "Cannot read the screensaver" }
    }
  }

  Process {
    id: useProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: if (String(text || "").trim()) console.warn("Sleepwalker: screensaver switch:", String(text).trim().slice(-200))
    }
    onExited: function(code) {
      if (code !== 0) root.rainError = "Could not change the screensaver"
      else root.refreshRain()
    }
  }

  // One screensaver: the label picks it, the play button shows it now.
  component RainRow: Item {
    id: row

    property string mode: ""
    property string label: ""

    visible: root.rainModes.indexOf(mode) >= 0
    width: parent.width
    height: Math.max(rowText.implicitHeight, playButton.height)

    Text {
      id: rowText
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: parent.left
      anchors.right: playButton.left
      elide: Text.ElideRight
      text: (root.rainMode === row.mode ? "● " : "○ ") + row.label
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
    }

    MouseArea {
      anchors.left: parent.left
      anchors.right: playButton.left
      anchors.top: parent.top
      anchors.bottom: parent.bottom
      cursorShape: Qt.PointingHandCursor
      onClicked: root.useRain(row.mode)
    }

    PanelActionButton {
      id: playButton
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      iconText: "\uF04B"
      foreground: root.foreground
      fontFamily: root.fontFamily
      bordered: true
      onClicked: root.playRain(row.mode)
    }
  }

  onPressed: function(button) {
    if (button === Qt.RightButton) {
      root.rainMenuOpen = !root.rainMenuOpen
      if (root.rainMenuOpen) root.refreshRain()
    } else if (button === Qt.LeftButton) {
      root.toggle()
    }
  }

  PopupCard {
    id: rainMenu
    anchorItem: root
    owner: root
    bar: root.bar
    open: root.rainMenuOpen
    contentWidth: rainMenu.fittedContentWidth(Style.space(280))
    contentHeight: rainMenu.fittedContentHeight(menuColumn.implicitHeight)

    Column {
      id: menuColumn
      anchors.fill: parent
      spacing: Style.space(8)

      Text {
        textFormat: Text.PlainText
        text: "Screensaver"
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        font.bold: true
      }

      RainRow { mode: "default"; label: "Default (Omarchy)" }
      RainRow { mode: "matrix"; label: "Matrix rain (terminal)" }
      RainRow { mode: "gpu"; label: "Matrix rain (GPU)" }

      Text {
        visible: root.rainMode === "" || root.rainError !== ""
        textFormat: Text.PlainText
        text: root.rainError || "Reading current screensaver…"
        color: Qt.darker(root.foreground, 1.4)
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }
}
