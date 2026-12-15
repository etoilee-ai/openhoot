cask "openhoot" do
  arch arm: "arm64", intel: "x64"

  version :latest
  sha256 :no_check

  url "https://github.com/etoilee-ai/openhoot/releases/latest/download/openhoot-macos-#{arch}.dmg"
  name "OpenHoot"
  desc "Offline dictation and voice assistant"
  homepage "https://openhoot.ai/"

  depends_on macos: :sequoia

  app "OpenHoot.app"
end
