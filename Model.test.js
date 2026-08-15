// Plain-node assertions over Model.js. Run: node Model.test.js
// No framework — the shell ships no test runner and a plugin should not need
// one to be checkable.

var assert = require("assert")
var M = require("./Model.js")

var passed = 0
function test(name, fn) {
  try {
    fn()
    passed++
  } catch (e) {
    console.error("FAIL: " + name)
    console.error("  " + e.message)
    process.exitCode = 1
  }
}

// ---------------------------------------------------------------- parsing

test("parseStatus reads a healthy payload", function () {
  var s = M.parseStatus(JSON.stringify({
    ok: true, context: "reamp-prod", server: "https://k3s.example:6443",
    namespace: "", nodesReady: 3, nodesTotal: 3, podsBad: 0, podsTotal: 24,
    badPods: [], certExpiresInDays: 286, certExpiringSoon: false
  }))
  assert.strictEqual(s.ok, true)
  assert.strictEqual(s.context, "reamp-prod")
  assert.strictEqual(s.nodesReady, 3)
  assert.strictEqual(s.podsTotal, 24)
  assert.strictEqual(s.certExpiresInDays, 286)
  assert.strictEqual(s.pending, false)
})

test("parseStatus reads a failure payload and keeps the context", function () {
  // The context surviving a connection failure is the whole point of the
  // widget — it must still say which cluster you are pointed at off-VPN.
  var s = M.parseStatus('{"ok":false,"context":"reamp-prod","server":"https://x:6443","reason":"unreachable"}')
  assert.strictEqual(s.ok, false)
  assert.strictEqual(s.context, "reamp-prod")
  assert.strictEqual(s.reason, "unreachable")
})

test("parseStatus survives garbage without throwing", function () {
  ;["", "   ", "not json", "{", "null", "[]", undefined, null].forEach(function (input) {
    var s = M.parseStatus(input)
    assert.strictEqual(s.ok, false, "input: " + JSON.stringify(input))
    assert.ok(typeof s.context === "string")
  })
})

test("parseStatus takes the last line when stderr noise precedes the JSON", function () {
  var s = M.parseStatus('warning: something\n{"ok":true,"context":"dev","nodesReady":1,"nodesTotal":1}')
  assert.strictEqual(s.ok, true)
  assert.strictEqual(s.context, "dev")
})

test("parseStatus treats a missing certExpiresInDays as null, not zero", function () {
  var s = M.parseStatus('{"ok":true,"context":"c"}')
  assert.strictEqual(s.certExpiresInDays, null)
})

// ------------------------------------------------------------- kubeconfig

test("currentContextFromKubeconfig extracts the top-level key", function () {
  var cfg = "apiVersion: v1\nkind: Config\ncurrent-context: reamp-prod\nclusters: []\n"
  assert.strictEqual(M.currentContextFromKubeconfig(cfg), "reamp-prod")
})

test("currentContextFromKubeconfig ignores indented lookalikes", function () {
  var cfg = "contexts:\n- context:\n    current-context: decoy\ncurrent-context: real\n"
  assert.strictEqual(M.currentContextFromKubeconfig(cfg), "real")
})

test("currentContextFromKubeconfig unwraps quotes and strips comments", function () {
  assert.strictEqual(M.currentContextFromKubeconfig('current-context: "quoted"'), "quoted")
  assert.strictEqual(M.currentContextFromKubeconfig("current-context: 'single'"), "single")
  assert.strictEqual(M.currentContextFromKubeconfig("current-context: ctx # a note"), "ctx")
  assert.strictEqual(M.currentContextFromKubeconfig("current-context: has#hash"), "has#hash")
})

test("currentContextFromKubeconfig returns empty when absent", function () {
  assert.strictEqual(M.currentContextFromKubeconfig("apiVersion: v1\n"), "")
  assert.strictEqual(M.currentContextFromKubeconfig(""), "")
})

// ------------------------------------------------------------------- prod

test("isProdContext matches case-insensitive substrings", function () {
  assert.strictEqual(M.isProdContext("reamp-prod", "prod"), true)
  assert.strictEqual(M.isProdContext("PRODUCTION-eu", "prod"), true)
  assert.strictEqual(M.isProdContext("reamp-dev-acc", "prod"), false)
  assert.strictEqual(M.isProdContext("staging", "staging"), true)
})

test("isProdContext flags nothing when the pattern is empty", function () {
  assert.strictEqual(M.isProdContext("reamp-prod", ""), false)
  assert.strictEqual(M.isProdContext("", "prod"), false)
})

// ----------------------------------------------------------------- health

test("healthLevel separates lost visibility from a healthy cluster", function () {
  var healthy = M.parseStatus('{"ok":true,"context":"c","nodesReady":3,"nodesTotal":3,"podsBad":0,"podsTotal":10}')
  var offline = M.parseStatus('{"ok":false,"context":"c","reason":"unreachable"}')
  assert.strictEqual(M.healthLevel(healthy), "ok")
  assert.strictEqual(M.healthLevel(offline), "unknown")
  assert.notStrictEqual(M.healthLevel(healthy), M.healthLevel(offline))
})

