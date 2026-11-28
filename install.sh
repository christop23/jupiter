#!/usr/bin/env bash

set -Eeuo pipefail
IFS=$'\n\t'

# ==========================
# CONFIGURATION
# ==========================

readonly REPO_URL="https://github.com/christop23/jupiter.git"
readonly DOTDIR="${HOME}/.dotfiles-jupiter"
readonly CONFIG_DIR="${HOME}/.config"
# All transient installer artifacts (backup + log) live here.
# Removed automatically on successful installation; kept on failure.
readonly JUPITER_TEMP="${HOME}/jupiter_temp"
readonly BACKUP_DIR="${JUPITER_TEMP}/config_backup_$(date +%Y%m%d_%H%M%S)"
readonly LOG_FILE="${JUPITER_TEMP}/jupiter-install-$(date +%Y%m%d_%H%M%S).log"

# Where a replacement clone is staged before it is swapped in. Empty unless one
# is being staged, which is also how the cleanup knows to leave it alone.
DOTFILES_STAGING_DIR=""

# Progress tracking
CURRENT_STEP=0
readonly TOTAL_STEPS=14

# Installation summary tracking
declare -a INSTALL_SUMMARY=()


# Process ID for sudo keep-alive
SUDO_PID=""

# Expected configuration folders in the repo. Noctalia replaces the whole
# waybar/mako/gtklock/matugen/vicinae stack, so it is the only shell folder
# besides niri itself.
readonly CONFIG_FOLDERS=(
  niri noctalia fish fastfetch alacritty starship
)

# Configurations that are a single file in the config directory rather than a
# folder, so CONFIG_FOLDERS cannot express them: that list symlinks
# ~/.config/<name> as a directory, and these are files.
#
# pavucontrol reads $XDG_CONFIG_HOME/pavucontrol.ini directly, not from a
# pavucontrol/ subdirectory, which is unusual and is why it needs its own entry
# rather than a folder. It also only applies a configured size when it is at
# least as large as its built-in default of 500x400, so the width and height
# below are a floor and not an exact size.
readonly CONFIG_FILES=("pavucontrol.ini")

# Official repository packages. Everything the desktop needs is here: there is
# no AUR step, so a provider choice appears in this one transaction and streams
# live to the terminal (see log_and_show below).
readonly PACMAN_PACKAGES=(
  # Installer prerequisites. base.sh installs these on the first stage, but
  # install.sh must also stand alone on a machine where they are present.
  git curl
  # Desktop: niri is the compositor, noctalia is the entire shell around it.
  niri noctalia adw-gtk-theme alacritty fish fastfetch starship eza
  # Noctalia renders GTK through adw-gtk3; Qt applications read that same
  # theme through libqgtk3.so, which ships with qt5-base and qt6-base. The
  # *-wayland packages provide the Wayland platform plugins. qt5ct/qt6ct are
  # deliberately absent: QT_QPA_PLATFORMTHEME=gtk3 does not need them.
  qt5-base qt6-base qt5-wayland qt6-wayland
  # Noctalia plays notification and shell sounds through the freedesktop sound
  # theme; the package does not depend on one, so name it explicitly.
  sound-theme-freedesktop
  # Referenced by the configs or needed by a step below:
  #   networkmanager   nmtui, which fish/config.fish aliases as `wifi`
  #   xdg-user-dirs    xdg-user-dirs-update, which creates ~/Pictures
  networkmanager xdg-user-dirs
  # Everyday tools and applications named in niri/config.kdl and the README.
  ttf-jetbrains-mono-nerd ttf-nerd-fonts-symbols 7zip man-db bat
  libnotify pavucontrol thunar librewolf bottom
  # Flips a USB mobile broadband dongle out of the storage-only mode it comes
  # in, so its real driver can bind and it works as a modem.
  usb_modeswitch
)

# ==========================
# COLOR OUTPUT
# ==========================

readonly GREEN='\033[0;32m'
readonly BLUE='\033[0;34m'
readonly YELLOW='\033[1;33m'
readonly RED='\033[0;31m'
readonly CYAN='\033[0;36m'
readonly MAGENTA='\033[0;35m'
readonly BOLD='\033[1m'
readonly NC='\033[0m'

# ==========================
# LOGGING & OUTPUT FUNCTIONS
# ==========================

log() {
  local timestamp
  timestamp="$(date +'%Y-%m-%d %H:%M:%S')"
  # stderr is redirected first on purpose. Bash applies redirections left to
  # right, so with ">> file 2> /dev/null" a failure to open the log is reported
  # to a stderr that has not been redirected yet and leaks to the terminal.
  # That happens on every call after cleanup removes the log directory.
  printf "[%s] %s\n" "${timestamp}" "$*" 2> /dev/null >> "${LOG_FILE}" || true
}

# The message is printed with %b, not %s, because several of them embed the
# colour constants. In the argument of %s those stay literal text, so a hint
# like info "Set it up later with: ${CYAN}...${NC}" reaches the terminal as
# "Set it up later with: \033[0;36m...\033[0m". %b interprets the escapes, and
# the log below keeps the raw message either way. Nothing passes a literal
# backslash to these, which is the only thing else %b would eat.
msg() {
  printf "${GREEN}==>${NC} %b\n" "$1"
  log "INFO: $1"
}

info() {
  printf "${BLUE}==>${NC} %b\n" "$1"
  log "INFO: $1"
}

warn() {
  printf "${YELLOW}[WARNING]${NC} %b\n" "$1"
  log "WARNING: $1"
}

error() {
  printf "${RED}[ERROR]${NC} %b\n" "$1" >&2
  log "ERROR: $1"
}

