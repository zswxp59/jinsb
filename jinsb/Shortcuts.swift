//  Shortcuts.swift - the action "Inject" for the Shortcuts app, Siri and the Action button: iOS starts jinsb in the
//  background for it, nothing comes to the screen. (The injection itself: inject_in_background in ViewController.m.)
import AppIntents

struct InjectFailure: Error, CustomLocalizedStringResourceConvertible {
    let text: String
    var localizedStringResource: LocalizedStringResource { "\(text)" }
}

struct InjectIntent: AppIntent {
    static let title: LocalizedStringResource = "Inject"
    static let description = IntentDescription("Starts the tweaks without opening jinsb.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        let why: String? = await withCheckedContinuation { c in inject_in_background { c.resume(returning: $0) } }
        if let why { throw InjectFailure(text: why) }
        return .result()
    }
}

// "Change Tweak Setting": the switches of the tweaks that are on. The value is the one of the Tweaks tab, so a running tweak is
// told at once, and one that does not run yet reads it at the next Inject.
struct TweakSwitch: AppEntity {
    let tweak: String
    let name: String
    let key: String
    let title: String
    var id: String { tweak + "/" + key }
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tweak Setting"
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(name)") }
    static let defaultQuery = TweakSwitchQuery()
}

struct TweakSwitchQuery: EntityStringQuery {
    private func all() -> [TweakSwitch] {
        prefs_switches().map { TweakSwitch(tweak: $0["tweak"] ?? "", name: $0["name"] ?? "", key: $0["key"] ?? "", title: $0["title"] ?? "") }
    }
    @MainActor func entities(for ids: [String]) async throws -> [TweakSwitch] { all().filter { ids.contains($0.id) } }
    @MainActor func suggestedEntities() async throws -> [TweakSwitch] { all() }
    @MainActor func entities(matching text: String) async throws -> [TweakSwitch] {
        all().filter { $0.title.localizedCaseInsensitiveContains(text) || $0.name.localizedCaseInsensitiveContains(text) }
    }
}

enum SwitchChange: String, AppEnum {
    case toggle, on, off
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Change"
    static let caseDisplayRepresentations: [SwitchChange: DisplayRepresentation] = [.toggle: "Toggle", .on: "Turn On", .off: "Turn Off"]
}

struct ChangeSettingIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Tweak Setting"
    static let description = IntentDescription("Turns a switch of a tweak on or off without opening jinsb.")
    static let openAppWhenRun = false

    @Parameter(title: "Setting") var setting: TweakSwitch
    @Parameter(title: "Change", default: .toggle) var change: SwitchChange
    static var parameterSummary: some ParameterSummary { Summary("\(\.$change) \(\.$setting)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        prefs_keep_copy()
        let now = (prefs_get(setting.tweak, setting.key) as? NSNumber)?.boolValue ?? false
        let on = change == .toggle ? !now : change == .on
        if on != now { prefs_set(setting.tweak, setting.key, NSNumber(value: on)) }
        return .result(value: on)
    }
}

struct JinsbShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: InjectIntent(), phrases: ["Inject with \(.applicationName)"], shortTitle: "Inject", systemImageName: "syringe")
    }
}