test("healthLevel calls a down node bad and an unhealthy pod a warning", function () {
  assert.strictEqual(
    M.healthLevel(M.parseStatus('{"ok":true,"nodesReady":2,"nodesTotal":3,"podsBad":0,"podsTotal":10}')), "bad")
  assert.strictEqual(
    M.healthLevel(M.parseStatus('{"ok":true,"nodesReady":3,"nodesTotal":3,"podsBad":2,"podsTotal":10}')), "warn")
})

test("healthLevel treats broken credentials as bad, not unknown", function () {
  assert.strictEqual(M.healthLevel(M.parseStatus('{"ok":false,"reason":"cert-expired"}')), "bad")
  assert.strictEqual(M.healthLevel(M.parseStatus('{"ok":false,"reason":"unauthorized"}')), "bad")
})

test("healthLevel warns on an expiring cert even when all is well", function () {
  assert.strictEqual(
    M.healthLevel(M.parseStatus('{"ok":true,"nodesReady":1,"nodesTotal":1,"podsBad":0,"certExpiringSoon":true}')),
    "warn")
})

test("healthLevel is unknown before the first result", function () {
  assert.strictEqual(M.healthLevel(M.defaultState()), "unknown")
  assert.strictEqual(M.healthLevel(null), "unknown")
})

// --------------------------------------------------------------- rendering

test("glyphChar swaps to the disconnect icon only when off-network", function () {
  // Taking the laptop off the LAN is routine, so it changes shape, not colour.
  assert.strictEqual(M.glyphChar(M.parseStatus('{"ok":false,"reason":"unreachable"}')), M.GLYPH_OFFLINE)
  assert.strictEqual(M.glyphChar(M.parseStatus('{"ok":false,"reason":"no-context"}')), M.GLYPH_OFFLINE)
  assert.strictEqual(M.glyphChar(M.parseStatus('{"ok":false,"reason":"no-kubectl"}')), M.GLYPH_OFFLINE)
})

test("glyphChar keeps the normal icon for real failures", function () {
  // These are the cluster's or the credential's fault: alarm colour on the
  // normal glyph, not a "you are disconnected" shape.
  assert.strictEqual(M.glyphChar(M.parseStatus('{"ok":false,"reason":"cert-expired"}')), M.GLYPH)
  assert.strictEqual(M.glyphChar(M.parseStatus('{"ok":false,"reason":"unauthorized"}')), M.GLYPH)
  assert.strictEqual(M.glyphChar(M.parseStatus('{"ok":true,"nodesReady":1,"nodesTotal":1}')), M.GLYPH)
})

test("glyphChar does not flash disconnect while pending or mid-switch", function () {
  // defaultState is what the service substitutes during a context switch.
  assert.strictEqual(M.glyphChar(M.defaultState()), M.GLYPH)
  assert.strictEqual(M.glyphChar(null), M.GLYPH)
})

test("the two glyphs are actually different characters", function () {
  assert.notStrictEqual(M.GLYPH, M.GLYPH_OFFLINE)
})

test("glyphRole reserves the alarm colour for genuine breakage", function () {
  assert.strictEqual(M.glyphRole("bad", false, false), "bad")
  assert.strictEqual(M.glyphRole("unknown", false, false), "unknown")
  assert.strictEqual(M.glyphRole("warn", false, false), "warn")
  assert.strictEqual(M.glyphRole("ok", true, false), "ok")
})

test("glyphRole lets production claim the glyph only on icon-only bars", function () {
  // With a name on screen the name carries production; without one the glyph
  // must, but never at the cost of a health signal.
  assert.strictEqual(M.glyphRole("ok", true, true), "prod")
  assert.strictEqual(M.glyphRole("ok", false, true), "ok")
  assert.strictEqual(M.glyphRole("bad", true, true), "bad")
})

test("textRole reports production regardless of health", function () {
  // The name stays legible off-network; only the glyph goes quiet.
  assert.strictEqual(M.textRole(true), "prod")
  assert.strictEqual(M.textRole(false), "normal")
})

test("nodesText and podsText degrade to a dash when unreadable", function () {
  var bad = M.parseStatus('{"ok":false,"reason":"unreachable"}')
  assert.strictEqual(M.nodesText(bad), "—")
  assert.strictEqual(M.podsText(bad), "—")
})

test("podsText distinguishes healthy from unhealthy", function () {
  assert.strictEqual(M.podsText(M.parseStatus('{"ok":true,"podsTotal":24,"podsBad":0}')), "24 · all healthy")
  assert.strictEqual(M.podsText(M.parseStatus('{"ok":true,"podsTotal":24,"podsBad":3}')), "24 · 3 unhealthy")
})

test("certText handles future, today, and past", function () {
  assert.strictEqual(M.certText(M.parseStatus('{"ok":true,"certExpiresInDays":12}')), "Client cert expires in 12d")
  assert.strictEqual(M.certText(M.parseStatus('{"ok":true,"certExpiresInDays":0}')), "Client cert expires today")
  assert.strictEqual(M.certText(M.parseStatus('{"ok":true,"certExpiresInDays":-3}')), "Client cert expired 3d ago")
  assert.strictEqual(M.certText(M.parseStatus('{"ok":true}')), "")
})

