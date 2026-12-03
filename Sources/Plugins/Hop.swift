import AppKit

struct HopPlugin: Plugin {
    func register(in hop: PluginRegistry) {
        hop.add(command: Command(name: "Quit Hop", icon: tile("power", Theme.red)) { NSApp.terminate(nil) })
    }
}
