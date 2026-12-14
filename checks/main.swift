let names = ["Visual Studio Code", "Safari", "System Settings", "Slack", "Google Chrome",
             "Calculator", "Calendar", "WebStorm", "Activity Monitor", "Screenshot"]

func best(_ query: String) -> String? {
    names.compactMap { name in fuzzyScore(query, name).map { (name, $0) } }.max { $0.1 < $1.1 }?.0
}

let expected = ["saf": "Safari", "vsc": "Visual Studio Code", "code": "Visual Studio Code",
                "chr": "Google Chrome", "ws": "WebStorm", "am": "Activity Monitor",
                "cal": "Calendar", "calc": "Calculator", "sset": "System Settings", "monitor": "Activity Monitor"]
for (query, name) in expected {
    precondition(best(query) == name, "\(query) -> \(best(query) ?? "nil"), expected \(name)")
}
precondition(fuzzyScore("xyz", "Safari") == nil)
print("fuzzy ok")

func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }
let math: [String: Double] = ["2+2": 4, "2 + 3 * 4": 14, "(2+3)*4": 20, "-2^2": -4, "2^3^2": 512, "10/4": 2.5,
                              "150 + 10%": 165, "150 - 10%": 135, "20% of 150": 30, "20% off 150": 120,
                              "50 * 10%": 5, "1,000 x 3": 3000, "10%": 0.1, "-(3 - 5)": 2, "90+2=": 92, "=5*2": 10]
for (query, answer) in math {
    precondition(near(Calculator.evaluate(query), answer), "\(query) -> \(String(describing: Calculator.evaluate(query)))")
}
for query in ["safari", "1password", "42", "5/0", "2 +", "x", "=", "42="] {
    precondition(Calculator.evaluate(query) == nil, "\(query) should not be math")
}

let rates = ["USD": 1.0, "INR": 80, "EUR": 0.5]
let money: [String: Double] = ["100 usd to inr": 8000, "$50 in eur": 25, "10 EUR to usd": 20, "2*50 usd to ₹": 8000, "1,000 inr in usd": 12.5]
for (query, answer) in money {
    precondition(near(Currency.convert(query, rates: rates)?.value, answer), "\(query) -> \(String(describing: Currency.convert(query, rates: rates)))")
}
precondition(Currency.convert("100 usd to xyz", rates: rates) == nil)
precondition(Currency.convert("open in xcode", rates: rates) == nil)
print("calculator ok")

let gigabyte: UInt64 = 1 << 30
func reading(_ at: Double, _ pressure: MemoryPressure, swap: UInt64 = 0, _ hogs: [Hog]) -> LoadReading {
    LoadReading(at: at, pressure: pressure, swapUsed: swap, hogs: hogs)
}
// The real freeze: Rook's own process was small, its video decoder, network and tab services held 54 GB at 0% CPU.
let rook = Hog(key: "/Applications/Rook.app", name: "Rook", processes: [
    HogProcess(pid: 10, memory: gigabyte / 2, cpu: 0), HogProcess(pid: 11, memory: 28 * gigabyte, cpu: 0),
    HogProcess(pid: 12, memory: 15 * gigabyte, cpu: 0), HogProcess(pid: 13, memory: 11 * gigabyte, cpu: 0),
])
let terminal = Hog(key: "/Applications/Ghostty.app", name: "Ghostty", processes: [HogProcess(pid: 20, memory: gigabyte / 2, cpu: 5)])
var alarm = LoadAlarm(ram: 24 * gigabyte)
precondition(alarm.check(reading(0, .critical, [rook, terminal])) == nil, "critical pressure must last 30 s first")
precondition(alarm.check(reading(25, .critical, [rook, terminal])) == nil)
let freeze = alarm.check(reading(30, .critical, [rook, terminal]))
precondition(freeze?.title == "Rook is using 54.5 GB", "\(String(describing: freeze))")
precondition(freeze?.pids == [10, 11, 12, 13], "no single service holds most of it, so the whole app goes")
precondition(alarm.check(reading(35, .critical, [rook, terminal])) == nil, "no second notification inside the cooldown")
precondition(alarm.check(reading(30 + 31 * 60, .critical, [rook, terminal]))?.key == rook.key, "warns again after the cooldown")

