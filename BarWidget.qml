import QtQuick
import Quickshell
import qs.Commons
import qs.Ui
import "Model.js" as Model

// Manifest entry point. Draws the context label in the bar and hosts both the
// service and the details panel.
//
// Bar.findPanelWidget routes `omarchy-shell shell summon/hide/toggle` by
// looking for open/close/opened on the bar-widget root, and Bar.requestPopout
// prefers closeForPopoutSwitch over close — so all four are forwarded down to
// the loaded panel rather than implemented here.
BarWidget {
  id: root
  moduleName: "io.github.edwardpayne.kube-status"

  readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
  readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

  readonly property bool showContextLabel: setting("showContextLabel", true) !== false
  readonly property string k9sCommand: String(setting("k9sCommand", "k9s"))

  readonly property bool iconOnly: vertical || !showContextLabel
  readonly property string contextName: service.displayContext
  readonly property string health: service.healthLevel

  readonly property color barFg: bar ? bar.barForeground : Color.foreground
  readonly property color urgentColor: bar ? bar.urgent : Color.urgent
  readonly property color dimColor: Qt.darker(barFg, 1.55)

  // The glyph reports health, the name reports identity. Splitting them keeps
  // the name calm — production is a standing fact, not an alarm — and reserves
  // the alarm colour for something actually being wrong.
  readonly property color glyphColor: {
    var role = Model.glyphRole(health, service.isProd, iconOnly)
    if (role === "bad") return urgentColor
    if (role === "unknown") return dimColor
    // accent is the theme's attention-without-alarm tone; urgent is its alarm.
    if (role === "warn" || role === "prod") return Color.accent
    return barFg
  }

  // Identity only. Losing sight of the cluster does not make us less sure of
  // its name, or that it is production — that comes from the kubeconfig, which
  // stays readable off-network. Dimming this too would hide the one thing the
  // widget exists to show, at exactly the moment it still matters.
  readonly property color textColor: {
    return Model.textRole(service.isProd) === "prod" ? Color.accent : barFg
  }

  // A theme is free to set accent equal to foreground, which would leave
  // production indistinguishable by colour alone — so carry weight too.
  readonly property bool emphasise: service.isProd

  function hex(c) {
    var s = String(c)
    return s.length === 9 ? "#" + s.substr(3) : s
  }

  readonly property string label: {
    // Raw state, not shownState: the glyph reports reachability, which is a
    // fact about now rather than about the cluster we just switched away from.
    var g = Model.glyphChar(service.state)
    var glyph = "<font color=\"" + hex(glyphColor) + "\">" + g + "</font>"
    if (iconOnly || contextName === "") return glyph
    var name = "<font color=\"" + hex(textColor) + "\">" + contextName + "</font>"
    if (emphasise) name = "<b>" + name + "</b>"
    return glyph + " " + name
  }

  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function toggle() { if (panelLoader.item) panelLoader.item.toggle() }
  function closeForPopoutSwitch() { if (panelLoader.item) panelLoader.item.closeForPopoutSwitch() }

  function refresh() { service.refresh() }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    target.bar = root.bar
    target.anchorItem = button
    target.hostWidget = root
    target.service = service
  }

  // The dot the bar draws under an open widget: match the label's painted
  // width horizontally, one icon slot vertically, as the clock does.
  readonly property real openPanelIndicatorWidth: button.labelWidth
  readonly property real openPanelIndicatorHeight: Math.max(Style.space(10), Math.round(Style.bar.iconSlot * 0.55))

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: injectPanel()

  Service {
    id: service
    settings: root.settings
  }

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: {
      root.injectPanel()
      Qt.callLater(root.injectPanel)
    }
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.label
    foreground: root.barFg
    tooltipText: Model.tooltipText(service.shownState, service.isProd, service.displayContext)
    onPressed: function (buttonCode) {
      // Left opens the panel, right forces a re-check. Nothing here writes to
      // a cluster — a widget one misclick away from acting on production is
      // not worth the saved keystroke.
      if (buttonCode === Qt.RightButton) root.refresh()
      else root.toggle()
    }
  }
}
