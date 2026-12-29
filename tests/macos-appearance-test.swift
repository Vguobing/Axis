// Isolated validator + throwaway unique UserDefaults domain only.
import Foundation
import Darwin

enum AppearanceFixtureError: Error { case failed(String) }

@main
struct AppearanceFixture {
  static func main() {
    do { try run() } catch {
      fputs("Appearance fixture failed: \(error)\n", stderr)
      exit(1)
    }
  }
  static func check(_ condition: Bool, _ name: String) throws {
    guard condition else { throw AppearanceFixtureError.failed(name) }
  }
  static func run() throws {
    let valid: [String: Any] = ["version": 1, "theme": "dark", "english": false]
    for theme in ["dark", "light", "system"] {
      var map = valid
      map["theme"] = theme
      map["english"] = true
      let accepted = AxisAppearancePreferences.validate(map)
      try check(accepted?["theme"] as? String == theme && accepted?["english"] as? Bool == true, "valid theme")
    }
    for (key, value) in [("version", 2 as Any), ("version", true as Any),
                         ("version", "1" as Any), ("theme", "auto" as Any), ("theme", 0 as Any),
                         ("english", 1 as Any), ("english", "true" as Any), ("english", NSNull() as Any)] {
      var invalid = valid; invalid[key] = value
      try check(AxisAppearancePreferences.validate(invalid) == nil, "invalid " + key)
    }
    var extra = valid; extra["synthetic"] = "payload"
    var missing = valid; missing.removeValue(forKey: "english")
    try check(AxisAppearancePreferences.validate(extra) == nil &&
              AxisAppearancePreferences.validate(missing) == nil &&
              AxisAppearancePreferences.validate(nil) == nil, "exact keys")
    print("Strict appearance schema, native theme choices and real CFBoolean only: PASS")

    let suite = "com.axis.qa.appearance." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName: suite) else { throw AppearanceFixtureError.failed("suite") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = AxisAppearancePreferences(defaults: defaults)
    try check(store.load() == nil, "default absent")
    try check(store.save(valid), "accept initial")
    let reopened = AxisAppearancePreferences(defaults: UserDefaults(suiteName: suite)!)
    try check(reopened.load()?["theme"] as? String == "dark", "reload initial")
    try check(!store.save(extra), "reject extra")
    try check(reopened.load()?["theme"] as? String == "dark", "invalid preserves")
    try check(store.save(["version": 1, "theme": "system", "english": true]), "update")
    try check(reopened.load()?["theme"] as? String == "system" &&
              reopened.load()?["english"] as? Bool == true, "reload update")
    defaults.set(["version": 4], forKey: AxisAppearancePreferences.key)
    try check(reopened.load() == nil, "unknown version fallback")
    try check(defaults.object(forKey: AxisAppearancePreferences.key) != nil, "corrupt not silently removed")
    print("Throwaway suite save/reload, invalid no-overwrite, corrupt fallback: PASS")
  }
}