alarm = LoadAlarm(ram: 24 * gigabyte)
for at in stride(from: 0.0, through: 60, by: 5) {
    precondition(alarm.check(reading(at, .critical, [terminal])) == nil, "pressure with no big app names nobody")
}
alarm = LoadAlarm(ram: 24 * gigabyte)
var swapped: LoadWarning?
for at in stride(from: 0.0, through: 60, by: 5) {
    swapped = alarm.check(reading(at, .normal, swap: UInt64(at) * gigabyte / 20, [rook])) ?? swapped
}
// Seen live: Rook grew 1 GB every 2 s while the kernel reported normal pressure much of the time.
precondition(swapped?.key == rook.key, "swap growing 3 GB a minute counts, whatever the pressure level says")
alarm = LoadAlarm(ram: 24 * gigabyte)
for at in stride(from: 0.0, through: 120, by: 5) {
    precondition(alarm.check(reading(at, .warning, swap: 40 * gigabyte, [rook])) == nil, "warning pressure with flat swap is normal use")
}
alarm = LoadAlarm(ram: 24 * gigabyte)
precondition(alarm.check(reading(0, .critical, [rook])) == nil)
precondition(alarm.check(reading(20, .normal, [rook])) == nil)
precondition(alarm.check(reading(40, .critical, [rook])) == nil, "a dip back to normal restarts the 30 s")

let chrome = Hog(key: "/Applications/Google Chrome.app", name: "Google Chrome", processes: [
    HogProcess(pid: 30, memory: gigabyte, cpu: 3), HogProcess(pid: 31, memory: gigabyte / 2, cpu: 99), HogProcess(pid: 32, memory: gigabyte / 2, cpu: 1),
])
alarm = LoadAlarm(ram: 24 * gigabyte)
var spinning: LoadWarning?
for at in stride(from: 0.0, through: 115, by: 5) {
    precondition(alarm.check(reading(at, .normal, [chrome, terminal])) == nil, "a busy core needs two minutes")
}
spinning = alarm.check(reading(120, .normal, [chrome, terminal]))
precondition(spinning?.title == "Google Chrome is using 103% CPU" && spinning?.pids == [31], "one renderer spinning: kill that renderer only")
let calm = Hog(key: chrome.key, name: chrome.name, processes: [HogProcess(pid: 30, memory: gigabyte, cpu: 10)])
alarm = LoadAlarm(ram: 24 * gigabyte)
_ = alarm.check(reading(0, .normal, [chrome]))
_ = alarm.check(reading(60, .normal, [calm]))
precondition(alarm.check(reading(150, .normal, [chrome])) == nil, "a quiet moment restarts the two minutes")
let spinner = Hog(key: "4242", name: "spin", processes: [HogProcess(pid: 4242, memory: gigabyte / 100, cpu: 200)])
alarm = LoadAlarm(ram: 24 * gigabyte)
_ = alarm.check(reading(0, .normal, [chrome]))
_ = alarm.check(reading(60, .normal, [chrome, spinner]))
precondition(alarm.check(reading(120, .normal, [chrome, spinner]))?.key == chrome.key, "a busier newcomer does not reset the app already spinning")
precondition(alarm.check(reading(175, .normal, [chrome, spinner])) == nil, "each app counts its own two minutes")
precondition(alarm.check(reading(180, .normal, [chrome, spinner]))?.title == "spin is using 200% CPU")
let busierChrome = Hog(key: chrome.key, name: chrome.name, processes: [HogProcess(pid: 31, memory: gigabyte, cpu: 300)])
alarm = LoadAlarm(ram: 24 * gigabyte)
_ = alarm.check(reading(0, .normal, [busierChrome]))
precondition(alarm.check(reading(120, .normal, [busierChrome]))?.key == chrome.key)
_ = alarm.check(reading(125, .normal, [busierChrome, spinner]))
precondition(alarm.check(reading(245, .normal, [busierChrome, spinner]))?.key == spinner.key, "an app already warned about does not hide the next one")
var pages = HeavyPages(ram: 24 * gigabyte)
let swappedPage = HogProcess(pid: 13, memory: 7 * gigabyte, cpu: 0)
let gmail = HogProcess(pid: 14, memory: gigabyte, cpu: 2)
precondition(pages.check([swappedPage, gmail], at: 0).isEmpty && pages.check([swappedPage, gmail], at: 5).isEmpty, "a page over 6 GB gets 10 s")
let told = pages.check([swappedPage, gmail], at: 10)
precondition(told.map(\.page.pid) == [13] && told.first?.seconds == 10, "then Rook hears about that page only")
precondition(pages.check([swappedPage, gmail], at: 15).isEmpty, "not on every reading")
precondition(pages.check([swappedPage, gmail], at: 20).first?.seconds == 20, "but again every 10 s while it stays over, in case Rook missed it")
_ = pages.check([HogProcess(pid: 13, memory: gigabyte, cpu: 0)], at: 25)
precondition(pages.check([swappedPage], at: 30).isEmpty, "dropping back under starts the 10 s again")
print("load alarm ok")
