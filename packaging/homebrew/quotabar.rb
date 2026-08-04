# Homebrew cask for QuotaBar.
#
# This is the source of truth; copy it to the tap repository at
# github.com/bbastia/homebrew-tap under Casks/quotabar.rb when releasing, and
# update `version` and `sha256` (shasum -a 256 on the notarised DMG).
#
#   brew install --cask bbastia/tap/quotabar
#
# Once the project is notable enough for homebrew/homebrew-cask, the same file
# can be submitted there and the tap becomes unnecessary.
cask "quotabar" do
  version "1.1.0"
  # shasum -a 256 of the notarised QuotaBar-1.1.0.dmg published on the v1.1.0
  # release. Verified to contain QuotaBar.app, signed by Developer ID
  # Application: Biswajit Bastia (8Z3H6QBCHK) and accepted by Gatekeeper.
  sha256 "d953322d5372a919afbcb01c85e67270944deb05b8bcdb0f9b2272e1b8f419e8"

  url "https://github.com/bbastia/quotabar/releases/download/v#{version}/QuotaBar-#{version}.dmg",
      verified: "github.com/bbastia/quotabar/"
  name "QuotaBar"
  desc "Menu-bar app showing AI CLI quota, burn rate and subscription value"
  homepage "https://quotabar.app/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :ventura

  app "QuotaBar.app"

  # Everything the app has ever written, so `brew uninstall --zap` leaves
  # nothing behind. Deliberately does NOT touch ~/.claude, ~/.codex, ~/.grok or
  # ~/.gemini — those belong to other tools and were only ever read.
  zap trash: [
    "~/Library/Application Support/app.quotabar.QuotaBar",
    "~/Library/Caches/app.quotabar.QuotaBar",
    "~/Library/HTTPStorages/app.quotabar.QuotaBar",
    "~/Library/Preferences/app.quotabar.QuotaBar.plist",
  ]
end
