// Pure logic for the kube-status widget. No QML imports, no side effects, so
// it can be exercised by Model.test.js under plain node.

// nf-md-kubernetes. The obvious choice, U+2388 HELM SYMBOL, is absent from
// CaskaydiaMono Nerd Font and renders as tofu — verified against the font's
// cmap, not assumed.
var GLYPH = "\u{F10FE}"

// nf-md-lan-disconnect. Leaving the LAN or dropping the VPN is an ordinary
// event, not a failure, so it gets its own shape instead of the alarm colour.
// A dimmed copy of the normal glyph reads as "switched off", which is a
// different and wrong message.
var GLYPH_OFFLINE = "\u{F0318}"

// Reasons meaning "cannot see the cluster from here" rather than "the cluster
// or your credentials are broken". Only the first kind swaps the glyph; the
// second kind earns the alarm colour.
var OFFLINE_REASONS = {
  "unreachable": true,
  "no-context": true,
  "no-kubectl": true,
  "no-jq": true,
  "no-mktemp": true
}

var REASON_LABELS = {
  "unreachable": "Cluster unreachable",
  "unauthorized": "Not authorized",
  "cert-expired": "Client certificate expired",
  "no-context": "No current context",
  "no-kubectl": "kubectl not found",
  "no-jq": "jq not found",
  "no-mktemp": "mktemp not found",
  "error": "kubectl error"
}

function defaultState() {
  return {
    ok: false,
    context: "",
    server: "",
    namespace: "",
    nodesReady: 0,
    nodesTotal: 0,
    podsBad: 0,
    podsTotal: 0,
    badPods: [],
    certExpiresInDays: null,
    certExpiringSoon: false,
    reason: "",
    pending: true
  }
}

function toInt(value, fallback) {
  var n = parseInt(value, 10)
  return isFinite(n) ? n : (fallback || 0)
}

function clampInt(value, fallback, min, max) {
  var n = parseInt(String(value), 10)
  if (!isFinite(n)) n = fallback
  if (n < min) n = min
  if (n > max) n = max
  return n
}

// The helper promises one line of JSON on stdout in every case, but a helper
// that failed to run at all yields an empty string, and a broken PATH can put
// shell noise ahead of the JSON. Take the last non-empty line and refuse to
// throw either way — a parse failure must still produce a renderable state.
function parseStatus(raw) {
  var state = defaultState()
  state.pending = false

  var text = String(raw || "").trim()
  if (text === "") {
    state.reason = "error"
    return state
  }

  var lines = text.split("\n")
  var candidate = ""
  for (var i = lines.length - 1; i >= 0; i--) {
    if (lines[i].trim() !== "") { candidate = lines[i].trim(); break }
  }

  var parsed
  try {
    parsed = JSON.parse(candidate)
  } catch (e) {
    state.reason = "error"
    return state
  }
  if (!parsed || typeof parsed !== "object") {
    state.reason = "error"
    return state
  }

  state.ok = parsed.ok === true
  state.context = String(parsed.context || "")
  state.server = String(parsed.server || "")
  state.namespace = String(parsed.namespace || "")
  state.nodesReady = toInt(parsed.nodesReady, 0)
  state.nodesTotal = toInt(parsed.nodesTotal, 0)
  state.podsBad = toInt(parsed.podsBad, 0)
  state.podsTotal = toInt(parsed.podsTotal, 0)
  state.badPods = Array.isArray(parsed.badPods) ? parsed.badPods : []
  state.certExpiresInDays =
    (parsed.certExpiresInDays === null || parsed.certExpiresInDays === undefined)
      ? null : toInt(parsed.certExpiresInDays, 0)
  state.certExpiringSoon = parsed.certExpiringSoon === true
  state.reason = state.ok ? "" : String(parsed.reason || "error")
  return state
}

