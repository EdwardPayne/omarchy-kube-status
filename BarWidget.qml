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
  // width horizontally, one icon slot vertically, as the clock does. The
  // button's own labelWidth is zero here because we paint the label ourselves.
  readonly property real openPanelIndicatorWidth: contentRow.implicitWidth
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
    // The button's built-in label is pinned to Text.PlainText (omarchy
    // 3af7675, "Require textFormat declaration for all Text elements"), so a
    // two-tone label can no longer be smuggled in as rich-text markup. Hide
    // the label and paint glyph and name as real Text items instead; the
    // button still provides sizing, tooltip, and clicks.
    text: ""
    hasVisualContent: true
    labelVisible: false
    fixedWidth: root.vertical ? -1 : Math.max(12, contentRow.implicitWidth + button.scaledHorizontalMargin * 2)
    fixedHeight: root.vertical ? Math.max(12, contentRow.implicitHeight + button.scaledVerticalPadding * 2) : -1
    foreground: root.barFg
    tooltipText: Model.tooltipText(service.shownState, service.isProd, service.displayContext)
    onPressed: function (buttonCode) {
      // Left opens the panel, right forces a re-check. Nothing here writes to
      // a cluster — a widget one misclick away from acting on production is
      // not worth the saved keystroke.
      if (buttonCode === Qt.RightButton) root.refresh()
      else root.toggle()
    }

    // Sized from a real space so the gap matches what the old single-string
    // label drew between glyph and name.
    TextMetrics {
      id: spaceMetrics
      font.family: button.fontFamily
      font.pixelSize: button.fontSize
      text: " "
    }

    Row {
      id: contentRow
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

        Behavior on color {
          enabled: !root.bar || root.bar.foregroundAnimationEnabled
          ColorAnimation { duration: 160 }
        }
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

        Behavior on color {
          enabled: !root.bar || root.bar.foregroundAnimationEnabled
          ColorAnimation { duration: 160 }
        }
      }
    }
  }
}
