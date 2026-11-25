# Template for the Skills Atlas Homebrew cask. The release workflow fills in `version` and `sha256`
# (scripts/render-cask.sh) and attaches the result to the GitHub release as skills-atlas.rb.
# See docs/RELEASING.md for publishing it in a tap or submitting it to homebrew/cask.
cask "skills-atlas" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/August-Office/skills-atlas/releases/download/v#{version}/SkillsAtlas-#{version}.dmg"
  name "Skills Atlas"
  desc "Browse, compare and install the skills your coding agents read"
  homepage "https://github.com/August-Office/skills-atlas"

  livecheck do
    url "https://github.com/August-Office/skills-atlas/releases/latest/download/appcast.xml"
    strategy :sparkle, &:short_version
  end

  auto_updates true
  depends_on macos: :sonoma

  app "Skills Atlas.app"

  # Skills themselves live in each agent's folders and in iCloud Drive, and are never removed.
  zap trash: [
    "~/Library/Application Support/Skills Atlas",
    "~/Library/Caches/com.augustoffice.SkillsAtlas",
    "~/Library/HTTPStorages/com.augustoffice.SkillsAtlas",
    "~/Library/Preferences/com.augustoffice.SkillsAtlas.plist",
    "~/Library/Saved Application State/com.augustoffice.SkillsAtlas.savedState",
  ]
end
