import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
var a = Array(CommandLine.arguments.dropFirst()), name = "Test Computer", port: UInt16 = 0
let host = FakeHost(); var ask = false
while !a.isEmpty {
    switch a.removeFirst() {
    case "--ask": ask = true
    case "--old": host.old = true
    case "--name" where !a.isEmpty: name = a.removeFirst()
    case "--port" where !a.isEmpty: port = UInt16(a.removeFirst()) ?? 0
    default: print("options: --ask  --old  --name <name>  --port <port>"); exit(2)
    }
}
if ask { host.door = .ask(code: String(format: "%04d", Int.random(in: 0...9999))) }
try host.start(name: name, port: port)
print("“\(name)” listens on 127.0.0.1:\(host.port). Control-C ends it.")
if ask { DispatchQueue.global().async { print("Press Return to click Allow."); if readLine() != nil { host.answer(true); print("Allowed.") } } }
var seen = 0, met = 0, sound = 0
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { _ in
    for c in host.clients.dropFirst(met) { print("hello from \(c.name)\(c.rate > 0 ? ", sends sound at \(c.rate) Hz" : "")") }; met = host.clients.count
    for c in host.commands.dropFirst(seen) { print("  \(c)") }; seen = host.commands.count
    let s = host.soundBytes / (44100 * 4 * 5); if s != sound { sound = s; print("  \(s * 5) seconds of sound so far") }
}
RunLoop.main.run()
