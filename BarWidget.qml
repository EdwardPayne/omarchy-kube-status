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

  // Warn sits between accent and urgent rather than reusing either. On an
  // icon-only bar the glyph carries production as well as health, so a warn
  // that painted plain accent would be indistinguishable from a perfectly
  // healthy production cluster — losing the warning exactly where there is no
  // name to fall back on.
  readonly property color warnColor: Qt.tint(Color.accent,
                                             Qt.rgba(urgentColor.r, urgentColor.g, urgentColor.b, 0.65))

  // The glyph reports health, the name reports identity. Splitting them keeps
  // the name calm — production is a standing fact, not an alarm — and reserves
  // the alarm colour for something actually being wrong.
  readonly property color glyphColor: {
    var role = Model.glyphRole(health, service.isProd, iconOnly)
    if (role === "bad") return urgentColor
    if (role === "unknown") return dimColor
    if (role === "warn") return warnColor
    // accent is the theme's attention-without-alarm tone; urgent is its alarm.
    if (role === "prod") return Color.accent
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

  // The bar's WidgetButton renders its label as plain text, so the glyph and
  // the context name are drawn as two Text items below rather than as one
  // rich-text string. This copy is still handed to the button: it drives
  // hasVisualContent and, on a vertical bar, the button's implicit height.
  readonly property string plainLabel: {
    var g = Model.glyphChar(service.state)
    if (iconOnly || contextName === "") return g
    return g + " " + contextName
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
  readonly property real openPanelIndicatorWidth: labelRow.width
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
    text: root.plainLabel
    labelVisible: false
    // The button sizes itself from its own (hidden) label, which cannot know
    // about the bold weight production gets. Measure what is actually painted.
    fixedWidth: root.vertical ? -1 : Math.ceil(labelRow.implicitWidth + button.scaledHorizontalMargin * 2)
    foreground: root.barFg
    tooltipText: Model.tooltipText(service.shownState, service.isProd, service.displayContext)
    onPressed: function (buttonCode) {
      // Left opens the panel, right forces a re-check. Nothing here writes to
      // a cluster — a widget one misclick away from acting on production is
      // not worth the saved keystroke.
      if (buttonCode === Qt.RightButton) root.refresh()
      else root.toggle()
    }

    // Reproduces the single space the label used to carry between glyph and
    // name, in the font that actually paints it.
    TextMetrics {
      id: spaceMetrics
      font.family: button.fontFamily
      font.pixelSize: button.fontSize
      text: " "
    }

    Row {
      id: labelRow
      anchors.centerIn: parent
      spacing: spaceMetrics.advanceWidth

      Text {
        textFormat: Text.PlainText
        // Raw state, not shownState: the glyph reports reachability, which is
        // a fact about now rather than about the cluster we just switched
        // away from.
        text: Model.glyphChar(service.state)
        color: root.glyphColor
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        renderType: Text.NativeRendering
        verticalAlignment: Text.AlignVCenter
      }

      Text {
        visible: !root.iconOnly && root.contextName !== ""
        textFormat: Text.PlainText
        text: root.contextName
        color: root.textColor
        font.family: button.fontFamily
        font.pixelSize: button.fontSize
        font.bold: root.emphasise
        renderType: Text.NativeRendering
        verticalAlignment: Text.AlignVCenter
      }
    }
  }
}
