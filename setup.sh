#!/usr/bin/env bash
set -uo pipefail

if [[ $EUID -eq 0 ]]; then
  echo "Run as your normal user, not root." >&2
  exit 1
fi

# =====================================================================
# ---- 1. SETUP

# 1.1 Parallel downloads
grep -q '^max_parallel_downloads' /etc/dnf/dnf.conf || \
  echo "max_parallel_downloads=10" | sudo tee -a /etc/dnf/dnf.conf

sudo dnf upgrade --refresh -y

# 1.2 RPM Fusion
sudo dnf install -y \
  "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm" \
  "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-$(rpm -E %fedora).noarch.rpm"

# 1.3 Flatpak
sudo dnf install -y flatpak

# =====================================================================
# ---- 2. Drivers, codecs and firmware
  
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

# 2.4 Screenshare portals
sudo dnf install -y \
  xdg-desktop-portal xdg-desktop-portal-gnome xdg-desktop-portal-gtk

# =====================================================================
# ---- 3. Sound

# 3.1 Drivers and plugins
sudo dnf group upgrade -y multimedia \
  --setopt="install_weak_deps=False" \
  --exclude=PackageKit-gstreamer-plugin --skip-unavailable
sudo dnf group upgrade -y sound-and-video --skip-unavailable
sudo dnf install -y alsa-lib.i686 alsa-plugins-pulseaudio.i686
sudo dnf install -y pipewire pipewire-pulseaudio wireplumber
sudo dnf install -y pipewire-jack-audio-connection-kit
sudo dnf group upgrade -y sound-and-video --skip-unavailable

# 3.2 Hotkeys 
gsettings set org.gnome.settings-daemon.plugins.media-keys volume-up "['Page_Up']"
gsettings set org.gnome.settings-daemon.plugins.media-keys volume-down "['Page_Down']"
gsettings set org.gnome.settings-daemon.plugins.media-keys volume-mute "['End']"

# 3.3 Speaker
amixer -D hw:Generic_1 sset "Auto-Mute Mode" Disabled
sudo alsactl store

# =====================================================================
# ---- 4. Main browser

# 4.1 Main browser set-up, Firefox
URL="https://raw.githubusercontent.com/yokoffing/Betterfox/main/user.js"
BASES=("$HOME/.mozilla/firefox" "$HOME/.config/mozilla/firefox")
 
log() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }
 
[[ $EUID -eq 0 ]] && die "Run as your normal user, not root."
 
# 4.2 Install Firefox if missing
if rpm -q firefox >/dev/null 2>&1; then
  log "Firefox already installed."
else
  log "Installing Firefox..."
  sudo dnf install -y firefox
fi
 
# 4.3 Firefox must be closed
if pgrep -x firefox >/dev/null; then
  pgrep -a -x firefox >&2
  die "Firefox processes still running (listed above). Close Firefox, or run: pkill -x firefox"
fi
 
# 4.4 Find the active profile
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
 
# 4.5 Automatically delete every other profile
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
 
# 4.6 Download Betterfox, back up the old user.js, merge overrides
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
 
# 4.7 Install extensions via Firefox policy
POLICY_DIR="/etc/firefox/policies"
POLICY="$POLICY_DIR/policies.json"
AMO="https://addons.mozilla.org/firefox/downloads/latest"

# 4.8 Install theme ( My own Signed theme hosted on GitHub )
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

# 4.9 Set as default
xdg-settings set default-web-browser firefox.desktop

# =====================================================================
# ---- 5. Other browsers

# 5.1 Chrome
flatpak install flathub com.google.Chrome -y

# 5.2 Ladybird
flatpak install 'https://flatpak.ladybird.org/ladybird.flatpakref'

# 5.3 Brave Origin
sudo dnf install dnf-plugins-core
sudo dnf config-manager addrepo --from-repofile=https://brave-browser-rpm-release.s3.brave.com/brave-browser.repo
sudo dnf install brave-origin

# =====================================================================
# ---- 6. Gpaste config

# 6.1 Install
sudo dnf install -y gpaste gnome-shell-extension-gpaste gnome-extensions-app

# 6.2 Enable the extension
gnome-extensions enable GPaste@gnome-shell-extensions.gnome.org 2>/dev/null || true

# 6.3 Images and previews
gsettings set org.gnome.GPaste images-support true
gsettings set org.gnome.GPaste images-preview true
gsettings set org.gnome.GPaste images-preview-size 400

# 6.4 History size
gsettings set org.gnome.GPaste max-history-size 200

# 6.5 Hotkey: Ctrl+] opens the GPaste graphical tool
gsettings set org.gnome.GPaste launch-ui ""
gsettings set org.gnome.GPaste show-history ""

