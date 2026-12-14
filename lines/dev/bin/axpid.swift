// Presses a status-menu item of one process, found by pid (#208/#216). Built and run by factory/bin/menu.sh.
// System Events finds a process by name, and every unbundled tobi-host has the same name, so its presses can land on
// another run's app. This opens the app by pid and checks the pid of the status item and of the item it presses.
// usage: axpid <pid> list | press <item> [<subitem>]
// exit 0 done · 2 no menu (the app is gone, or no Accessibility permission) · 3 belongs to another pid, nothing pressed · 4 no such item
import ApplicationServices
import Foundation

func attr(_ e: AXUIElement, _ name: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func title(_ e: AXUIElement) -> String { (attr(e, kAXTitleAttribute) as? String) ?? "" }
func owner(_ e: AXUIElement) -> pid_t { var p: pid_t = 0; AXUIElementGetPid(e, &p); return p }

let args = CommandLine.arguments
guard args.count >= 3, let pid = pid_t(args[1]), args[2] == "list" || (args[2] == "press" && args.count >= 4) else {
    print("usage: axpid <pid> list | press <item> [<subitem>]"); exit(1)
}
let app = AXUIElementCreateApplication(pid)
guard let barObj = attr(app, "AXExtrasMenuBar") else { print("no extras menu bar (trusted=\(AXIsProcessTrusted()))"); exit(2) }
let bar = barObj as! AXUIElement
guard let item = kids(bar).first else { print("no status item"); exit(2) }
guard owner(item) == pid else { print("status item belongs to pid \(owner(item)), not \(pid); nothing pressed"); exit(3) }
guard let menu = kids(item).first else { print("no menu"); exit(2) }

if args[2] == "list" {
    var out = "pid=\(pid) :: "
    for mi in kids(menu) {
        let t = title(mi); if t.isEmpty { continue }
        out += t
        if let sub = kids(mi).first {
            let subs = kids(sub).map { (attr($0, "AXMenuItemMarkChar") != nil ? "*" : "") + title($0) }
            if !subs.isEmpty { out += " > " + subs.joined(separator: ",") }
        }
        out += " | "
    }
    print(out)
    exit(0)
}
guard var target = kids(menu).first(where: { title($0) == args[3] }) else { print("no item \(args[3])"); exit(4) }
if args.count > 4 {
    guard let sub = kids(target).first, let t2 = kids(sub).first(where: { title($0) == args[4] }) else { print("no subitem \(args[4])"); exit(4) }
    target = t2
}
guard owner(target) == pid else { print("item belongs to pid \(owner(target)), not \(pid); nothing pressed"); exit(3) }
let r = AXUIElementPerformAction(target, kAXPressAction as CFString)
print("pressed \(title(target)) on pid \(pid) result=\(r.rawValue)")
exit(r == .success ? 0 : 2)
