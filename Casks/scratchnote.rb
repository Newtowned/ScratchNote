cask "scratchnote" do
  version "1.1.0"
  sha256 "c8f1d3ea885e0383c7d50949c1243cce112e1ccb6d20dfd3a5e6fb8693594b59"

  url "https://github.com/Newtowned/ScratchNote/releases/download/v#{version}/ScratchNote-#{version}.zip"
  name "ScratchNote"
  desc "Minimal overlay scratchpad with a vim mode and live Markdown"
  homepage "https://github.com/Newtowned/ScratchNote"

  depends_on macos: :ventura

  app "ScratchNote.app"

  # The app is not notarized: remove the quarantine flag so macOS lets it open.
  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/ScratchNote.app"]
  end

  uninstall quit: "app.scratchnote"

  zap trash: [
    "~/.config/scratchnote",
    "~/Library/Application Support/ScratchNote",
  ]
end
