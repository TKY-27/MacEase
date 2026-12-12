import AppKit

// Finder can invoke actions off-main.
nonisolated func invokeActions(on principal: FinderSyncExtension, sender: NSMenuItem) {
    principal.runEntry(sender)
    principal.runCommand(sender)
    principal.openHost(sender)
}
