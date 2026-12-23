import Foundation

/// App names as people say them. Some apps carry invisible characters in theirs (WhatsApp does), and recognisers write "what's app".
public enum AppName {
    public static func squash(_ s: String) -> String { String(ScreenState.fold(s).filter { $0.isLetter || $0.isNumber }) }
    static func words(_ s: String) -> [String] { ScreenState.fold(s).split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    public static func same(_ a: String, _ b: String) -> Bool { let x = squash(a); return !x.isEmpty && x == squash(b) }

    /// "chrome" for Google Chrome, "what's app" for WhatsApp.
    static func means(_ spoken: String, _ app: String) -> Bool {
        if same(spoken, app) { return true }
        let said = words(spoken), name = Set(words(app))
        return !said.isEmpty && said.allSatisfy(name.contains)
    }

    static let opener = #"^(?:(?:please|hey|ok|okay|now|so|um|uh|just|space ?walk|can you|could you|would you|i want you to|let's|go ahead and)[ ,]+)*(?:open up|open|launch|start|switch to|go to|bring up|show me|get)\s+(?:the |my )?(.+?)(?: app| application)?(?: open)?(?: for me)?(?: now)?(?: please)?[.!?]*$"#

    /// The whole request is "open this app": once it is open, there is nothing left to do.
    static func isAllOf(_ request: String, _ app: String) -> Bool {
        let r = request.replacingOccurrences(of: "’", with: "'")
        guard let rx = try? NSRegularExpression(pattern: opener, options: .caseInsensitive),
              let m = rx.firstMatch(in: r, range: NSRange(location: 0, length: (r as NSString).length)) else { return false }
        let name = (r as NSString).substring(with: m.range(at: 1))
        return means(name, app) || same(name + " app", app)     // "what's app": here "app" belongs to the name
    }

    /// What people say when they need an app without naming it.
    static let uses: [(app: String, words: String)] = [
        ("mail|outlook|spark|airmail|mimestream", "e-?mail|mail|inbox|message|send|reply|forward|write to"),
        ("messages|whatsapp|telegram|signal|slack|discord|teams|messenger", "message|text|chat|tell|send|reply|dm|let .+ know"),
        ("calendar|fantastical", "calendar|event|meeting|appointment|schedule|book|invite|remind|free|busy"),
        ("reminders|things|todoist|omnifocus", "remind|to-?do|task|list"),
        ("notes|textedit|pages|word|obsidian|notion|bear", "note|write|jot|document|letter|draft|list|paste|save"),
        ("numbers|excel", "spreadsheet|table|sheet|sum"), ("keynote|powerpoint", "slide|deck|presentation"),
        ("music|spotify|podcasts|tv", "play|song|music|album|listen|podcast|episode|watch"), ("maps", "map|direction|route|way to|near|address|drive"),
        ("photos|preview|quicktime", "photo|picture|image|pdf|video|movie"), ("finder", "file|folder|download|document|desktop|trash"),
        ("settings|preferences", "setting|preference|wi-?fi|bluetooth|volume|brightness|display|dark mode|light mode|wallpaper|network|sound|notification|battery"),
        ("calculator", "calculate|plus|minus|times|divided|percent"), ("contacts", "contact|phone number|address"), ("facetime|phone|zoom|teams|meet", "call|meeting|join|ring"),
        ("clock", "timer|alarm|stopwatch"), ("weather", "weather|rain|forecast|temperature"), ("translate", "translate"), ("terminal|iterm|warp|ghostty", "command|terminal|shell|run"),
        ("app store", "install|app store|update"),
    ]
    static let web = #"\b(web|internet|online|google|browser|site|website|page|url|link|tab|search|look up|look for|find out|youtube|flights?|hotels?|news|wikipedia)\b|\w\.(com|org|net|io|co|dev|ai|app)\b"#

    /// Whether the user's words give a reason to open this app.
    static func wanted(_ app: String, in said: String, browser: Bool) -> Bool {
        func hit(_ s: String, _ rx: String) -> Bool { s.range(of: rx, options: [.regularExpression, .caseInsensitive]) != nil }
        let name = squash(app)
        if name.isEmpty || squash(said).contains(name) { return true }
        let spoken = Set(words(said))
        if words(app).contains(where: { $0.count > 2 && !["app", "the", "for", "microsoft", "google", "apple", "system"].contains($0) && spoken.contains($0) }) { return true }
        if browser { return hit(said, web) }
        return uses.contains { hit(ScreenState.fold(app), "\\b(\($0.app))\\b") && hit(said, "\\b(\($0.words))") }
    }
}
