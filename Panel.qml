import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "nihal.omasaver"
  ipcTarget: "nihal.omasaver"
  manageIpc: true

  property var anchorItem: null
  property var hostWidget: null

  property string inputText: "NIHAL"
  property string fontStyle: "large"
  property string subtitleText: ""
  property string currentEffect: "matrix"
  property string previewText: Model.generateAscii(inputText, fontStyle, subtitleText)
  property bool isCustomActive: false
  property string dynamicMode: "off"

  function updatePreview() {
    root.previewText = Model.generateAscii(root.inputText, root.fontStyle, root.subtitleText)
  }

  function syncClockPreview() {
    var t = new Date()
    var h = String(t.getHours()).padStart(2, "0")
    var m = String(t.getMinutes()).padStart(2, "0")
    var timeStr = h + ":" + m
    if (root.inputText !== timeStr) {
      root.inputText = timeStr
      root.updatePreview()
    }
  }

  function open() {
    root.controller.show()
    if (root.dynamicMode === "clock") {
      root.syncClockPreview()
    }
    brandingFile.reload()
    defaultLogoFile.reload()
  }

  function close() {
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.hostWidget || root, direction)
    return false
  }

  readonly property string homeDir: Quickshell.env("HOME") || ""

  // Resolve the plugin's bundled CLI script cleanly regardless of install location
  readonly property string pluginBin: {
    var resolved = decodeURIComponent(String(Qt.resolvedUrl("bin/omasaver") || "")).replace(/^file:\/\//, "")
    if (resolved && resolved.indexOf("bin/omasaver") !== -1) return resolved
    return root.homeDir ? root.homeDir + "/.config/omarchy/plugins/nihal.omasaver/bin/omasaver" : ""
  }

  property bool _symlinkChecked: false

  function ensureCliSymlink() {
    if (root._symlinkChecked || !root.bar || !root.homeDir || !root.pluginBin) return
    root._symlinkChecked = true
    // Auto-symlink omasaver to ~/.local/bin so the CLI is immediately available in terminal without overwriting existing files/symlinks
    var localDir = root.homeDir + "/.local/bin"
    var localBin = localDir + "/omasaver"
    var qDir = Commons.Util.shellQuote(localDir)
    var qPlugin = Commons.Util.shellQuote(root.pluginBin)
    var qLocal = Commons.Util.shellQuote(localBin)
    root.bar.run(
      "mkdir -p " + qDir + " && " +
      "{ [ -f " + qPlugin + " ] && chmod +x " + qPlugin + " 2>/dev/null || true; } && " +
      "{ [ -x " + qPlugin + " ] && [ ! -e " + qLocal + " ] && [ ! -L " + qLocal + " ] && ln -s " + qPlugin + " " + qLocal + " 2>/dev/null || true; }"
    )
  }

  onBarChanged: ensureCliSymlink()
  Component.onCompleted: ensureCliSymlink()

  function formatArgs(args) {
    var out = []
    for (var i = 0; i < args.length; i++) {
      out.push(Commons.Util.shellQuote(String(args[i])))
    }
    return out.join(" ")
  }

  function runOmasaverSequence(commandArgLists) {
    if (!root.bar || !commandArgLists || commandArgLists.length === 0) return
    var localBin = root.homeDir ? root.homeDir + "/.local/bin/omasaver" : ""
    var qPlugin = root.pluginBin ? Commons.Util.shellQuote(root.pluginBin) : "''"
    var qLocal = localBin ? Commons.Util.shellQuote(localBin) : "''"
    var resolver =
      "if [ -n " + qPlugin + " ] && [ -f " + qPlugin + " ]; then run_oma() { bash " + qPlugin + " \"$@\"; }; " +
      "elif [ -n " + qLocal + " ] && [ -x " + qLocal + " ]; then run_oma() { " + qLocal + " \"$@\"; }; " +
      "else run_oma() { omasaver \"$@\"; }; fi"
    var calls = []
    for (var i = 0; i < commandArgLists.length; i++) {
      calls.push("run_oma " + formatArgs(commandArgLists[i]))
    }
    root.bar.run(resolver + "; " + calls.join(" && "))
    reloadStatusTimer.restart()
  }

  function runOmasaver(args) {
    runOmasaverSequence([args])
  }

  function cleanSingleLine(val, maxLen) {
    return String(val || "").replace(/[\r\n\t]+/g, " ").replace(/ {2,}/g, " ").trim().toUpperCase().slice(0, maxLen)
  }

  function applyCustomText() {
    var maxL = root.fontStyle === "compact" ? 14 : 7
    var txt = root.cleanSingleLine(inputText, maxL)
    if (!txt) return
    var sub = root.cleanSingleLine(subtitleText, 20)
    root.dynamicMode = "off"
    root.inputText = txt
    root.subtitleText = sub
    root.updatePreview()
    var setArgs = ["set", "--font", root.fontStyle]
    if (sub.length > 0) {
      setArgs.push("--subtitle", sub)
    }
    setArgs.push("--", txt)
    root.runOmasaver(setArgs)
  }

  function resetToDefault() {
    root.dynamicMode = "off"
    root.fontStyle = "large"
    root.subtitleText = ""
    root.inputText = "OMARCHY"
    root.updatePreview()
    root.runOmasaver(["reset"])
  }

  function testDrive() {
    if (root.opened) root.close()
    var maxL = root.fontStyle === "compact" ? 14 : 7
    var txt = root.cleanSingleLine(inputText, maxL)
    var sub = root.cleanSingleLine(subtitleText, 20)
    if (root.dynamicMode === "off" && txt) {
      var setArgs = ["set", "--font", root.fontStyle]
      if (sub.length > 0) {
        setArgs.push("--subtitle", sub)
      }
      setArgs.push("--", txt)
      root.runOmasaverSequence([setArgs, ["test", currentEffect]])
    } else {
      root.runOmasaver(["test", currentEffect])
    }
  }

  function launchScreensaver() {
    if (root.opened) root.close()
    root.runOmasaver(["run"])
  }

  FileView {
    id: hostnameFile
    path: "/etc/hostname"
    printErrors: false
  }

  function getHostname() {
    var raw = (hostnameFile.text() || "").trim().split(".")[0].toUpperCase()
    return raw.slice(0, 7) || "HOST"
  }

  Timer {
    id: clockTimer
    interval: 5000
    repeat: true
    running: root.dynamicMode === "clock" && root.opened
    onTriggered: root.syncClockPreview()
  }

  Timer {
    id: reloadStatusTimer
    interval: 400
    repeat: false
    onTriggered: {
      brandingFile.reload()
      defaultLogoFile.reload()
    }
  }

  function refreshBrandingStatus() {
    var current = (brandingFile.text() || "").trim()
    if (!current) {
      root.isCustomActive = false
      return
    }
    var stock = (defaultLogoFile.text() || "").trim()
    root.isCustomActive = stock ? (current !== stock) : true
  }

  FileView {
    id: defaultLogoFile
    path: "/usr/share/omarchy/logo.txt"
    printErrors: false
    onLoaded: root.refreshBrandingStatus()
  }

  FileView {
    id: brandingFile
    path: root.homeDir ? (root.homeDir + "/.config/omarchy/branding/screensaver.txt") : ""
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.refreshBrandingStatus()
    onLoadFailed: root.isCustomActive = false
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.hostWidget || root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(520))
    contentHeight: panel.fittedContentHeight(mainColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: inputField.activeFocus || subtitleField.activeFocus || effectDropdown.popupOpen
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: mainColumn
        width: parent.width
        spacing: Style.space(12)
        topPadding: Style.space(4)
        bottomPadding: Style.space(4)

        // Hero Header
        PanelHero {
          title: "Omasaver"
          meta: root.isCustomActive ? "Active: Custom Screensaver" : "Active: Default Omarchy Logo"
          detail: root.isCustomActive ? "Custom" : "Default"
          iconComponent: Component {
            Text {
              text: "󱄄"
              font.family: Style.font.family
              font.pixelSize: Style.font.display
              color: root.barForeground
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Section: Font Style & Text Input
        Column {
          width: parent.width
          spacing: Style.space(8)

          // Font Style Selector Toggle
          Column {
            width: parent.width
            spacing: Style.space(4)

            Text {
              text: "Font Style & Size:"
              color: root.barForeground
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              Button {
                text: "󰬚 Large (8-row, 1-7 chars)"
                width: (parent.width - Style.space(8)) / 2
                bordered: true
                selected: root.fontStyle === "large"
                accent: Commons.Color.accent
                tooltipText: "Authentic Omarchy 8-row curved font (up to 7 characters)"
                onClicked: {
                  root.fontStyle = "large"
                  if (root.inputText.length > 7) {
                    root.inputText = root.inputText.slice(0, 7)
                  }
                  root.updatePreview()
                }
              }

              Button {
                text: "󰬛 Compact (5-row, 1-14 chars)"
                width: (parent.width - Style.space(8)) / 2
                bordered: true
                selected: root.fontStyle === "compact"
                accent: Commons.Color.accent
                tooltipText: "Compact 5-row font for longer names & words (up to 14 characters)"
                onClicked: {
                  root.fontStyle = "compact"
                  root.updatePreview()
                }
              }
            }
          }

          // Main text input
          Column {
            width: parent.width
            spacing: Style.space(4)

            Row {
              width: parent.width

              Text {
                text: "Screensaver Text / Name:"
                color: root.barForeground
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                width: parent.width - counterLabel.implicitWidth
              }

              Text {
                id: counterLabel
                readonly property int maxChars: root.fontStyle === "compact" ? 14 : 7
                text: root.inputText.length + " / " + maxChars + " max"
                color: root.inputText.length >= maxChars ? Commons.Color.accent : Qt.rgba(1, 1, 1, 0.45)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              TextField {
                id: inputField
                width: parent.width - applyBtn.width - Style.space(8)
                maximumLength: root.fontStyle === "compact" ? 14 : 7
                placeholderText: root.fontStyle === "compact" ? "1-14 chars (e.g. SHAIK NIHAL, DEVELOPER)" : "1-7 chars (e.g. NIHAL, OMARCHY)"
                Component.onCompleted: text = root.inputText
                Connections {
                  target: root
                  function onInputTextChanged() {
                    if (inputField.text !== root.inputText) {
                      inputField.text = root.inputText
                    }
                  }
                }
                Keys.onEscapePressed: function(event) {
                  keyCatcher.forceActiveFocus()
                  event.accepted = true
                }
                onTextEdited: {
                  root.dynamicMode = "off"
                  var maxL = root.fontStyle === "compact" ? 14 : 7
                  var clean = text.replace(/[\r\n\t]+/g, " ").toUpperCase().slice(0, maxL)
                  var pos = cursorPosition
                  if (text !== clean) {
                    text = clean
                    cursorPosition = Math.min(pos, clean.length)
                  }
                  root.inputText = clean
                  root.updatePreview()
                }
                onAccepted: root.applyCustomText()
              }

              Button {
                id: applyBtn
                text: "Apply"
                bordered: true
                accent: Commons.Color.accent
                onClicked: root.applyCustomText()
              }
            }
          }

          // Subtitle / Tagline input
          Column {
            width: parent.width
            spacing: Style.space(4)

            Row {
              width: parent.width

              Text {
                text: "Subtitle / Tagline (Optional):"
                color: root.barForeground
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                width: parent.width - subCounter.implicitWidth
              }

              Text {
                id: subCounter
                text: root.subtitleText.length + " / 20 max"
                color: root.subtitleText.length >= 20 ? Commons.Color.accent : Qt.rgba(1, 1, 1, 0.45)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }

            TextField {
              id: subtitleField
              width: parent.width
              maximumLength: 20
              placeholderText: "e.g. DO NOT TOUCH, ARCH LINUX, DEV"
              Component.onCompleted: text = root.subtitleText
              Connections {
                target: root
                function onSubtitleTextChanged() {
                  if (subtitleField.text !== root.subtitleText) {
                    subtitleField.text = root.subtitleText
                  }
                }
              }
              Keys.onEscapePressed: function(event) {
                keyCatcher.forceActiveFocus()
                event.accepted = true
              }
              onTextEdited: {
                var clean = text.replace(/[\r\n\t]+/g, " ").toUpperCase().slice(0, 20)
                var pos = cursorPosition
                if (text !== clean) {
                  text = clean
                  cursorPosition = Math.min(pos, clean.length)
                }
                root.subtitleText = clean
                root.updatePreview()
              }
              onAccepted: root.applyCustomText()
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Section: Dynamic Mode
        Column {
          width: parent.width
          spacing: Style.space(6)

          Text {
            text: "⏱ Dynamic Mode:"
            color: root.barForeground
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Text {
            text: "Live Clock, Username, or Hostname — updates automatically"
            color: Qt.rgba(1, 1, 1, 0.5)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            Button {
              text: "🕐 Clock"
              width: (parent.width - Style.space(24)) / 4
              bordered: true
              selected: root.dynamicMode === "clock"
              accent: Commons.Color.accent
              tooltipText: "Live clock (updates every minute)"
              onClicked: {
                root.dynamicMode = "clock"
                root.fontStyle = "large"
                root.subtitleText = ""
                root.syncClockPreview()
                root.runOmasaver(["dynamic", "clock"])
              }
            }

            Button {
              text: "👤 User"
              width: (parent.width - Style.space(24)) / 4
              bordered: true
              selected: root.dynamicMode === "user"
              accent: Commons.Color.accent
              tooltipText: "Display system username"
              onClicked: {
                root.dynamicMode = "user"
                root.fontStyle = "large"
                root.subtitleText = ""
                var uname = (Quickshell.env("USER") || "").trim().toUpperCase().slice(0, 7) || "USER"
                root.inputText = uname
                root.updatePreview()
                root.runOmasaver(["dynamic", "user"])
              }
            }

            Button {
              text: "🖥 Host"
              width: (parent.width - Style.space(24)) / 4
              bordered: true
              selected: root.dynamicMode === "host"
              accent: Commons.Color.accent
              tooltipText: "Display system hostname"
              onClicked: {
                root.dynamicMode = "host"
                root.fontStyle = "large"
                root.subtitleText = ""
                var h = root.getHostname()
                root.inputText = h
                root.updatePreview()
                root.runOmasaver(["dynamic", "host"])
              }
            }

            Button {
              text: "✕ Stop"
              width: (parent.width - Style.space(24)) / 4
              bordered: true
              selected: root.dynamicMode === "off"
              tooltipText: "Stop live dynamic mode"
              onClicked: {
                root.dynamicMode = "off"
                root.runOmasaver(["dynamic", "stop"])
              }
            }
          }

          // Dynamic status indicator
          Text {
            visible: root.dynamicMode !== "off"
            text: {
              if (root.dynamicMode === "clock") return "● Live Clock active — screensaver updates every minute (" + root.inputText + ")"
              if (root.dynamicMode === "user")  return "● Username mode active (" + root.inputText + ")"
              if (root.dynamicMode === "host")  return "● Hostname mode active (" + root.inputText + ")"
              return ""
            }
            color: Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            width: parent.width
          }
        }

        // Section: Live Signature ASCII Preview
        Column {
          width: parent.width
          spacing: Style.space(4)

          Text {
            text: "Live Signature Preview (Official Omarchy Font):"
            color: root.barForeground
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Rectangle {
            id: previewBox
            width: parent.width
            implicitHeight: previewFlick.implicitHeight + Style.space(16)
            color: Qt.rgba(0, 0, 0, 0.45)
            border.color: Qt.rgba(1, 1, 1, 0.15)
            border.width: 1
            radius: Style.cornerRadius

            readonly property int previewCols: root.previewText ? (root.previewText.split("\n")[0] || "").length : 0
            readonly property real autoFontSize: {
              if (previewCols <= 0) return Style.space(9)
              var w = previewBox.width > 0 ? previewBox.width : Style.space(520)
              var avail = w - Style.space(24)
              var needed = avail / (previewCols * 0.61)
              return Math.max(7.0, Math.min(Style.space(11), Math.floor(needed * 10) / 10))
            }

            Flickable {
              id: previewFlick
              anchors.fill: parent
              anchors.margins: Style.space(8)
              implicitHeight: previewTextItem.implicitHeight + (scrollBarH.visible ? scrollBarH.height : 0)
              contentWidth: Math.max(width, previewTextItem.implicitWidth)
              contentHeight: previewTextItem.implicitHeight
              clip: true
              boundsBehavior: Flickable.StopAtBounds
              flickableDirection: Flickable.HorizontalAndVerticalFlick

              ScrollBar.horizontal: ScrollBar {
                id: scrollBarH
                policy: previewTextItem.implicitWidth > previewFlick.width ? ScrollBar.AlwaysOn : ScrollBar.AsNeeded
              }

              Text {
                id: previewTextItem
                text: root.previewText || "TYPE TEXT ABOVE TO PREVIEW"
                color: Commons.Color.accent
                font.family: "JetBrainsMono Nerd Font, monospace"
                font.pixelSize: previewBox.autoFontSize
                lineHeight: 0.95
              }
            }
          }
        }

        // Section: Effect Selector
        Column {
          width: parent.width
          spacing: Style.space(6)

          Text {
            text: "Animation Effect for Live Test:"
            color: root.barForeground
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Dropdown {
            id: effectDropdown
            width: parent.width
            options: [
              { value: "matrix", label: "Matrix Rain (Digital Rain)" },
              { value: "decrypt", label: "Decryption (Scramble Crack)" },
              { value: "fireworks", label: "Fireworks (Exploding Sparks)" },
              { value: "rain", label: "Rain (Falling Drops)" },
              { value: "beams", label: "Beams (Searchlight Lasers)" },
              { value: "burn", label: "Burn (Wall of Fire)" },
              { value: "laseretch", label: "Laser Etch (Engraving)" },
              { value: "blackhole", label: "Black Hole (Singularity Burst)" },
              { value: "colorshift", label: "Color Shift (Chromatic RGB)" },
              { value: "bubbles", label: "Bubbles (Soap Bubbles)" },
              { value: "print", label: "Typewriter (Mechanical Print)" },
              { value: "random", label: "Random (Cycles all 24 effects)" }
            ]
            value: root.currentEffect
            onChanged: function(val) {
              if (val) root.currentEffect = val
            }
            onValueChanged: {
              if (value) root.currentEffect = value
            }
          }
        }

        PanelSeparator { width: parent.width }

        // Actions: Test Drive, Reset, Launch
        Row {
          width: parent.width
          spacing: Style.space(8)

          Button {
            text: "󰐥 Test Drive"
            width: (parent.width - Style.space(16)) / 3
            bordered: true
            tooltipText: "Preview screensaver in full screen (font size 18, 120 FPS)"
            onClicked: root.testDrive()
          }

          Button {
            text: "󰁯 Reset"
            width: (parent.width - Style.space(16)) / 3
            bordered: true
            tooltipText: "Revert to default Omarchy logo"
            onClicked: root.resetToDefault()
          }

          Button {
            text: "󱄄 Full Screen"
            width: (parent.width - Style.space(16)) / 3
            bordered: true
            accent: Commons.Color.accent
            tooltipText: "Launch full screensaver now"
            onClicked: root.launchScreensaver()
          }
        }
      }
    }
  }
}
