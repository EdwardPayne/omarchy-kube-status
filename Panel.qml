import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "Model.js" as Model

// The details surface. Deliberately small: k9s is already installed and wins
// any fight over listing pods, tailing logs, or exec. This answers "which
// cluster am I on, and is it broadly fine", then hands off.
//
// manageIpc is false because the bar owns this plugin's IPC route and relays
// open/close down from the bar widget.
Panel {
  id: root
  moduleName: "io.github.edwardpayne.kube-status"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  property var service: null

  // Ticks only while the panel is on screen, so "checked 12s ago" stays true
  // without a timer running all session for a label nobody is looking at.
  property double now: 0

  // shownState blanks the numbers while they still describe the cluster we
  // just switched away from; displayContext is the instant kubeconfig value.
  readonly property var state: service ? service.shownState : Model.defaultState()
  readonly property string context: service ? service.displayContext : ""
  readonly property bool isProd: service ? service.isProd : false
  readonly property string health: service ? service.healthLevel : "unknown"

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Same split as the bar: accent marks production, urgent is reserved for
  // something actually being wrong. A name in alarm-red every day of the year
  // stops reading as an alarm.
  readonly property color headlineColor: {
    if (health === "unknown") return dim
    if (health === "bad") return urgent
    return isProd ? Color.accent : foreground
  }

  readonly property string checkedText: {
    var at = service ? service.lastCheckedAt : 0
    if (!at) return "never"
    if (service && service.checking) return "checking…"
    // `now` only advances on the 1s timer, so a check landing just after the
    // panel opens is briefly in the future. Clamped, because relativeTime maps
    // a negative delta to "never" — the opposite of what just happened.
    return Model.relativeTime(Math.max(0, now - at))
  }

  // A blank state means "no answer yet", not "an error nobody named". Without
  // the pending guard, reasonLabel("") paints a red "Unknown error" every time
  // the context changes, for as long as the new cluster takes to answer.
  readonly property bool hasProblem: !root.state.pending && !root.state.ok

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.hostWidget || root, direction)
    return false
  }

  function launchK9s() {
    if (!root.bar) return
    var cmd = root.hostWidget ? root.hostWidget.k9sCommand : "k9s"
    // shellQuote lives on Util, not on bar — plugins/bar/README.md documents
    // it as bar.shellQuote(), which does not exist and silently yields
    // undefined.
    root.bar.run("omarchy-launch-floating-terminal-with-presentation " + Util.shellQuote(cmd))
    root.close()
  }

  onOpenedChanged: {
    if (opened) {
      now = Date.now()
      if (service) service.refresh()
    }
  }

  Timer {
    interval: 1000
    running: root.opened
    repeat: true
    onTriggered: root.now = Date.now()
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.hostWidget || root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(300))
    contentHeight: panel.fittedContentHeight(content.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function (direction) { root.switchPanel(direction) }
      onActivateRequested: root.launchK9s()
      onTextKey: function (t) {
        if (t === "r" || t === "R") { if (root.service) root.service.refresh() }
        // Not "k": PanelKeyCatcher claims h/j/k/l for vim navigation and
        // accepts the event before textKey ever fires.
        else if (t === "o" || t === "O") root.launchK9s()
      }

      Column {
        id: content
        width: parent.width
        spacing: Style.space(10)

        // ------------------------------------------------------- headline

        Column {
          width: parent.width
          spacing: Style.space(2)

          // Context, server, namespace, and pod names are arbitrary external
          // strings. Qt's default AutoText silently promotes anything
          // HTML-looking to rich text, which both garbles the display and lets
          // an <img> tag trigger an outbound fetch — pin every Text that
          // renders one of them to PlainText.
          Text {
            width: parent.width
            textFormat: Text.PlainText
            text: root.context !== "" ? root.context : "No current context"
            color: root.headlineColor
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            font.bold: true
            elide: Text.ElideRight
          }

          Text {
            width: parent.width
            visible: root.isProd
            text: "production"
            color: Color.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }

          Text {
            width: parent.width
            visible: root.state.server !== ""
            textFormat: Text.PlainText
            text: root.state.server
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideMiddle
          }
        }

        PanelSeparator {
          width: parent.width
          foreground: root.foreground
        }

        // ---------------------------------------------------------- rows

        Column {
          width: parent.width
          spacing: Style.space(4)

          Repeater {
            model: [
              { key: "Nodes", value: Model.nodesText(root.state) },
              { key: "Pods", value: Model.podsText(root.state) },
              // "default" is a claim about a cluster; do not make it about one
              // we could not read.
              { key: "Namespace", value: !root.state.ok ? "—" : (root.state.namespace !== "" ? root.state.namespace : "default") },
              { key: "Checked", value: root.checkedText }
            ]

            Item {
              required property var modelData
              width: content.width
              height: Math.max(keyLabel.implicitHeight, valueLabel.implicitHeight)

              Text {
                id: keyLabel
                anchors.left: parent.left
                text: parent.modelData.key
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Text {
                id: valueLabel
                anchors.right: parent.right
                width: parent.width - keyLabel.implicitWidth - Style.space(12)
                horizontalAlignment: Text.AlignRight
                textFormat: Text.PlainText
                text: parent.modelData.value
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                elide: Text.ElideRight
              }
            }
          }
        }

        // -------------------------------------------------------- problems

        Column {
          width: parent.width
          spacing: Style.space(3)
          visible: root.hasProblem || root.state.badPods.length > 0 || root.state.certExpiringSoon

          PanelSeparator {
            width: parent.width
            foreground: root.foreground
          }

          Text {
            width: parent.width
            visible: root.hasProblem
            text: Model.reasonLabel(root.state.reason)
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          Text {
            width: parent.width
            visible: root.state.certExpiringSoon || root.state.reason === "cert-expired"
            text: Model.certText(root.state)
            color: root.urgent
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          Repeater {
            model: root.state.badPods

            Text {
              required property var modelData
              width: content.width
              textFormat: Text.PlainText
              text: modelData.name + "  " + modelData.status
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              elide: Text.ElideMiddle
            }
          }

          // The helper caps the list; say so rather than letting a truncated
          // list read as the whole story.
          Text {
            width: parent.width
            visible: root.state.podsBad > root.state.badPods.length
            text: "+" + (root.state.podsBad - root.state.badPods.length) + " more"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        // --------------------------------------------------------- action

        Button {
          width: parent.width
          text: "Open in k9s"
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          bordered: true
          onClicked: root.launchK9s()
        }
      }
    }
  }
}
