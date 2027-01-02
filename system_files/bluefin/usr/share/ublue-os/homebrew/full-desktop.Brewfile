# full-desktop.Brewfile
# Curated open-source workstation suite for Bluefin
#
# This Brewfile installs a modern, strictly open-source (FLOSS) workstation
# application suite from Flathub and FlatPark. Install with:
#   brew bundle --file=/usr/share/ublue-os/homebrew/full-desktop.Brewfile
#
# Apps with no aarch64 build are wrapped in `if Hardware::CPU.intel?` blocks so
# `brew bundle` skips them on ARM machines instead of reporting failures.
#
# Preinstalled base apps (Firefox, Deja Dup, Pinta, core GNOME apps, etc.)
# live in /usr/share/flatpak/preinstall.d/ and are intentionally not duplicated here.

# Office & Documents
flatpak "ai.storyteller.wordcraft", remote: "flatpark"
flatpak "ai.storyteller.gridcraft", remote: "flatpark"
flatpak "ai.storyteller.deckcraft", remote: "flatpark"
flatpak "ai.storyteller.pdfcraft", remote: "flatpark"

# Creative: Photo, Vector, Design & 3D
flatpak "ai.storyteller.photocraft", remote: "flatpark"
flatpak "ai.storyteller.lightcraft", remote: "flatpark"
flatpak "ai.storyteller.vectorcraft", remote: "flatpark"
flatpak "ai.storyteller.figcraft", remote: "flatpark"
flatpak "ai.storyteller.designcraft", remote: "flatpark"
flatpak "io.github.bherbruck.SolidCraft", remote: "flatpark"
if Hardware::CPU.intel?
  flatpak "org.blender.Blender"
end

# Video, Audio & Production
flatpak "ai.storyteller.filmcraft", remote: "flatpark"
flatpak "ai.storyteller.effectcraft", remote: "flatpark"
flatpak "ai.storyteller.soundcraft", remote: "flatpark"
flatpak "com.github.wwmm.easyeffects"
if Hardware::CPU.intel?
  flatpak "com.etiennelescot.openscreen", remote: "flatpark"
  flatpak "com.obsproject.Studio"
end

# Knowledge, Notes & Communication
flatpak "io.github.billsecond.mailcraft", remote: "flatpark"
flatpak "com.github.flxzt.rnote"
flatpak "org.gnome.gitlab.somas.Apostrophe"
flatpak "com.github.johnfactotum.Foliate"
flatpak "io.github.alainm23.planify"

# Workstation Utilities, AI & Security
flatpak "org.localsend.localsend_app"
flatpak "org.nickvision.tubeconverter"
if Hardware::CPU.intel?
  flatpak "com.filee.app", remote: "flatpark"
  flatpak "com.pais.handy", remote: "flatpark"
  flatpak "io.ente.auth"
end
