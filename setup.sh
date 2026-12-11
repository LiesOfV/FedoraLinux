#!/usr/bin/env bash
set -uo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user, not root." >&2
  exit 1
fi

# ---- 1) SETUP

# 1.1 Parallel downloads
grep -q '^max_parallel_downloads' /etc/dnf/dnf.conf || \
  echo "max_parallel_downloads=10" | sudo tee -a /etc/dnf/dnf.conf

sudo dnf upgrade --refresh -y

# 1.2 RPM Fusion
sudo dnf install -y \
  "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
  "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm"

# ---- 2) BACKEND
  
# 2.1 Core graphics and Vulkan (RDNA4 / RX 9060 XT)
sudo dnf install -y \
  linux-firmware \
  mesa-dri-drivers mesa-dri-drivers.i686 \
  mesa-vulkan-drivers mesa-vulkan-drivers.i686 \
  vulkan-loader vulkan-loader.i686 \
  vulkan-tools

# 2.2 Hardware video acceleration
sudo dnf install -y --allowerasing \
  mesa-va-drivers-freeworld mesa-va-drivers-freeworld.i686 \
  libva-utils

# 2.3 Full ffmpeg
sudo dnf swap -y ffmpeg-free ffmpeg --allowerasing || \
  sudo dnf install -y ffmpeg --allowerasing

# 2.4 Codecs and sound groups
sudo dnf group upgrade -y multimedia \
  --setopt="install_weak_deps=False" \
  --exclude=PackageKit-gstreamer-plugin --skip-unavailable
sudo dnf group upgrade -y sound-and-video --skip-unavailable
sudo dnf install -y alsa-lib.i686 alsa-plugins-pulseaudio.i686

# 2.5 Screenshare / PipeWire portals
sudo dnf install -y \
  xdg-desktop-portal xdg-desktop-portal-gnome xdg-desktop-portal-gtk \
  pipewire pipewire-pulseaudio wireplumber

# ---- 3) 

# ---- 4) Browsers

# 4.1 Main browser set-up

URL="https://raw.githubusercontent.com/yokoffing/Betterfox/main/user.js"
BASES=("$HOME/.mozilla/firefox" "$HOME/.config/mozilla/firefox")
 
log() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
 
[[ $EUID -eq 0 ]] && die "Run as your normal user, not root."
 
# 4.1.1 Install Firefox if missing
if rpm -q firefox >/dev/null 2>&1; then
  log "Firefox already installed."
else
  log "Installing Firefox..."
  sudo dnf install -y firefox
fi
 
# 4.1.2 Firefox must be closed
if pgrep -x firefox >/dev/null; then
  pgrep -a -x firefox >&2
  die "Firefox processes still running (listed above). Close Firefox, or run: pkill -x firefox"
fi
 
# 3. Find the active profile
find_profile() {
  local base p
  for base in "${BASES[@]}"; do
    [[ -f "$base/profiles.ini" ]] || continue
    p=$(awk -F= '/^\[Install/{i=1;next} /^\[/{i=0} i && $1=="Default"{print $2; exit}' "$base/profiles.ini")
    [[ -z "$p" ]] && p=$(find "$base" -maxdepth 1 -type d -name '*.default-release' -printf '%f\n' | head -n1)
    [[ -n "$p" ]] && { [[ "$p" = /* ]] && echo "$p" || echo "$base/$p"; return 0; }
  done
  return 1
}
 
PROFILE="$(find_profile || true)"
if [[ -z "$PROFILE" || ! -d "$PROFILE" ]]; then
  log "No profile yet, launching Firefox headless briefly to create one..."
  timeout 15 firefox --headless about:blank || true
  sleep 2
  PROFILE="$(find_profile || true)"
fi
[[ -d "${PROFILE:-}" ]] || die "No Firefox profile found. Open Firefox once, close it, and re-run."
log "Profile: $PROFILE"
 
# 3b. Automatically delete every other profile (never touches $PROFILE)
for base in "${BASES[@]}"; do
  [[ -d "$base" ]] || continue
  while IFS= read -r d; do
    [[ "$d" == "$PROFILE" ]] && continue
    name="$(basename "$d")"
    log "Deleting extra profile: $d ($(du -sh "$d" | cut -f1))"
    rm -rf "$d" "$HOME/.cache/mozilla/firefox/$name"
    awk -v n="$name" 'BEGIN{RS="";ORS="\n\n"} $0 !~ "Path="n"(\n|$)"' \
      "$base/profiles.ini" > "$base/profiles.ini.new" && mv "$base/profiles.ini.new" "$base/profiles.ini"
  done < <(find "$base" -maxdepth 1 -type d -regextype posix-extended -regex '.*/[a-z0-9]{8}\..+')
done
 
# 4. Download Betterfox, back up the old user.js, merge overrides
TMP="$(mktemp)"; trap 'rm -f "$TMP"' EXIT
curl -fsSL "$URL" -o "$TMP"
grep -q "Betterfox" "$TMP" || die "Downloaded file doesn't look like Betterfox."
 
[[ -f "$PROFILE/user.js" ]] && cp "$PROFILE/user.js" "$PROFILE/user.js.bak.$(date +%Y%m%d-%H%M%S)"
cp "$TMP" "$PROFILE/user.js"
 
if [[ -f "$PROFILE/user-overrides.js" ]]; then
  { echo; echo "/** USER OVERRIDES **/"; cat "$PROFILE/user-overrides.js"; } >> "$PROFILE/user.js"
  log "Merged user-overrides.js."
else
  touch "$PROFILE/user-overrides.js"
fi
 
# 5. Install extensions via Firefox policy (removable by you; needs sudo, machine-wide)
POLICY_DIR="/etc/firefox/policies"
POLICY="$POLICY_DIR/policies.json"
AMO="https://addons.mozilla.org/firefox/downloads/latest"
# Signed theme hosted on GitHub (raw link, not the /blob/ page)
THEME_URL="https://raw.githubusercontent.com/LiesOfV/FedoraLinux/main/Simple_Code_Theme.xpi"
sudo mkdir -p "$POLICY_DIR"
[[ -f "$POLICY" ]] && sudo cp "$POLICY" "$POLICY.bak.$(date +%Y%m%d-%H%M%S)"
sudo tee "$POLICY" >/dev/null <<EOF
{
  "policies": {
    "ExtensionSettings": {
      "{446900e4-71c2-419f-a6a7-df9c091e268b}": {
        "installation_mode": "normal_installed",
        "install_url": "$AMO/bitwarden-password-manager/latest.xpi",
        "default_area": "menupanel"
      },
      "addon@darkreader.org": {
        "installation_mode": "normal_installed",
        "install_url": "$AMO/darkreader/latest.xpi",
        "default_area": "menupanel"
      },
      "uBlock0@raymondhill.net": {
        "installation_mode": "normal_installed",
        "install_url": "$AMO/ublock-origin/latest.xpi",
        "default_area": "menupanel"
      },
      "{7b8b9bd0-b432-4d7e-bcf2-0fed554f5ab5}": {
        "installation_mode": "normal_installed",
        "install_url": "$THEME_URL"
      }
    }
  }
}
EOF
log "Extension policy written to $POLICY (Bitwarden, Dark Reader, uBlock Origin)."
 
log "Done. Betterfox and extensions apply next time Firefox starts."






# ---- 5) 

# ---- 6) 

# ---- 7) 






# Remove LibreOffice
sudo dnf remove -y 'libreoffice*'
sudo dnf autoremove -y
