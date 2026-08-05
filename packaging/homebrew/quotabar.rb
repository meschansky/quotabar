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

  # QuotaBar is a menu-bar app with no Dock icon, so an install that ends at
  # the shell leaves nothing on screen to click. Opening it here is what makes
  # the first-run welcome window appear. It reads nothing until the user
  # finishes onboarding.
  postflight do
    system_command "/usr/bin/open", args: ["-a", "#{appdir}/QuotaBar.app"]
  end

  caveats <<~EOS
    QuotaBar runs in the menu bar — look for the bar-chart icon at the top
    right. There is no Dock icon and no `quotabar` terminal command.

    To open it again later:
      open -a QuotaBar

    QuotaBar reads the usage your AI CLIs already keep locally. Each one has
    to be signed in on its own: run `claude` and type /login, or run `codex`,
    `grok` or `gemini` and sign in there. QuotaBar never signs in for you.
  EOS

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