// current-context is a top-level kubeconfig key, so anchor to column zero —
// this deliberately does not attempt to be a YAML parser, it extracts exactly
// one well-known scalar so the bar can react to a context switch without
// paying for a subprocess.
function currentContextFromKubeconfig(text) {
  var body = String(text || "")
  var match = body.match(/^current-context:[ \t]*(.*)$/m)
  if (!match) return ""

  var value = match[1].trim()
  // Strip a trailing comment, but only when it is set off by whitespace, so a
  // '#' inside a context name survives.
  value = value.replace(/\s+#.*$/, "").trim()
  // Unwrap matching quotes.
  if (value.length >= 2) {
    var first = value.charAt(0)
    var last = value.charAt(value.length - 1)
    if ((first === '"' && last === '"') || (first === "'" && last === "'")) {
      value = value.substring(1, value.length - 1)
    }
  }
  return value
}

// Substring match, case-insensitive, so the default "prod" catches
// "reamp-prod", "prod-eu", and "PRODUCTION" without the user writing a regex.
// Empty pattern means nothing is ever flagged.
function isProdContext(name, pattern) {
  var ctx = String(name || "").toLowerCase()
  var pat = String(pattern === undefined || pattern === null ? "prod" : pattern).toLowerCase().trim()
  if (ctx === "" || pat === "") return false
  return ctx.indexOf(pat) !== -1
}

// True between a context switch and the first poll that describes the new
// cluster. The health numbers on screen belong to the cluster you just left,
// and showing them under the new context's name would be a lie — a small one,
// but exactly the kind this widget exists to prevent.
function isStale(kubeContext, state) {
  var ctx = String(kubeContext || "")
  var polled = state ? String(state.context || "") : ""
  if (ctx === "" || polled === "") return false
  return ctx !== polled
}

// Four levels, because "I cannot see the cluster" must never look like "the
// cluster is fine". unknown is for lost visibility; bad is for a cluster or
// credential that is definitely broken.
function healthLevel(state) {
  if (!state || state.pending) return "unknown"
  if (!state.ok) {
    if (state.reason === "unauthorized" || state.reason === "cert-expired") return "bad"
    return "unknown"
  }
  if (state.nodesTotal > 0 && state.nodesReady < state.nodesTotal) return "bad"
  if (state.podsBad > 0) return "warn"
  if (state.certExpiringSoon) return "warn"
  return "ok"
}

// The bar splits its two jobs across two elements rather than tinting one
// label with both: the glyph reports how the cluster is doing, the name
// reports which cluster it is. Conflating them means a healthy production
// cluster and a broken staging one look the same.
//
// Icon-only bars have no name to colour, so there the glyph carries both and
// production wins when nothing is wrong.
function glyphRole(health, isProd, iconOnly) {
  if (health === "bad") return "bad"
  if (health === "unknown") return "unknown"
  if (health === "warn") return "warn"
  if (iconOnly && isProd) return "prod"
  return "ok"
}

function textRole(isProd) {
  return isProd ? "prod" : "normal"
}

function reasonLabel(reason) {
  var key = String(reason || "")
  return REASON_LABELS[key] || "Unknown error"
}

// Takes the raw state on purpose: a blanked state (pending, or mid context
// switch) keeps the normal glyph, so switching context never flashes a
// disconnect icon during the second before the next poll lands.
function glyphChar(state) {
  if (!state || state.pending) return GLYPH
  if (!state.ok && OFFLINE_REASONS[state.reason] === true) return GLYPH_OFFLINE
  return GLYPH
}

function nodesText(state) {
  if (!state || !state.ok) return "—"
  return state.nodesReady + "/" + state.nodesTotal + " Ready"
}

function podsText(state) {
  if (!state || !state.ok) return "—"
  if (state.podsBad === 0) return state.podsTotal + " · all healthy"
  return state.podsTotal + " · " + state.podsBad + " unhealthy"
}

function certText(state) {
  if (!state || state.certExpiresInDays === null) return ""
  var d = state.certExpiresInDays
  if (d < 0) return "Client cert expired " + Math.abs(d) + "d ago"
  if (d === 0) return "Client cert expires today"
  return "Client cert expires in " + d + "d"
}

function relativeTime(deltaMs) {
  var ms = Number(deltaMs)
  if (!isFinite(ms) || ms < 0) return "never"
  var s = Math.floor(ms / 1000)
  if (s < 5) return "just now"
  if (s < 60) return s + "s ago"
  var m = Math.floor(s / 60)
  if (m < 60) return m + "m ago"
  var h = Math.floor(m / 60)
  if (h < 24) return h + "h ago"
  return Math.floor(h / 24) + "d ago"
}

function tooltipText(state, isProd, context) {
  if (!state) return "Kubernetes"

  var head = String(context || (state ? state.context : "") || "No context")
  if (isProd) head += "  ⚠ production"

  if (state.pending) return head + "\nchecking…"
  if (!state.ok) return head + "\n" + reasonLabel(state.reason)

  var parts = ["Nodes " + nodesText(state), "Pods " + podsText(state)]
  if (state.certExpiringSoon) parts.push(certText(state))
  return head + "\n" + parts.join("\n")
}

if (typeof module !== "undefined") {
  module.exports = {
    GLYPH: GLYPH,
    GLYPH_OFFLINE: GLYPH_OFFLINE,
    glyphChar: glyphChar,
    defaultState: defaultState,
    clampInt: clampInt,
    parseStatus: parseStatus,
    currentContextFromKubeconfig: currentContextFromKubeconfig,
    isProdContext: isProdContext,
    isStale: isStale,
    glyphRole: glyphRole,
    textRole: textRole,
    healthLevel: healthLevel,
    reasonLabel: reasonLabel,
    nodesText: nodesText,
    podsText: podsText,
    certText: certText,
    relativeTime: relativeTime,
    tooltipText: tooltipText
  }
}
