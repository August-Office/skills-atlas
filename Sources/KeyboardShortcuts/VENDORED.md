# KeyboardShortcuts (vendored)

[KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) 1.15.0 by Sindre Sorhus, MIT (see LICENSE).

Vendored rather than added as a package because:
- later releases use `#Preview` macros, which need Xcode, and Atlas builds with the Command Line Tools;
- its strings live in a SwiftPM resource bundle, and SwiftPM's bundle lookup fails in a signed app on
  another Mac. The English strings are inlined in `Utilities.swift` instead (the only change).