KB=/org/gnome/settings-daemon/plugins/media-keys/custom-keybindings/gpaste-ui/
SCHEMA=org.gnome.settings-daemon.plugins.media-keys.custom-keybinding:$KB

gsettings set "$SCHEMA" name 'GPaste UI'
gsettings set "$SCHEMA" command 'gpaste-client ui'
gsettings set "$SCHEMA" binding '<Control>bracketright'

CUR=$(gsettings get org.gnome.settings-daemon.plugins.media-keys custom-keybindings)
if [[ "$CUR" != *"$KB"* ]]; then
    if [[ "$CUR" == "@as []" ]]; then NEW="['$KB']"; else NEW="${CUR%]}, '$KB']"; fi
    gsettings set org.gnome.settings-daemon.plugins.media-keys custom-keybindings "$NEW"
fi

# 6.6 Apply the settings to the running daemon
gpaste-client daemon-reexec 2>/dev/null || true

# =====================================================================
# ---- 7. Monitor config 

# 7.1 Night light always on, at 3700k
SCHEMA=org.gnome.settings-daemon.plugins.color
gsettings set $SCHEMA night-light-enabled true
gsettings set $SCHEMA night-light-schedule-automatic false
gsettings set $SCHEMA night-light-schedule-from 0.0
gsettings set $SCHEMA night-light-schedule-to 24.0
gsettings set $SCHEMA night-light-temperature 3700

# 7.2 Setting both monitors to 120Hz + orientation
mkdir -p ~/.config
cat > ~/.config/monitors.xml << 'EOF'
<monitors version="2">
  <configuration>
    <layoutmode>logical</layoutmode>
    <logicalmonitor>
      <x>1920</x>
      <y>0</y>
      <scale>1</scale>
      <monitor>
        <monitorspec>
          <connector>DP-2</connector>
          <vendor>VIE</vendor>
          <product>WV24FHD144</product>
          <serial>0x00000001</serial>
        </monitorspec>
        <mode>
          <width>1920</width>
          <height>1080</height>
          <rate>120.000</rate>
        </mode>
      </monitor>
    </logicalmonitor>
    <logicalmonitor>
      <x>0</x>
      <y>0</y>
      <scale>1</scale>
      <primary>yes</primary>
      <monitor>
        <monitorspec>
          <connector>HDMI-1</connector>
          <vendor>VIE</vendor>
          <product>WV24FHD144</product>
          <serial>0x00000002</serial>
        </monitorspec>
        <mode>
          <width>1920</width>
          <height>1080</height>
          <rate>120.000</rate>
        </mode>
      </monitor>
    </logicalmonitor>
  </configuration>
</monitors>
EOF

# =====================================================================
# ---- 8. Gaming

# 8.1 Steam
sudo dnf install steam -y

# 8.2 Faugus Launcher
flatpak install flathub io.github.Faugus.faugus-launcher -y

# 8.3 Vencord
flatpak install flathub dev.vencord.Vesktop -y

# 8.4 Autostart
mkdir -p ~/.config/autostart

cat > ~/.config/autostart/steam.desktop << 'EOF'
[Desktop Entry]
Type=Application
Name=Steam
Exec=steam -silent
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=5
EOF

cat > ~/.config/autostart/vesktop.desktop << 'EOF'
[Desktop Entry]
Type=Application
Name=Vesktop
Exec=flatpak run dev.vencord.Vesktop --start-minimized
X-GNOME-Autostart-enabled=true
X-GNOME-Autostart-Delay=5
EOF

# Desktop style
gsettings set org.gnome.desktop.interface color-scheme 'prefer-dark'
gsettings set org.gnome.desktop.interface accent-color 'green'

# DND mode 
gsettings set org.gnome.desktop.notifications show-banners false

# Autologin
sudo sed -i '/^AutomaticLogin/d' /etc/gdm/custom.conf
sudo sed -i "/^\[daemon\]/a AutomaticLoginEnable=True\nAutomaticLogin=$USER" /etc/gdm/custom.conf

# Remove LibreOffice
sudo dnf remove -y 'libreoffice*'
sudo dnf autoremove -y

# /mnt pathing for Steam
sudo mkdir -p /mnt/games

grep -q "LABEL=extradrive" /etc/fstab || \
  echo "LABEL=extradrive   /mnt/games   btrfs   defaults,nofail,x-gvfs-show   0   2" | sudo tee -a /etc/fstab

if mountpoint -q /mnt/games; then
  echo "/mnt/games already mounted, skipping"
else
  sudo mount -a
fi
sudo chown -R "$USER:$USER" /mnt/games
