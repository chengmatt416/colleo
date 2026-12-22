# Homebrew cask template, filled at release: the Release workflow sets `version`
# and `sha256` (the SHA-256 of Colleo-macOS.dmg as listed in SHA256SUMS) and
# attaches the filled colleo.rb to the release. The zero placeholder below
# never matches a real download, so an unfilled cask fails closed.
cask "colleo" do
  version "0.0.0"
  sha256 "0000000000000000000000000000000000000000000000000000000000000000"

  url "https://github.com/chengmatt416/colleo/releases/download/v#{version}/Colleo-macOS.dmg",
      verified: "github.com/chengmatt416/colleo/"
  name "Colleo"
  desc "Open-source voice and screen agent that clicks and types in your apps"
  homepage "https://colleo.ideastone.tech/"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "Colleo.app"

  zap trash: [
    "~/.config/colleo",
    "~/.colleo",
    "~/Library/Application Support/Colleo",
    "~/Library/Logs/Colleo",
    "~/Library/Preferences/ai.colleo.app.plist",
  ]

  caveats <<~EOS
    Colleo is not notarized yet. The first time you open it, macOS blocks it:
    open System Settings > Privacy & Security and click Open Anyway.
  EOS
end
