import QtQuick
import Quickshell
import Quickshell.Io
import "Model.js" as Model

// Owns every piece of kube state. Two update paths, deliberately independent:
//
//   context  — read straight out of the kubeconfig via FileView, so switching
//              context in any terminal is reflected immediately, at zero cost,
//              and keeps working when the cluster is unreachable. This is the
//              feature; health is the extra.
//
//   health   — polled through kube-status.sh on a timer, always bounded, never
//              overlapping.
Item {
  id: root

  property var settings: ({})

  property var state: Model.defaultState()
  property string kubeContext: ""
  property double lastCheckedAt: 0
  property bool checking: false

  readonly property string home: Quickshell.env("HOME") || ""

  // KUBECONFIG may hold a colon-separated list; the first entry is the one
  // kubectl writes context switches back to, so that is the one worth
  // watching. The helper still consults the full list itself.
  readonly property string kubeconfigPath: {
    var env = String(Quickshell.env("KUBECONFIG") || "")
    if (env !== "") return env.split(":")[0]
    return home + "/.kube/config"
  }

  // A user plugin cannot lean on OMARCHY_PATH the way a first-party one does,
  // so locate the helper relative to this file.
  // decodeURIComponent is not decoration: Qt.resolvedUrl returns a URL, so a
  // home directory containing a space arrives as %20 and bash cannot open the
  // resulting path — which surfaces only as a permanent, unexplained
  // "kubectl error".
  readonly property string pluginDir: {
    var dir = String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "").replace(/\/$/, "")
    try {
      return decodeURIComponent(dir)
    } catch (e) {
      return dir
    }
  }
  readonly property string helperPath: pluginDir + "/kube-status.sh"

  readonly property int refreshIntervalSec: Model.clampInt(setting("refreshIntervalSec", 60), 60, 15, 3600)
  readonly property int commandTimeoutSec: Model.clampInt(setting("commandTimeoutSec", 8), 8, 3, 30)
  readonly property int certWarnDays: Model.clampInt(setting("certWarnDays", 30), 30, 1, 365)
  readonly property int maxBadPods: Model.clampInt(setting("maxBadPods", 5), 5, 1, 50)
  readonly property string prodPattern: String(setting("prodPattern", "prod"))

  // The kubeconfig is authoritative and instant; the poll result is a slower
  // second opinion. Anything user-visible reads displayContext so a context
  // switch never leaves the old cluster's name on screen.
  readonly property string displayContext: kubeContext !== "" ? kubeContext : String(state.context || "")
  readonly property bool stale: Model.isStale(kubeContext, state)

  readonly property bool isProd: Model.isProdContext(displayContext, prodPattern)
  readonly property string healthLevel: stale ? "unknown" : Model.healthLevel(state)

  // What the panel should render: the real numbers, or a blank slate while
  // they still describe the cluster we just switched away from.
  readonly property var shownState: stale ? Model.defaultState() : state

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  // Set when a refresh is asked for while one is already running, so the
  // request is deferred rather than dropped. Without it a context switch made
  // while the previous poll is still grinding through its timeout — precisely
  // when the old cluster is unreachable, i.e. the common case — leaves the
  // widget blank until the next tick, up to refreshIntervalSec away.
  property bool pendingRefresh: false

  // The in-flight guard is not politeness. kubectl can hang past its own
  // --request-timeout on a black-holed API server, so without this a poll
  // against a cluster behind a dropped VPN would leave one stuck process per
  // interval for as long as the session lasts.
  function refresh() {
    if (statusProc.running) {
      pendingRefresh = true
      return
    }
    pendingRefresh = false
    checking = true
    statusProc.command = ["bash", root.helperPath,
                          String(root.commandTimeoutSec),
                          String(root.certWarnDays),
                          String(root.maxBadPods)]
    statusProc.running = true
  }

  function applyKubeconfig(text) {
    var ctx = Model.currentContextFromKubeconfig(text)
    if (ctx === kubeContext) return
    kubeContext = ctx
    // The cluster behind the new context is a different cluster; the health
    // figures on screen describe the old one until proven otherwise.
    refresh()
  }

  FileView {
    id: kubeconfigFile
    path: root.kubeconfigPath
    watchChanges: true
    printErrors: false
    onLoaded: root.applyKubeconfig(text())
    onLoadFailed: root.applyKubeconfig("")
    onFileChanged: reload()
  }

  Process {
    id: statusProc
    running: false
    command: []
    stdout: StdioCollector { id: statusOut; waitForEnd: true }
    stderr: StdioCollector { id: statusErr; waitForEnd: true }
    onExited: function (exitCode) {
      root.checking = false
      root.lastCheckedAt = Date.now()
      // The helper exits 0 for cluster problems and reports them in its JSON;
      // a non-zero exit means the helper itself broke, and parseStatus turns
      // whatever came back — including nothing — into a renderable state.
      root.state = Model.parseStatus(String(statusOut.text || ""))
      // Only seed the context from the poll when the kubeconfig read has not
      // produced one — the file is the faster and more authoritative source,
      // and letting a slow result overwrite it would reintroduce the lag.
      if (root.kubeContext === "" && root.state.context !== "") root.kubeContext = root.state.context

      // A request that arrived mid-poll describes a different cluster than the
      // one this result is about, so serve it now rather than at the next tick.
      if (root.pendingRefresh) Qt.callLater(root.refresh)
    }
  }

  Timer {
    interval: root.refreshIntervalSec * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }
}
