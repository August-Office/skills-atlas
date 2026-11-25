# Highlightr (vendored)

[Highlightr](https://github.com/raspu/Highlightr) 2.3.0 by Juan Pablo Illanes, MIT (see LICENSE). It runs
[highlight.js](https://highlightjs.org) (BSD-3-Clause, see `Sources/SkillsAtlas/Highlightr/LICENSE-highlight.js`)
locally in JavaScriptCore.

Vendored rather than added as a package because its JavaScript and themes live in a SwiftPM resource
bundle, and SwiftPM's bundle lookup fails in a signed app on another Mac. The only change: `Highlightr`
reads its assets from `Highlightr.resourcesFolder`, which Atlas points at its own
`Resources/Highlightr` folder (copied by scripts/build-app.sh).
Atlas keeps only the themes it uses: stackoverflow-light and stackoverflow-dark, plus pojoaque, which Highlightr's init loads by default.