# tee -a onto the log, for a command whose exit status the caller checks.
#
# The log is a convenience, so failing to write it must not change the answer.
# It used to: `cmd 2>&1 | tee -a "${LOG_FILE}"` under pipefail takes tee's exit
# status when tee fails, so a full disk or an unwritable directory turned a
# pacman run that had just succeeded into "Failed to install official
# repository packages" and aborted the install. log() above already survives an
# unwritable log; this is the same concern for the commands that stream through
# it.
#
# tee's output still reaches the terminal either way, so the visible behaviour
# is unchanged when the log works. `|| true` is on the tee alone, and the
# command's own status is what the pipeline then reports.
#
# The `| log_and_show` pipe is also why every package transaction below is
# prefixed with `stdbuf -oL`. The "1)" markers and the "Enter a number" prompt
# go to stderr, which is unbuffered, but the provider names are printf'd to
# stdout with no flush, and stdout is block-buffered once it is a pipe: the
# prompt arrived while the options it was asking about were still in the
# buffer, and the names only appeared in one burst when pacman exited.
# `stdbuf -oL` in front of pacman fixes that, and it has to wrap the process
# doing the writing, not the tee at the other end. Line buffering, not _IONBF,
# so a line stays whole when a package's install script shares the descriptor.
# `sudo stdbuf -oL pacman`, never `stdbuf -oL sudo pacman`: sudo resets the
# environment and drops LD_PRELOAD, so the preload would never reach pacman.
# stdbuf is in coreutils, which pacman depends on, so it is always installed.
# The log file is identical either way, only the live display changes.
#
# install.sh used to duplicate this pipeline at each pacman call, and the
# transaction that actually asked a dependency question (the AUR helper build,
# through makepkg -si) was the one call that did not have it. That is why the
# provider list appeared only after the prompt here while base.sh scrolled
# normally. Every transaction now goes through pacman_stream below, so there is
# one place to get this right and no call can opt out by accident.
log_and_show() {
  tee -a "${LOG_FILE}" || true
}

# Run one pacman transaction with live output. `sudo` wraps stdbuf, not the
# other way round: sudo drops LD_PRELOAD, which is how stdbuf reaches pacman.
# Input comes from /dev/tty so a provider choice is answered at the terminal
# rather than from the script's stdin.
pacman_stream() {
  local action="$1"
  shift
  sudo stdbuf -oL -eL pacman "${action}" "$@" < /dev/tty 2>&1 | log_and_show "${LOG_FILE}"
}

fatal() {
  error "$1"
  error "Installation failed. Check log file: ${LOG_FILE}"
  exit 1
}

step() {
  ((++CURRENT_STEP)) || true
  printf "\n"
  printf "${CYAN}${BOLD}[Step %d/%d]${NC} ${MAGENTA}%s${NC}\n" "${CURRENT_STEP}" "${TOTAL_STEPS}" "$1"
  printf "${CYAN}─────────────────────────────────────────────────────────${NC}\n"
  log "STEP ${CURRENT_STEP}/${TOTAL_STEPS}: $1"
}

separator() {
  printf "\n"
  printf "${BLUE}═════════════════════════════════════════════════════════${NC}\n"
  printf "\n"
}

add_summary() {
  INSTALL_SUMMARY+=("$1")
}

# ==========================
# USAGE & HELP
# ==========================

