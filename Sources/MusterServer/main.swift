import Foundation
import MusterCore

/// `muster-server`: `run` is the server, and everything else is a command to one that is running, over its
/// private socket (ADR 0078, docs/muster-server.md).

let usage = """
muster-server run [--config FILE]         start the server
muster-server check [--config FILE]       say whether the configuration makes sense
muster-server restore COPY [--config FILE]  put a copy back, with the server stopped

Commands to the server that is running:
  health                                  exits 0 only when it is well (--ready: and can work)
  teammates
  send TEAMMATE TEXT [--id UUID]          the same id twice is one message
  messages TEAMMATE [--limit N]
  card ID                                 everything a yes would be for
  approve ID | deny ID
  stop TEAMMATE
  unblock TEAMMATE                        you looked, and it may go on by itself again
  events [--after N] [--limit N]
  jobs
  routines
  routine-add TEAMMATE TITLE TEXT (--daily HH:MM [--days mon,thu] | --every-minutes N) [--act]
  routine-set ID (--on | --off | --act)
  routine-remove ID
  backup FILE
  resume                                  after a restore
Options: --socket PATH (or MUSTER_CONTROL), --config FILE (or MUSTER_CONFIG)
"""

func fail(_ text: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

/// Kept so that they go on listening.
var signals: [any DispatchSourceSignal] = []
var words = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let at = words.firstIndex(of: name) else { return nil }
    guard at + 1 < words.count else { fail("\(name) needs a value.", 2) }
    defer { words.removeSubrange(at...(at + 1)) }
    return words[at + 1]
}
@MainActor func flag(_ name: String) -> Bool {
    guard let at = words.firstIndex(of: name) else { return false }
    words.remove(at: at)
    return true
}
@MainActor func number(_ name: String) -> Int? {
    guard let text = option(name) else { return nil }
    guard let value = Int(text) else { fail("\(name) needs a number.", 2) }
    return value
}

let environment = ProcessInfo.processInfo.environment
let configurationFile = option("--config") ?? environment["MUSTER_CONFIG"] ?? "/etc/muster/server.json"
let socketPath = option("--socket") ?? environment["MUSTER_CONTROL"] ?? "/run/muster-server/control.sock"
guard let command = words.first, !["help", "--help", "-h"].contains(command) else {
    print(usage)
    exit(words.isEmpty ? 2 : 0)
}
words.removeFirst()

@MainActor func take(_ what: String) -> String {
    guard !words.isEmpty else { fail("\(command) needs \(what).", 2) }
    return words.removeFirst()
}

func ask(_ request: ControlRequest) -> JSONValue {
    do {
        switch try MusterServer.ask(request, at: socketPath) {
        case let .success(result): return result
        case let .failure(why): fail(why)
        }
    } catch { fail(error.localizedDescription) }
}

func show(_ value: JSONValue) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: (try? encoder.encode(value)) ?? Data(), as: UTF8.self))
}

@MainActor func schedule() -> Schedule {
    if let minutes = number("--every-minutes") { return .every(minutes: minutes) }
    guard let time = option("--daily") else { fail("Say --daily HH:MM or --every-minutes N.", 2) }
    let parts = time.split(separator: ":").compactMap { Int($0) }
    guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { fail("--daily is HH:MM.", 2) }
    let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
    let days = option("--days")?.lowercased().split(separator: ",").map { name -> Int in
        guard let at = names.firstIndex(of: String(name)) else { fail("--days takes mon,tue,wed,thu,fri,sat,sun.", 2) }
        return at + 1
    }
    return .daily(hour: parts[0], minute: parts[1], weekdays: Set(days ?? []))
}

switch command {
case "run":
    // Whatever it makes is for its own user.
    umask(0o077)
    do {
        let server = MusterServer(try ServerConfiguration.read(configurationFile))
        try await server.start()
        // Docker and systemd ask with SIGTERM and then kill. What is open is on disk either way.
        let (ended, end) = AsyncStream<Void>.makeStream()
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { end.finish() }
            source.resume()
            signals.append(source)
        }
        for await _ in ended {}
        server.stop()
        exit(0)
    } catch { fail(error.localizedDescription) }
case "check":
    do {
        _ = try ServerConfiguration.read(configurationFile)
        print("The configuration makes sense.")
    } catch { fail(error.localizedDescription) }
case "restore":
    do {
        let kept = try MusterServer.restore(take("the copy's path"), with: ServerConfiguration.read(configurationFile))
        print("Restored. " + (kept.map { "What was there is kept as \($0)." } ?? "There was nothing before."))
        print("It starts held: look at it, then say `muster-server resume`, and turn on each routine you want.")
    } catch { fail(error.localizedDescription) }
case "health":
    let ready = flag("--ready")
    let result = ask(ControlRequest("health"))
    show(result)
    guard case let .object(fields) = result, fields[ready ? "ready" : "ok"] == .bool(true) else { exit(1) }
case "teammates", "jobs", "routines", "resume":
    show(ask(ControlRequest(command)))
case "send":
    var request = ControlRequest("send")
    request.id = option("--id") ?? UUID().uuidString
    request.teammate = take("a teammate")
    request.text = take("the text")
    show(ask(request))
case "messages":
    var request = ControlRequest("messages")
    request.limit = number("--limit")
    request.teammate = take("a teammate")
    show(ask(request))
case "card", "approve", "deny":
    var request = ControlRequest(command == "card" ? "card" : "answer")
    request.card = take("a card's id")
    if command != "card" { request.approve = command == "approve" }
    show(ask(request))
case "stop", "unblock":
    var request = ControlRequest(command)
    request.teammate = take("a teammate")
    show(ask(request))
case "events":
    var request = ControlRequest("events")
    request.after = number("--after")
    request.limit = number("--limit")
    show(ask(request))
case "routine-add":
    var request = ControlRequest("routine-add")
    request.schedule = schedule()
    if flag("--act") { request.dryRun = false }
    request.teammate = take("a teammate")
    request.title = take("a title")
    request.text = take("what to do")
    show(ask(request))
case "routine-set":
    var request = ControlRequest("routine-set")
    if flag("--on") { request.enabled = true }
    if flag("--off") { request.enabled = false }
    if flag("--act") { request.dryRun = false }
    request.routine = take("a routine's id")
    show(ask(request))
case "routine-remove":
    var request = ControlRequest("routine-remove")
    request.routine = take("a routine's id")
    show(ask(request))
case "backup":
    var request = ControlRequest("backup")
    request.path = take("where to put the copy")
    show(ask(request))
default:
    fail("There is no command called \(command).\n\n\(usage)", 2)
}
