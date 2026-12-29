import Foundation
import SprigCore
import Testing

@Suite struct SearchPluginTests {
    private let home = "/Users/user"
    private let exampleApp = InstalledApp(
        url: URL(filePath: "/Applications/Example.app"),
        name: "Example",
        bundleID: "com.example.app"
    )

    @Test func decodesAndResolvesPluginCommandsAndOpenInTargets() throws {
        let json = """
        {
          "requiresApp": "com.example.app",
          "commands": [
            {
              "id": "example.open",
              "title": "Open Example",
              "detail": "Example",
              "kind": "Command",
              "verb": "Open",
              "keywords": ["example", "open"],
              "action": { "type": "reopenApp", "fallbackMenuBarItem": "Show Window" }
            },
            {
              "id": "example.quick",
              "title": "Quick Search",
              "action": { "type": "globalShortcut", "shortcut": "CmdOrCtrl+Shift+Space", "fallbackMenuBarItem": "Quick Search" }
            },
            {
              "id": "example.add",
              "title": "Quick Add",
              "prompt": { "placeholder": "Add item…", "verb": "Add", "allowsEmpty": false },
              "action": { "type": "openURLTemplate", "prefix": "example://add?text=" }
            },
            {
              "id": "example.cli",
              "title": "Run Tool",
              "action": { "type": "shell", "executable": "~/.local/bin/example", "arguments": ["run"], "activateApp": true }
            }
          ],
          "openInTargets": [
            {
              "bundleID": "com.example.app",
              "label": "Example",
              "foldersOnly": true,
              "cliExecutable": "~/.local/bin/example",
              "cliArguments": ["open", "{path}"]
            }
          ]
        }
        """
        let plugin = try SearchPlugin.decode(Data(json.utf8))
        let resolved = plugin.resolve(
            appsByBundleID: ["com.example.app": exampleApp],
            homeDirectory: home,
            isExecutable: { $0 == "/Users/user/.local/bin/example" }
        )

        #expect(resolved.commands.count == 4)
        #expect(resolved.commands[0].operation == .reopenApp(exampleApp.url, fallbackMenuBarItem: "Show Window"))
        #expect(resolved.commands[1].operation == .globalShortcut(
            bundleID: "com.example.app",
            appURL: exampleApp.url,
            shortcut: "CmdOrCtrl+Shift+Space",
            fallbackMenuBarItem: "Quick Search"
        ))
        #expect(resolved.commands[2].operation == .openURLTemplate(prefix: "example://add?text=", suffix: "", emptyFallback: nil))
        #expect(resolved.commands[2].prompt == AppCommand.Prompt(placeholder: "Add item…", verb: "Add", allowsEmpty: false))
        #expect(resolved.commands[3].operation == .shell(
            executable: "/Users/user/.local/bin/example",
            arguments: ["run"],
            appendInput: false,
            activateApp: exampleApp.url
        ))
        #expect(resolved.openInTargets == [
            FileOpenTarget(
                bundleID: "com.example.app",
                label: "Example",
                foldersOnly: true,
                cliExecutable: "/Users/user/.local/bin/example",
                cliArguments: ["open", "{path}"]
            ),
        ])
    }

    @Test func skipsPluginWhenRequiredAppOrExecutableIsMissing() throws {
        let json = """
        {
          "requiresApp": "com.example.app",
          "requiresExecutable": "~/.local/bin/example",
          "commands": [
            { "id": "example.copy", "title": "Copy", "action": { "type": "copy", "text": "hi" } }
          ]
        }
        """
        let plugin = try SearchPlugin.decode(Data(json.utf8))

        let missingApp = plugin.resolve(appsByBundleID: [:], homeDirectory: home, isExecutable: { _ in true })
        #expect(missingApp.commands.isEmpty)

        let missingCLI = plugin.resolve(appsByBundleID: ["com.example.app": exampleApp], homeDirectory: home, isExecutable: { _ in false })
        #expect(missingCLI.commands.isEmpty)

        let bothPresent = plugin.resolve(
            appsByBundleID: ["com.example.app": exampleApp],
            homeDirectory: home,
            isExecutable: { $0 == "/Users/user/.local/bin/example" }
        )
        #expect(bothPresent.commands.count == 1)
    }

    @Test func resolvesBrowseCommandsWithNestedChildren() throws {
        let json = """
        {
          "requiresApp": "com.example.app",
          "commands": [
            {
              "id": "example.browse",
              "title": "Browse Items",
              "action": {
                "type": "browseCommands",
                "title": "Items",
                "commands": [
                  {
                    "id": "example.item.1",
                    "title": "First",
                    "searchableAtTopLevel": false,
                    "action": { "type": "copy", "text": "one" }
                  }
                ]
              }
            }
          ]
        }
        """
        let plugin = try SearchPlugin.decode(Data(json.utf8))
        let resolved = plugin.resolve(appsByBundleID: ["com.example.app": exampleApp], homeDirectory: home, isExecutable: { _ in true })

        #expect(resolved.commands.count == 1)
        if case .browseCommands(let title, let appURL, _, let children) = resolved.commands[0].operation {
            #expect(title == "Items")
            #expect(appURL == exampleApp.url)
            #expect(children.count == 1)
            #expect(children[0].title == "First")
            #expect(!children[0].searchableAtTopLevel)
        } else {
            Issue.record("expected browseCommands")
        }
    }
}
