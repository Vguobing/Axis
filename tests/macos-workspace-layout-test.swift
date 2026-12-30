// Isolated pure validator + throwaway unique UserDefaults suite.
// No production Axis preferences, runtime, token or application access.
import Foundation
import Darwin

enum WorkspaceFixtureError: Error { case failed(String) }

@main
struct WorkspaceLayoutFixture {
  static func main() {
    do { try run() } catch {
      fputs("Workspace layout fixture failed: \(error)\n", stderr)
      exit(1)
    }
  }
  static func check(_ condition: Bool, _ label: String) throws {
    guard condition else { throw WorkspaceFixtureError.failed(label) }
  }
  static func run() throws {
    let valid: [String: Any] = ["version": 1, "leftWidth": 240.5, "rightWidth": 320.25,
                                "leftOpen": true, "rightOpen": false]
    let parsed = AxisWorkspaceLayout.parse(valid)
    try check(parsed?.leftWidth == 240.5 && parsed?.rightWidth == 320.25 &&
              parsed?.leftOpen == true && parsed?.rightOpen == false, "valid layout")
    for (left,right) in [(200.0,250.0),(420.0,480.0)] {
      var bound = valid; bound["leftWidth"] = left; bound["rightWidth"] = right
      try check(AxisWorkspaceLayout.parse(bound) != nil, "inclusive bounds")
    }
    for (key, value) in [
      ("version", 2 as Any), ("version", true as Any), ("version", "1" as Any),
      ("leftWidth", 199.999 as Any), ("leftWidth", 420.001 as Any),
      ("rightWidth", 249.999 as Any), ("rightWidth", 480.001 as Any),
      ("leftWidth", Double.nan as Any), ("rightWidth", Double.infinity as Any),
      ("leftWidth", true as Any), ("rightWidth", "300" as Any),
      ("leftOpen", 1 as Any), ("rightOpen", 0 as Any), ("rightOpen","false" as Any),
      ("leftOpen", NSNull() as Any)
    ] {
      var bad = valid; bad[key] = value
      try check(AxisWorkspaceLayout.parse(bad) == nil, "invalid " + key)
    }
    var extra = valid; extra["text"] = "synthetic"
    try check(AxisWorkspaceLayout.parse(extra) == nil, "extra field")
    var missing = valid; missing.removeValue(forKey: "rightOpen")
    try check(AxisWorkspaceLayout.parse(missing) == nil && AxisWorkspaceLayout.parse(nil) == nil &&
              AxisWorkspaceLayout.parse([valid]) == nil, "missing/default/nested")
    var integral = valid; integral["leftWidth"] = 240; integral["rightWidth"] = 320
    try check(AxisWorkspaceLayout.parse(integral)?.leftWidth == 240, "integer widths accepted")
    print("Strict layout schema, finite inclusive geometry, exact Booleans and unknown/default rejection: PASS")

    // Never use .standard or a product bundle's domain in this test.
    let suite = "com.axis.qa.workspace-layout." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw WorkspaceFixtureError.failed("suite") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = AxisWorkspaceLayoutPreferences(defaults: defaults)
    try check(preferences.load() == nil, "missing preference")
    let absent = preferences.loadEvidence()
    try check(absent.count == 1 && absent["state"] as? String == "absent", "affirmative absent evidence")
    try check(preferences.save(valid), "save layout")
    let reopened = AxisWorkspaceLayoutPreferences(defaults: UserDefaults(suiteName: suite)!)
    let savedEvidence = reopened.loadEvidence()
    try check(savedEvidence.count == 2 && savedEvidence["state"] as? String == "saved" &&
              AxisWorkspaceLayout.parse(savedEvidence["layout"])?.rightOpen == false, "saved evidence")
    let saved = reopened.load().flatMap(AxisWorkspaceLayout.parse)
    try check(saved?.leftWidth == 240.5 && saved?.rightWidth == 320.25 &&
              saved?.leftOpen == true && saved?.rightOpen == false, "reload same suite")
    try check(!preferences.save(extra), "invalid save")
    try check(reopened.load().flatMap(AxisWorkspaceLayout.parse)?.leftWidth == 240.5, "invalid save preserves")
    defaults.set(["version":9], forKey: AxisWorkspaceLayoutPreferences.key)
    try check(preferences.load() == nil, "unknown version graceful default")
    let unavailable = preferences.loadEvidence()
    try check(unavailable.count == 1 && unavailable["state"] as? String == "unavailable", "corrupt is not absence")
    try check(defaults.object(forKey: AxisWorkspaceLayoutPreferences.key) != nil, "corrupt preserved")
    print("Unique synthetic UserDefaults suite: accept, reload, invalid-no-overwrite and corrupt default: PASS")
  }
}
