# Skills Atlas website

The landing page for Skills Atlas. It's one static HTML file with no build step and no dependencies to install.

```
site/
  index.html   the whole page: markup, styles and script
  icon.svg     favicon and nav mark (the app icon, from assets/icon.svg)
  og.png       1200×630 share image
  logos/       agent marks, a light and a dark PNG for each
```

## Run it locally

```sh
python3 -m http.server -d site 8000
```

Then open http://localhost:8000. Opening `index.html` straight from disk works too, but the copy button needs a
server because browsers limit the clipboard on `file://` pages.

## Deploy

Upload the `site` folder as is to any static host, such as GitHub Pages, Netlify, Vercel or S3. Before you go live:

- Make `og:image` in `index.html` an absolute URL, for example `https://example.com/og.png`. Most share previews
  (X, Slack, LinkedIn, iMessage) ignore relative image paths.
- Check that the Download links still point at the latest GitHub release.

## How the page works

- **Theme.** Colours mirror `AtlasColor` in `Sources/SkillsAtlas/AtlasStyle.swift`. The page follows the system's
  light or dark setting and switches live. Logos come in a pair and swap with the theme.
- **The orb.** A port of `AtlasOrb` from `Sources/SkillsAtlas/AtlasArt.swift`: the same Bayer dithering, aura bands
  and breath. `shade()` draws it, and the `ORB` constants match `OrbMotion` in the app.
- **Animation timing.** Every timing value is a named constant near the top of the script (`TIMING`, `ORB`,
  `ECLIPSE`, `HEAD`, `WINDOW_TIMING`), and a short storyboard comment above each one says what happens when.
- **The app mock.** Rebuilt from the library view (`SkillRow.swift`, `SkillInspector.swift`, `AgentRegistry.swift`)
  and checked against `Tests/Snapshots/library-*.png`. Skill names and counts are sample data. "Fixture Author" is
  the name the app's own test snapshots use.
- **Without JavaScript.** Content is only hidden for animation when the `js` class is on `<html>`, so the page still
  reads fine if the script doesn't run.
- **Reduced motion.** With Reduce Motion on, the intro, breath, wave and scrolling agent strip are all off.

## Third-party assets

- **Fonts.** Geist, Geist Mono and Geist Pixel, loaded from Google Fonts under the SIL Open Font License.
- **Agent logos.** From [Lobe Icons](https://icons.lobehub.com/), `@lobehub/icons-static-png` 2.12.0, the same set and
  version the app bundles. MIT licensed; see `logos/LICENSE-LobeHub.txt`. The marks belong to their owners.
  Continue, Factory Droid, Augment, Pi and Zed have no mark in that set, so the page shows a letter tile instead.
- **iCloud.** Apple's iCloud mark can't be used, so the page shows the plain cloud symbol the app itself uses.