usage() {
  cat << EOF
Usage: ${0##*/} [OPTIONS]

Jupiter Installer - Automated setup for Niri window manager configuration

OPTIONS:
  -h, --help      Display this help message and exit
  -v, --version   Display version information

DESCRIPTION:
  This script automates the installation and configuration of a complete
  Niri-based desktop environment on Arch Linux systems.

REQUIREMENTS:
  - Arch Linux or Arch-based distribution
  - Active internet connection
  - Sudo privileges
  - At least 5GB free disk space

CONFIGURATION:
  The script will clone dotfiles from:
    ${REPO_URL}

  Installation directory:
    ${DOTDIR}

  Configuration will be symlinked to:
    ${CONFIG_DIR}

LOG FILE:
  Installation logs are saved to:
    ${LOG_FILE}

EXAMPLES:
  ${0##*/}              # Run interactive installation
  ${0##*/} --help       # Display this help message

REPORT BUGS:
  https://github.com/christop23/jupiter/issues

EOF
}

version() {
  printf "Jupiter Installer v2.0\n"
  printf "Split base/install edition\n"
}

# ==========================
# CLEANUP FUNCTIONS
# ==========================

cleanup_temp_files() {
  # A staged clone that never got swapped in. Whatever it was replacing is still
  # in place, so removing this loses nothing.
  if [[ -n "${DOTFILES_STAGING_DIR}" ]] && [[ -d "${DOTFILES_STAGING_DIR}" ]]; then
    rm -rf "${DOTFILES_STAGING_DIR}" 2> /dev/null || true
  fi
}

cleanup_sudo_keepalive() {
  if [[ -n "${SUDO_PID}" ]] && kill -0 "${SUDO_PID}" 2> /dev/null; then
    kill "${SUDO_PID}" 2> /dev/null || true
    wait "${SUDO_PID}" 2> /dev/null || true
  fi
}

cleanup_on_exit() {
  local exit_code=$?
  cleanup_sudo_keepalive
  cleanup_temp_files

  if [[ ${exit_code} -ne 0 ]]; then
    error "Script exited with error code: ${exit_code}"
  fi
}

cleanup_on_error() {
  local line_no=$1
  error "Error occurred on line ${line_no}"
  offer_restore
  cleanup_on_exit
}

# ==========================
# UTILITY FUNCTIONS
# ==========================

# Runs a command, retrying it up to max_attempts times with a growing wait.
#
# A destination directory can be cleared between attempts, given as the second
# argument. A clone that fails partway leaves the target behind, and
# `git clone` refuses a non-empty destination, so without this the second and
# third attempts of every clone in this file could only fail immediately: the
# retry was a no-op that burned two warn lines and two sleeps. The caller is
# already deleting the directory on a final failure, so clearing it here does
# not take away any recovery it relied on.
retry_command() {
  local max_attempts="$1"
  shift
  local -a cmd=("$@")
  local clean_dir=""
  local attempt=1

  # A trailing argument of the form --clean-dir=PATH names the destination to
  # clear between attempts. It is stripped before the command runs, since git
  # would not understand it.
  #
  # The two refusals are belt and braces on an rm -rf. At every call site the
  # path is either a mktemp directory or a fresh clone target, so in practice
  # neither can fire; they are here so that a future caller passing something
  # else gets a warning and no deletion rather than a deleted home directory.
  if [[ "${cmd[-1]:-}" == --clean-dir=* ]]; then
    clean_dir="${cmd[-1]#--clean-dir=}"
    cmd=("${cmd[@]:0:${#cmd[@]} - 1}")
    if [[ -z "${clean_dir}" || "${clean_dir}" == "/" || ! "${clean_dir}" == /* ]]; then
      warn "Refusing to clear '${clean_dir}': not an absolute path."
      clean_dir=""
    fi
  fi

  while [[ ${attempt} -le ${max_attempts} ]]; do
    if [[ -n "${clean_dir}" ]]; then
      rm -rf "${clean_dir}" 2> /dev/null || true
    fi

    if "${cmd[@]}"; then
      return 0
    fi

    if [[ ${attempt} -lt ${max_attempts} ]]; then
      local wait_time=$((attempt * 2))
      warn "Command failed (attempt ${attempt}/${max_attempts}). Retrying in ${wait_time} seconds..."
      sleep "${wait_time}"
    fi
    ((attempt++)) || true
  done

  return 1
}

check_internet() {
  info "Checking internet connectivity..."

  if ! command -v curl &> /dev/null; then
    warn "curl not found, will be installed with base tools"
    return 0
  fi

  local endpoints=(
    "https://archlinux.org"
    "https://google.com"
    "https://cloudflare.com"
  )
  local connected=false

  for endpoint in "${endpoints[@]}"; do
    if curl -s --connect-timeout 5 --max-time 10 "${endpoint}" > /dev/null 2>&1; then
      connected=true
      break
    fi
  done

  if [[ "${connected}" == "false" ]]; then
    fatal "No internet connection. Please connect to the internet and try again."
  fi

  msg "Internet connection verified."

  info "Testing connection quality..."
  if ! curl -s --connect-timeout 2 --max-time 5 https://archlinux.org > /dev/null 2>&1; then
    warn "Network connection appears slow. Installation may take longer than usual."
  fi
}

check_arch_based() {
  info "Verifying Arch-based system..."

  if ! command -v pacman &> /dev/null; then
    fatal "This script requires pacman package manager (Arch-based distribution)."
  fi

  local distro_name="Unknown"
  local is_arch_based=false

  if [[ -f /etc/os-release ]]; then
    distro_name="$(grep -E '^NAME=' /etc/os-release | cut -d'"' -f2)"

    if grep -qE '^ID=arch$' /etc/os-release ||
      grep -qE '^ID_LIKE=.*arch.*' /etc/os-release ||
      [[ -f /etc/arch-release ]]; then
      is_arch_based=true
    fi

    if [[ "${is_arch_based}" == "false" ]]; then
      fatal "This script is designed for Arch-based distributions only. Detected: ${distro_name}"
    fi
  fi

  msg "Arch-based system detected: ${distro_name}"
}

check_disk_space() {
  info "Checking available disk space..."
  local available_mb
  available_mb="$(df -P -BM "${HOME}" | tail -n 1 | awk '{print $4}' | sed 's/M//')"

  if [[ ${available_mb} -lt 5000 ]]; then
    warn "Low disk space detected: ${available_mb}MB available"
    warn "Installation requires at least 5GB free space for packages and builds"
    warn "You may encounter issues during installation"
    printf "\n"

    local reply=""
    # `|| true` so a closed stdin falls through to the safe default below
    # instead of tripping set -e and aborting the whole install.
    read -r -p "Continue anyway? (y/N): " reply < /dev/tty || true
    printf "\n"

    if [[ ! "${reply}" =~ ^[Yy]$ ]]; then
      fatal "Installation cancelled by user"
    fi
  else
    msg "Sufficient disk space available: ${available_mb}MB"
  fi
}

check_not_root() {
  if [[ ${EUID} -eq 0 ]]; then
    fatal "Do not run this script as root. Run as a regular user with sudo privileges."
  fi
}

check_sudo() {
  info "Verifying sudo privileges..."
  if ! sudo -v; then
    fatal "Sudo privileges required. Please ensure you have sudo access."
  fi

  (
    # -n so this can never prompt: a background job that inherits the script's
    # stdin would read a line of the script itself when the timestamp expires,
    # which is the failure the usermod-instead-of-chsh change exists to avoid.
    # It also exits rather than looping once sudo is no longer available.
    #
    # trap - ERR because set -E makes the ERR trap inherit into this subshell,
    # and without sudo a failing `sudo -n -v` would otherwise fire the trap
    # here, printing an error about line 497 and running offer_restore on a
    # read < /dev/tty inside a background process.
    trap - ERR
    while true; do
      sudo -n -v || exit 0
      sleep 50
    done
  ) &
  SUDO_PID=$!

  msg "Sudo privileges verified."
}

verify_binary() {
  local binary="$1"
  if ! command -v "${binary}" &> /dev/null; then
    error "Binary '${binary}' not found in PATH."
    return 1
  fi
  return 0
}

# ==========================
# BACKUP FUNCTIONS
# ==========================

create_backup() {
  msg "Creating backup of existing configurations..."
  mkdir -p "${BACKUP_DIR}"
  mkdir -p "${CONFIG_DIR}"

  local backed_up=0
  local symlinks_found=0

  # Populated by basename whenever a copy fails, and read back by
  # create_symlinks to refuse the removal that would otherwise destroy the only
  # remaining copy. cp -rL fails on a single dangling symlink, a symlink loop, a
  # socket or a full disk, and create_symlinks removes each target it is about
  # to replace, which would have left the user with neither the config nor a
  # backup.
  BACKUP_FAILED=()

  for folder in "${CONFIG_FOLDERS[@]}"; do
    local target="${CONFIG_DIR}/${folder}"
    if [[ -e "${target}" ]] || [[ -L "${target}" ]]; then
      if [[ -L "${target}" ]]; then
        local link_target
        link_target="$(readlink "${target}")"
        warn "Symlink detected: ${folder} -> ${link_target}"
        ((++symlinks_found)) || true
        rm "${target}"
        info "Removed symlink: ${folder}"
      elif cp -rL "${target}" "${BACKUP_DIR}/" 2> /dev/null; then
        rm -rf "${target}"
        info "Backed up: ${folder}"
        ((++backed_up)) || true
      else
        warn "Failed to backup: ${folder}"
        read -r -p "Retry backup of ${folder}? (Y/n): " reply < /dev/tty || true
        if [[ -z "${reply}" || "${reply}" =~ ^[Yy]$ ]]; then
          if cp -rL "${target}" "${BACKUP_DIR}/" 2> /dev/null; then
            rm -rf "${target}"
            info "Backed up: ${folder}"
            ((++backed_up)) || true
          else
            warn "Failed to backup: ${folder} again"
            warn "It will be left in place rather than deleted, so nothing is lost."
            BACKUP_FAILED+=("${folder}")
          fi
        else
          warn "It will be left in place rather than deleted, so nothing is lost."
          BACKUP_FAILED+=("${folder}")
        fi
      fi
    fi
  done

  # A user's existing single file configuration is replaced by a symlink in
  # create_symlinks, so it is backed up under its own name here. restore_backup
  # already works on whatever is in the backup directory by basename, so it
  # picks these up without needing to know they were files.
  local file
  for file in "${CONFIG_FILES[@]}"; do
    target="${CONFIG_DIR}/${file}"
    if [[ -e "${target}" ]] || [[ -L "${target}" ]]; then
      if [[ -L "${target}" ]]; then
        warn "Symlink detected: ${file} -> $(readlink "${target}")"
        ((++symlinks_found)) || true
        rm "${target}"
        info "Removed symlink: ${file}"
      elif cp -L "${target}" "${BACKUP_DIR}/" 2> /dev/null; then
        rm -f "${target}"
        info "Backed up: ${file}"
        ((++backed_up)) || true
      else
        warn "Failed to backup: ${file}"
        read -r -p "Retry backup of ${file}? (Y/n): " reply < /dev/tty || true
        if [[ -z "${reply}" || "${reply}" =~ ^[Yy]$ ]]; then
          if cp -L "${target}" "${BACKUP_DIR}/" 2> /dev/null; then
            rm -f "${target}"
            info "Backed up: ${file}"
            ((++backed_up)) || true
          else
            warn "Failed to backup: ${file} again"
            warn "It will be left in place rather than deleted, so nothing is lost."
            BACKUP_FAILED+=("${file}")
          fi
        else
          warn "It will be left in place rather than deleted, so nothing is lost."
          BACKUP_FAILED+=("${file}")
        fi
      fi
    fi
  done

  if [[ ${symlinks_found} -gt 0 ]]; then
    warn "Found ${symlinks_found} symlink(s). These were removed without backup."
    warn "If they pointed to important data, you may want to restore them manually."
  fi

  if [[ ${backed_up} -gt 0 ]]; then
    msg "Backed up ${backed_up} configuration(s) to: ${BACKUP_DIR}"
  else
    info "No existing configurations found to backup."
  fi
}

offer_restore() {
  if [[ -d "${BACKUP_DIR}" ]] && [[ -n "$(ls -A "${BACKUP_DIR}" 2> /dev/null)" ]]; then
    printf "\n"
    warn "Installation encountered an error."
    printf "${YELLOW}Your previous configurations are backed up at:${NC}\n"
    printf "  %s\n" "${BACKUP_DIR}"
    printf "\n"

    local reply=""
    read -r -p "Would you like to restore your backup now? (y/N): " reply < /dev/tty || true
    printf "\n"

    if [[ "${reply}" =~ ^[Yy]$ ]]; then
      restore_backup
    fi
  fi
}

restore_backup() {
  info "Restoring backup..."

  for folder in "${BACKUP_DIR}"/*; do
    if [[ -e "${folder}" ]]; then
      local basename
      basename="$(basename "${folder}")"
      rm -rf "${CONFIG_DIR:?}/${basename}"
      mv "${folder}" "${CONFIG_DIR}/"
      info "Restored: ${basename}"
    fi
  done

  msg "Backup restored successfully."
}

# ==========================
# PACKAGE MANAGEMENT
# ==========================

update_system() {
  info "Updating system packages..."
  if pacman_stream -Syu; then
    msg "System updated successfully."
  else
    fatal "Failed to update system packages."
  fi
}

install_base_tools() {
  info "Installing the tools install.sh needs (git, curl)..."
  if pacman_stream -S --needed git curl; then
    msg "Base tools installed."
  else
    fatal "Failed to install base tools."
  fi
}

install_pacman_packages() {
  info "Installing official repository packages..."
  info "This may take several minutes; dependency choices appear live below."

  if pacman_stream -S --needed "${PACMAN_PACKAGES[@]}"; then
    msg "Official packages installed successfully."
  else
    fatal "Failed to install official repository packages."
  fi
}

# ==========================
# THEME CONFIGURATION
# ==========================

configure_gtk_theme() {
  info "Configuring the GTK theme..."

  # adw-gtk-theme ships the adw-gtk3 theme, which is what
  # QT_QPA_PLATFORMTHEME=gtk3 also picks up for Qt applications. Noctalia's
  # built-in gtk3/gtk4 templates restyle it from the wallpaper palette, so
  # there is no separate theme clone to install or keep in sync here.
  if ! gsettings set org.gnome.desktop.interface gtk-theme 'adw-gtk3' 2> /dev/null; then
    warn "Could not set the GTK theme with gsettings; set it in your desktop settings."
    return 0
  fi

  msg "GTK theme set to adw-gtk3; Noctalia keeps it in sync with the wallpaper."

  # App icons in Noctalia's launcher and tray follow the GTK icon theme.
  # Adwaita ships with GTK, so no user-local theme bundle is needed.
  if gsettings set org.gnome.desktop.interface icon-theme 'Adwaita' 2> /dev/null; then
    msg "GTK icon theme set to Adwaita."
  else
    warn "Could not set the GTK icon theme; set it in your desktop settings."
  fi
}

verify_all_binaries() {
  info "Verifying all required binaries are installed..."
  local missing_binaries=()
  local binaries_to_check=(
    niri noctalia fish fastfetch alacritty starship librewolf btm
  )

  for binary in "${binaries_to_check[@]}"; do
    if ! verify_binary "${binary}"; then
      missing_binaries+=("${binary}")
    fi
  done

  if [[ ${#missing_binaries[@]} -gt 0 ]]; then
    error "The following required binaries are missing:"
    printf '  - %s\n' "${missing_binaries[@]}"
    fatal "Please install missing packages manually and re-run the script."
  fi

  msg "All required binaries verified."
}

# ==========================
# SHELL MANAGEMENT
# ==========================

configure_shells() {
  info "Configuring fish shell (default and only shell)..."

  if ! command -v fish &> /dev/null; then
    info "Installing fish..."
    if pacman_stream -S --needed fish; then
      msg "fish installed successfully."
    else
      warn "Failed to install fish. It may already be installed."
    fi
  else
    info "fish already installed."
  fi

  msg "Fish shell configuration ready."
}

target_username() {
  id -un 2> /dev/null || printf '%s' "${USER:-}"
}

current_login_shell() {
  getent passwd "$(target_username)" 2> /dev/null | cut -d: -f7 || true
}

set_default_shell() {
  info "Setting fish as default shell..."
  local current_shell=""
  current_shell="$(current_login_shell)"

  local fish_bin
  fish_bin="$(command -v fish)" || fish_bin=""

  if [[ -z "${fish_bin}" ]]; then
    warn "fish is not installed. Installing it now..."

    if pacman_stream -S --needed fish; then
      fish_bin="$(command -v fish)" || fish_bin=""
      if [[ -z "${fish_bin}" ]]; then
        error "Failed to locate fish after installation."
        return 0
      fi
      msg "fish installed successfully."
    else
      error "Failed to install fish."
      return 0
    fi
  fi

  if [[ "${current_shell}" == "${fish_bin}" ]]; then
    msg "fish is already your default shell."
    return 0
  fi

  info "Changing default shell to fish..."

  if ! grep -qx "${fish_bin}" /etc/shells 2> /dev/null; then
    info "Adding fish to /etc/shells..."
    printf "%s\n" "${fish_bin}" | sudo tee -a /etc/shells > /dev/null 2>&1 || true
    if ! grep -qx "${fish_bin}" /etc/shells 2> /dev/null; then
      error "${fish_bin} could not be added to /etc/shells."
      return 0
    fi
  fi

  local user_name
  user_name="$(target_username)"

  if [[ -z "${user_name}" ]]; then
    error "Could not determine the current user."
    return 0
  fi

  if ! sudo usermod -s "${fish_bin}" "${user_name}"; then
    warn "usermod failed, falling back to chsh as root..."
    if sudo chsh -s "${fish_bin}" "${user_name}"; then
      warn "Used chsh instead of usermod."
    else
      error "Failed to change the default shell."
      return 0
    fi
  fi

  local new_shell=""
  new_shell="$(current_login_shell)"

  if [[ "${new_shell}" != "${fish_bin}" ]]; then
    error "The shell change reported success but the login shell is still ${new_shell:-unknown}."
    return 0
  fi

  msg "Default shell changed to fish successfully."
  info "Your current shell keeps running as-is; fish starts from your next login."
}

# ==========================
# DOTFILES MANAGEMENT
# ==========================

# Prints one line per thing the checkout holds that a fresh clone would not:
# modified and untracked files, and commits that were never pushed. Nothing is
# printed when it is safe to delete, which is also what happens when the answer
# cannot be worked out, except that an unreadable status prints a line of its own
# so the caller asks rather than assumes.
#
# The status is only data, never a message: the caller prints it, so that
# mapfile cannot pick up a warning as if it were a file entry.
dotfiles_local_changes() {
  local status

  if ! status="$(git -C "${DOTDIR}" status --porcelain 2> /dev/null)"; then
    printf '?  could not read the git status of %s\n' "${DOTDIR}"
    return 0
  fi

  if [[ -n "${status}" ]]; then
    printf '%s\n' "${status}"
  fi

  # git status says nothing about commits, so a local commit is invisible to it
  # and would be lost just as silently. Only meaningful once an upstream is
  # recorded, which a clone does and a detached tree does not.
  if git -C "${DOTDIR}" rev-parse --verify --quiet '@{u}' &> /dev/null; then
    local unpushed
    unpushed="$(git -C "${DOTDIR}" log --oneline '@{u}..HEAD' 2> /dev/null || true)"
    if [[ -n "${unpushed}" ]]; then
      printf '   commits not pushed to the remote:\n'
      printf '%s\n' "${unpushed}"
    fi
  fi

  return 0
}

# What a directory that is not a checkout holds. Used for the listing when the
# dotfiles path turns out not to be a repository, where there is no git status
# to ask and the contents are the only thing that can be shown.
dotfiles_directory_listing() {
  ls -A "${DOTDIR}" 2> /dev/null | sed 's/^/   /' || true
}

# Asks before removing the checkout. The answer defaults to keeping it, both on
# a bare Enter and on a closed stdin, so no path through this deletes anything
# the person running the install did not ask for. The second argument is the
# function that produces the listing, so the non-repository case can show the
# directory's own contents.
confirm_replace_dotfiles() {
  local reason="$1"
  local lister="${2:-dotfiles_local_changes}"
  local reply=""

  warn "${reason}"
  warn "These would be lost:"
  local -a changes=()
  local -a shown=()

  mapfile -t changes < <("${lister}")
  if [[ ${#changes[@]} -eq 0 ]]; then
    printf '  (nothing to show)\n'
  else
    shown=("${changes[@]:0:10}")
    printf '  %s\n' "${shown[@]}"
    if [[ ${#changes[@]} -gt ${#shown[@]} ]]; then
      printf '  ... and %d more\n' "$(( ${#changes[@]} - ${#shown[@]} ))"
    fi
  fi
  printf "\n"

  # `|| true` so a closed stdin falls through to the default below, which is to
  # keep, matching every other prompt in this script.
  read -r -p "Replace ${DOTDIR} with a fresh copy? (y/N): " reply < /dev/tty || true
  printf "\n"

  [[ "${reply}" =~ ^[Yy]$ ]]
}

clone_or_update_dotfiles() {
  if [[ -d "${DOTDIR}/.git" ]]; then
    msg "Dotfiles directory exists. Updating..."

    # git refuses to rebase over uncommitted work, and used to be read as a
    # network failure, which answered it by deleting the checkout. So the state
    # is established first and the question is put to the person running the
    # install. Checking here also means the pull is not attempted at all when it
    # cannot succeed, rather than retried three times first.
    local -a changes=()
    mapfile -t changes < <(dotfiles_local_changes)

    if [[ ${#changes[@]} -gt 0 ]]; then
      if confirm_replace_dotfiles "The dotfiles checkout has changes that a fresh copy would not have:"; then
        clone_dotfiles
      else
        warn "Keeping ${DOTDIR}. The dotfiles update is skipped."
        info "Your files are untouched. To update later, deal with the changes first:"
        info "  git -C ${DOTDIR} status"
      fi
    elif ! retry_command 3 git -C "${DOTDIR}" pull --rebase 2>&1 | log_and_show "${LOG_FILE}"; then
      # Reached only when the checkout is clean, so there is nothing here worth
      # asking about: no modified files, no untracked files and no unpushed
      # commits. The re-clone still stages its copy first, so even this branch
      # cannot leave the machine with no dotfiles if the network stays down.
      warn "Failed to update dotfiles after retries. Re-cloning from scratch..."
      clone_dotfiles
    else
      msg "Dotfiles updated successfully."
    fi
  elif [[ -d "${DOTDIR}" ]]; then
    # Not a checkout, so it is not ours and there is no way to tell what is in
    # it. Deleting it unasked is the one case with no recovery at all.
    if confirm_replace_dotfiles "The dotfiles directory exists but is not a git repository:" dotfiles_directory_listing; then
      clone_dotfiles
    else
      warn "Keeping ${DOTDIR}, so no configurations will be linked from the repository."
      info "Move or remove it yourself and re-run to install the dotfiles."
    fi
  else
    clone_dotfiles
  fi
}

clone_dotfiles() {
  local target="${DOTDIR}"

  # Replaces whatever is at ${DOTDIR}, in the only order that cannot lose
  # anything. When a directory is already there, the fresh copy is cloned
  # somewhere else first and swapped in only once it has been verified, so a
  # failed clone leaves the old one exactly as it was rather than leaving
  # nothing at all. With nothing to replace there is nothing to protect, the
  # clone goes straight to ${DOTDIR}, and no staging is involved.
  #
  # The staging directory is a sibling of ${DOTDIR} and so on the same
  # filesystem, which makes the swap a rename rather than a copy of the lot.
  if [[ -e "${DOTDIR}" ]]; then
    msg "Cloning a fresh copy first, so the current one is only replaced once it works..."
    DOTFILES_STAGING_DIR="$(mktemp -d "${HOME}/.dotfiles-staging.XXXXXX")"
    if [[ ! -d "${DOTFILES_STAGING_DIR}" ]]; then
      DOTFILES_STAGING_DIR=""
      fatal "Failed to create a staging directory for the fresh copy."
    fi
    target="${DOTFILES_STAGING_DIR}/repo"
  fi

  info "Cloning dotfiles repository (this may take a moment)..."
  if ! retry_command 3 git clone --depth=1 "${REPO_URL}" "${target}" --clean-dir="${target}" 2>&1 | log_and_show "${LOG_FILE}"; then
    # Deliberately no rm -rf of ${DOTDIR} here. That is the whole point of the
    # staging: whatever it was is still there, and cleanup_temp_files removes
    # the unusable staged copy on the way out.
    fatal "Failed to clone dotfiles repository after multiple attempts. Check your internet connection."
  fi

  if [[ ! -d "${target}/.git" ]]; then
    fatal "Repository cloned but .git directory not found. Clone may be corrupted."
  fi

  if [[ "${target}" != "${DOTDIR}" ]]; then
    msg "Fresh copy verified. Replacing the previous one..."
    rm -rf "${DOTDIR}"
    mv "${target}" "${DOTDIR}"
    # The staging directory itself is now empty, and clearing the variable first
    # would leave it behind for the exit cleanup to miss.
    rmdir "${DOTFILES_STAGING_DIR}" 2> /dev/null || true
    DOTFILES_STAGING_DIR=""
  fi

  msg "Dotfiles cloned successfully."
}

validate_repo_structure() {
  info "Validating repository structure..."
  local missing_folders=()
  local missing_files=()

  for folder in "${CONFIG_FOLDERS[@]}"; do
    if [[ ! -d "${DOTDIR}/${folder}" ]]; then
      missing_folders+=("${folder}")
    fi
  done

  for file in "${CONFIG_FILES[@]}"; do
    if [[ ! -f "${DOTDIR}/${file}" ]]; then
      missing_files+=("${file}")
    fi
  done

  if [[ ${#missing_folders[@]} -gt 0 ]]; then
    warn "The following expected folders are missing from the repository:"
    printf '  - %s\n' "${missing_folders[@]}"
    warn "Installation will continue, but these configurations will be skipped."
  fi

  if [[ ${#missing_files[@]} -gt 0 ]]; then
    warn "The following expected configuration files are missing from the repository:"
    printf '  - %s\n' "${missing_files[@]}"
    warn "Installation will continue, but these configurations will be skipped."
  fi

  if [[ ${#missing_folders[@]} -eq 0 ]] && [[ ${#missing_files[@]} -eq 0 ]]; then
    msg "Repository structure validated."
  fi
}

create_symlinks() {
  msg "Creating symbolic links to ~/.config..."

  # The parent has to exist. ln -s does not create it, and without it every
  # single link fails with ENOENT and the run ends with an empty ~/.config and
  # nothing to show for it. create_backup mkdir -p's the directory too, so this
  # is the belt to that braces rather than the thing holding it up.
  mkdir -p "${CONFIG_DIR}" || fatal "Cannot create ${CONFIG_DIR}"

  local linked=0
  local skipped=0

  for folder in "${CONFIG_FOLDERS[@]}"; do
    if [[ -d "${DOTDIR}/${folder}" ]]; then
      local target="${CONFIG_DIR}/${folder}"

      # Safety check for path validation
      if [[ -z "${CONFIG_DIR}" ]] || [[ -z "${target}" ]]; then
        fatal "Path validation failed: CONFIG_DIR or target is empty"
      fi

      # A config whose backup failed is still the user's only copy, so it is
      # left alone and reported rather than removed. Replacing it with a
      # symlink into the repository would destroy it.
      if printf '%s\n' "${BACKUP_FAILED[@]:-}" | grep -qxF -- "${folder}"; then
        warn "Keeping existing ${folder}: its backup failed earlier, so this is the only copy."
        warn "Not linking ${folder}. Move it aside by hand if you want the dotfiles version."
        ((++skipped)) || true
        continue
      fi

      if [[ -e "${target}" ]] || [[ -L "${target}" ]]; then
        warn "Target still exists: ${folder} (removing)"
        rm -rf "${target}"
      fi

      if ln -s "${DOTDIR}/${folder}" "${target}" 2>> "${LOG_FILE}"; then
        info "Linked: ${folder}"
        ((++linked)) || true
      else
        error "Failed to link: ${folder} (check log for details)"
      fi
    else
      info "Skipping: ${folder} (not found in repository)"
      ((++skipped)) || true
    fi
  done

  # The same for the single file configurations, which land directly in the
  # config directory under their own name.
  local file target
  for file in "${CONFIG_FILES[@]}"; do
    if [[ -f "${DOTDIR}/${file}" ]]; then
      target="${CONFIG_DIR}/${file}"

      if printf '%s\n' "${BACKUP_FAILED[@]:-}" | grep -qxF -- "${file}"; then
        warn "Keeping existing ${file}: its backup failed earlier, so this is the only copy."
        warn "Not linking ${file}. Move it aside by hand if you want the dotfiles version."
        ((++skipped)) || true
        continue
      fi

      if [[ -e "${target}" ]] || [[ -L "${target}" ]]; then
        warn "Target still exists: ${file} (removing)"
        rm -f "${target}"
      fi

      if ln -s "${DOTDIR}/${file}" "${target}" 2>> "${LOG_FILE}"; then
        info "Linked: ${file}"
        ((++linked)) || true
      else
        error "Failed to link: ${file} (check log for details)"
      fi
    else
      info "Skipping: ${file} (not found in repository)"
      ((++skipped)) || true
    fi
  done

  msg "Created ${linked} symlink(s), skipped ${skipped}."
}

install_wallpapers() {
  if [[ -d "${DOTDIR}/wallpapers" ]]; then
    info "Installing wallpapers..."
    local wallpaper_dir="${HOME}/Pictures/Wallpapers"
    mkdir -p "${wallpaper_dir}"

    shopt -s nullglob
    local wallpapers=("${DOTDIR}/wallpapers/"*)
    shopt -u nullglob

    if [[ ${#wallpapers[@]} -gt 0 ]]; then
      if cp -r "${DOTDIR}/wallpapers/"* "${wallpaper_dir}/" 2> /dev/null; then
        msg "Wallpapers installed to: ${wallpaper_dir}"
      else
        warn "Failed to copy wallpapers."
      fi
    else
      info "No wallpapers found in repository."
    fi
  else
    info "No wallpapers directory found in repository."
  fi
}

# ==========================
# XDG USER DIRS
# ==========================

update_xdg_user_dirs() {
  info "Updating XDG user directories..."
  if command -v xdg-user-dirs-update &> /dev/null; then
    if xdg-user-dirs-update; then
      msg "XDG user directories updated."
    else
      warn "xdg-user-dirs-update failed. You can run it manually later."
    fi
  else
    warn "xdg-user-dirs-update not found. Install xdg-user-dirs package."
  fi
}

# ==========================
# NOCTALIA STATE
# ==========================

prepare_noctalia_state() {
  info "Preparing Noctalia state directory..."

  # Autostart already lives in niri/config.kdl as:
  #   spawn-at-startup "noctalia"
  # Noctalia writes GUI-managed overrides to settings.toml, so this directory
  # only needs to exist before the settings window first saves.
  mkdir -p "${HOME}/.local/state/noctalia"

  msg "Noctalia state directory ready."
}

# ==========================
# MAIN INSTALLATION FLOW
# ==========================

print_header() {
  printf "\n"
  printf "${GREEN}${BOLD}"
  cat << "EOF"
════════════════════════════════════════════════════════════
   JUPITER - Installation Script v2.0
   Automated setup for your Niri window manager configuration
════════════════════════════════════════════════════════════
EOF
  printf "${NC}"
  printf "\n"
  printf "Repository: ${BLUE}%s${NC}\n" "${REPO_URL}"
  printf "Log file: ${BLUE}%s${NC}\n" "${LOG_FILE}"
  printf "\n"
}

print_summary() {
  separator
  printf "${GREEN}${BOLD}"
  cat << "EOF"
════════════════════════════════════════════════════════════
   INSTALLATION COMPLETED SUCCESSFULLY!
   Your jupiter configuration has been installed
════════════════════════════════════════════════════════════
EOF
  printf "${NC}\n"

  if [[ ${#INSTALL_SUMMARY[@]} -gt 0 ]]; then
    printf "\n"
    printf "${CYAN}${BOLD}Installation Summary:${NC}\n"
    printf "${CYAN}────────────────────${NC}\n"
    for item in "${INSTALL_SUMMARY[@]}"; do
      printf "  ${GREEN}✓${NC} %s\n" "${item}"
    done
  fi

  separator
  printf "${MAGENTA}${BOLD}Next Steps:${NC}\n"
  printf "  1. Log out of your current session\n"
  printf "  2. Select 'Niri' from your display manager\n"
  printf "  3. Log in to start using your new setup\n"
  printf "\n"
  printf "${BLUE}${BOLD}Important Notes:${NC}\n"
  printf "  • Noctalia is started by niri on login; there are no shell user units\n"
  printf "  • The bar, notifications, lock screen and polkit agent are Noctalia's\n"
  printf "  • Wallpapers drive the palette; pick one with MOD+W\n"
  printf "\n"
  separator
}

main() {
  mkdir -p "${JUPITER_TEMP}"

  print_header

  step "Pre-flight System Checks"
  check_not_root
  check_arch_based
  check_disk_space
  check_sudo
  check_internet
  add_summary "System validated and prerequisites checked"

  step "System Update"
  update_system
  add_summary "System packages updated"

  step "Installing Base Tools"
  install_base_tools
  add_summary "Base tools installed (git, curl)"

  step "Installing Official Repository Packages"
  install_pacman_packages
  add_summary "Official packages installed (niri, noctalia, adw-gtk-theme, ...)"

  step "Configuring GTK Theme"
  configure_gtk_theme
  add_summary "GTK theme set to adw-gtk3"

  step "Verifying Installed Binaries"
  verify_all_binaries
  add_summary "All required binaries verified"

  step "Configuring Fish Shell"
  configure_shells
  add_summary "Fish shell configured"

  step "Setting Fish as Default Shell"
  set_default_shell
  add_summary "Fish set as default shell"

  step "Creating Configuration Backup"
  create_backup
  add_summary "Existing configurations backed up to ${BACKUP_DIR}"

  step "Cloning Dotfiles Repository"
  clone_or_update_dotfiles
  add_summary "Dotfiles repository cloned from ${REPO_URL}"

  step "Validating Repository Structure"
  validate_repo_structure
  add_summary "Repository structure validated"

  step "Creating Symbolic Links"
  create_symlinks
  add_summary "Configuration symlinks created in ~/.config"

  step "Installing Wallpapers"
  update_xdg_user_dirs
  install_wallpapers
  add_summary "Wallpapers installed to ~/Pictures/Wallpapers"

  step "Preparing Noctalia State"
  prepare_noctalia_state
  add_summary "Noctalia state directory prepared"

  print_summary

  # Cleanup, asked rather than done outright, the same way base.sh asks. The
  # directory holds the config backup taken before the dotfiles were linked
  # over them, and the log that every `fatal` points at, whose path was
  # printed only in the header at the start of the run. Default is to keep it:
  # an empty answer is not consent.
  if [[ -d "${JUPITER_TEMP}" ]]; then
    read -r -p "Delete ${JUPITER_TEMP} (backup and log)? (y/N): " reply < /dev/tty || true
    if [[ "${reply}" =~ ^[Yy]$ ]]; then
      rm -rf "${JUPITER_TEMP}"
      msg "Removed ${JUPITER_TEMP} (backup and log)."
    else
      msg "Kept ${JUPITER_TEMP}. Log file: ${LOG_FILE}"
    fi
  fi
}

# ==========================
# ARGUMENT PARSING
# ==========================

parse_arguments() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      -v | --version)
        version
        exit 0
        ;;
      *)
        error "Unknown option: $1"
        usage
        exit 1
        ;;
    esac
    shift
  done
}

# ==========================
# ERROR HANDLING & EXECUTION
# ==========================

trap 'cleanup_on_error ${LINENO}' ERR
# INT and TERM get their own handlers that exit. cleanup_on_exit is a plain
# cleanup function, and bash resumes at the next command after a trap handler
# returns, so sharing EXIT's handler with them meant a single Ctrl-C during
# `pacman -Syu` killed pacman, ran the cleanup, and then carried on with the
# rest of the install minus the sudo keepalive.
trap 'cleanup_on_exit' EXIT
trap 'cleanup_on_exit; exit 130' INT
trap 'cleanup_on_exit; exit 143' TERM

parse_arguments "$@"
main
