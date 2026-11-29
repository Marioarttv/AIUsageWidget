import AppKit
import UsageCore

let arguments = CommandLine.arguments
if arguments.contains("--check") {
    signal(SIGPIPE, SIG_IGN)
    Task {
        // Checks Claude, every tracked ChatGPT/Codex sign-in (using the widget's saved account choices), and Antigravity.
        let defaults = UserDefaults.standard
        let accounts = CodexAccounts.tracked(CodexAccounts.discover(folders: defaults.stringArray(forKey: "codexFolders") ?? []),
                                             on: Set(defaults.stringArray(forKey: "codexAccountsOn") ?? []),
                                             off: Set(defaults.stringArray(forKey: "codexAccountsOff") ?? []))
        let results = await withTaskGroup(of: (String, String?, ProviderResult).self) { group in
            group.addTask { ("claude", nil, await ClaudeProvider().refresh()) }
            // Antigravity is checked when its CLI is installed and the widget shows it.
            if defaults.object(forKey: "showAntigravity") as? Bool ?? true, AntigravityCLI.executable() != nil {
                let workspace = UsageModel.dataDirectory.appendingPathComponent("antigravity-workspace")
                group.addTask { ("antigravity", nil, await AntigravityProvider(workspace: workspace).refresh()) }
            }
            for account in accounts {
                group.addTask { (account.source.id, account.email, await CodexProvider(home: account.home).refresh()) }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        var report: [String: Any] = [:]
        var ok = true
        for (id, account, result) in results {
            var entry: [String: Any]
            switch result {
            case .reading(let snapshot): entry = ["connected": true, "windowCount": snapshot.windows.count]
            case .failure(let status): entry = ["connected": false, "status": status]; ok = false
            case .skipped: entry = ["connected": false, "status": "Skipped"]; ok = false
            }
            if let account { entry["account"] = account }
            report[id] = entry
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([10]))
        }
        exit(ok ? 0 : 1)
    }
    RunLoop.main.run()
} else if arguments.contains("--list-credit-accounts") {
    // Ids, services, labels and whether a key is stored; never a key.
    let data = try? JSONSerialization.data(withJSONObject: SubscriptionsModel.listAccounts(), options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write((data ?? Data()) + Data([10]))
    exit(0)
} else if let index = arguments.firstIndex(of: "--import-credit-accounts"), let path = arguments.dropFirst(index + 1).first {
    // Adds or replaces Subscriptions & Credits accounts from a JSON file. Quit the widget first.
    do {
        let count = try SubscriptionsModel.importAccounts(from: URL(fileURLWithPath: path))
        print("Imported \(count) account\(count == 1 ? "" : "s")")
        exit(0)
    } catch { FileHandle.standardError.write(Data("import failed: \(error)\n".utf8)); exit(1) }
} else if let index = arguments.firstIndex(of: "--set-credit-key"), let account = arguments.dropFirst(index + 1).first {
    // Reads an API key from standard input into the account's Keychain item, so the app itself owns the item.
    // Only from a pipe or file (never typed, where it would echo), for an existing account that uses a key; first line only.
    func fail(_ text: String) -> Never { FileHandle.standardError.write(Data((text + "\n").utf8)); exit(1) }
    if isatty(STDIN_FILENO) != 0 { fail("pipe the key in, e.g. --set-credit-key <id> < keyfile") }
    guard SubscriptionsModel.listAccounts().contains(where: { ($0["id"] as? String) == account && ($0["readsKey"] as? Bool) == true })
    else { fail("no account \(account) that uses an API key (see --list-credit-accounts)") }
    let input = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let key = input.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    // A whole .env line (NAME=value) is refused; a key may itself contain "=".
    guard !key.contains(" "), key.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) == nil,
          CreditKeychain.save(key, account: account) else { fail("no key saved") }
    print("Key saved for \(account)")
    exit(0)
} else if let index = arguments.firstIndex(of: "--render-demo") {
    let folder = URL(fileURLWithPath: arguments.dropFirst(index + 1).first ?? ".", isDirectory: true)
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        do { try DemoRender.run(folder: folder); exit(0) } catch {
            FileHandle.standardError.write(Data("render-demo: \(error)\n".utf8)); exit(1)
        }
    }
} else {
    let bundleID = Bundle.main.bundleIdentifier ?? "com.mariomanzocco.aiusagewidget"
    let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { $0.processIdentifier != getpid() }
    if arguments.contains("--diagnostics") || arguments.contains("--subscriptions") || other != nil {
        let command = arguments.contains("--diagnostics") ? "diagnostics" : arguments.contains("--subscriptions") ? "subscriptions" : "show"
        DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.mariomanzocco.aiusagewidget.command"),
            object: command, userInfo: nil, deliverImmediately: true)
        exit(0)
    }
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
