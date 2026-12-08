cask "scratchnote" do
  version "1.0.0"
  sha256 "0e9b9cf1bf4e8942f51a85d4aad72fc134ee60557b01efcd7b0ed7cc03f6b3bb"

  url "https://github.com/Newtowned/ScratchNote/releases/download/v#{version}/ScratchNote-#{version}.zip"
  name "ScratchNote"
  desc "Minimal overlay scratchpad with a vim mode and live Markdown"
  homepage "https://github.com/Newtowned/ScratchNote"

  depends_on macos: ">= :ventura"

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