test("relativeTime buckets sensibly", function () {
  assert.strictEqual(M.relativeTime(0), "just now")
  assert.strictEqual(M.relativeTime(12000), "12s ago")
  assert.strictEqual(M.relativeTime(90000), "1m ago")
  assert.strictEqual(M.relativeTime(3600000 * 2), "2h ago")
  assert.strictEqual(M.relativeTime(86400000 * 3), "3d ago")
  assert.strictEqual(M.relativeTime(-1), "never")
  assert.strictEqual(M.relativeTime("nonsense"), "never")
})

test("tooltipText marks production and explains failures", function () {
  var prod = M.parseStatus('{"ok":true,"context":"reamp-prod","nodesReady":3,"nodesTotal":3,"podsTotal":24,"podsBad":0}')
  assert.ok(M.tooltipText(prod, true, "reamp-prod").indexOf("production") !== -1)
  assert.ok(M.tooltipText(prod, false, "reamp-prod").indexOf("production") === -1)

  var down = M.parseStatus('{"ok":false,"context":"reamp-prod","reason":"cert-expired"}')
  assert.ok(M.tooltipText(down, true, "reamp-prod").indexOf("Client certificate expired") !== -1)
})

test("tooltipText prefers the live context over the polled one", function () {
  // Mid-switch: the poll still describes prod, the kubeconfig already says dev.
  var stalePoll = M.parseStatus('{"ok":true,"context":"reamp-prod","nodesReady":3,"nodesTotal":3}')
  var tip = M.tooltipText(stalePoll, false, "reamp-dev-acc")
  assert.ok(tip.indexOf("reamp-dev-acc") !== -1)
  assert.ok(tip.indexOf("reamp-prod") === -1)
})

// ------------------------------------------------------------------ stale

test("isStale detects the window between a switch and the next poll", function () {
  var polled = M.parseStatus('{"ok":true,"context":"reamp-prod","nodesReady":3,"nodesTotal":3}')
  assert.strictEqual(M.isStale("reamp-dev-acc", polled), true)
  assert.strictEqual(M.isStale("reamp-prod", polled), false)
})

test("isStale stays false when either side is unknown", function () {
  var polled = M.parseStatus('{"ok":true,"context":"reamp-prod"}')
  assert.strictEqual(M.isStale("", polled), false)
  assert.strictEqual(M.isStale("reamp-dev-acc", M.defaultState()), false)
  assert.strictEqual(M.isStale("reamp-dev-acc", null), false)
})

test("a stale switch must not report the old cluster as healthy", function () {
  // The regression this exists for: the bar showed the previous context's
  // name and health for a whole poll interval after switching away from it.
  var polled = M.parseStatus('{"ok":true,"context":"reamp-prod","nodesReady":3,"nodesTotal":3,"podsBad":0}')
  assert.strictEqual(M.healthLevel(polled), "ok")
  assert.strictEqual(M.isStale("reamp-dev-acc", polled), true)
  // The service substitutes a blank state while stale; that must read unknown.
  assert.strictEqual(M.healthLevel(M.defaultState()), "unknown")
})

test("a pending state must not be rendered as an error", function () {
  // Regression: the panel gated its error row on !ok alone. defaultState is
  // ok:false with an empty reason, and reasonLabel("") is "Unknown error", so
  // every context switch flashed a red error for a healthy cluster. The panel
  // now checks pending first; this pins the two facts that made it possible.
  var blank = M.defaultState()
  assert.strictEqual(blank.ok, false)
  assert.strictEqual(blank.pending, true)
  assert.strictEqual(M.reasonLabel(blank.reason), "Unknown error")
})

test("relativeTime treats a clamped zero delta as recent, not never", function () {
  // The panel clamps now-lastCheckedAt at 0, because a check landing between
  // one-second ticks is briefly in the future and would read "never" right
  // after succeeding.
  assert.strictEqual(M.relativeTime(0), "just now")
  assert.strictEqual(M.relativeTime(Math.max(0, -250)), "just now")
})

test("reasonLabel never returns empty for an unknown code", function () {
  assert.ok(M.reasonLabel("wat").length > 0)
  assert.ok(M.reasonLabel("").length > 0)
  assert.strictEqual(M.reasonLabel("no-kubectl"), "kubectl not found")
})

// ------------------------------------------------------------------ clamp

test("clampInt bounds and falls back", function () {
  assert.strictEqual(M.clampInt("60", 60, 15, 3600), 60)
  assert.strictEqual(M.clampInt("1", 60, 15, 3600), 15)
  assert.strictEqual(M.clampInt("99999", 60, 15, 3600), 3600)
  assert.strictEqual(M.clampInt("abc", 60, 15, 3600), 60)
  assert.strictEqual(M.clampInt(undefined, 60, 15, 3600), 60)
})

if (!process.exitCode) console.log("ok — " + passed + " tests passed")
