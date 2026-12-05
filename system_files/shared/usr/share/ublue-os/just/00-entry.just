set allow-duplicate-recipes
set ignore-comments

# Just resolves duplicate recipes from the shallower import first. Keep the
# optional distro file before Common so distro recipes override shared ones.
# This requires just >= 1.56, which preserves the import-depth distinction.
import? "/usr/share/ublue-os/just/90-distro.just"
import? "/usr/share/ublue-os/just/00-common.just"
