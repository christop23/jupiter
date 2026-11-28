# Niri WM Dotfiles

<div align="center">

**A productive and clean [Niri](https://github.com/YaLTeR/niri) setup with
[Noctalia](https://noctalia.dev) as the native desktop shell**  
_Wallpaper-driven theming • Rounded, borderless layouts • Minimal_

---

### Gallery

<img src="https://imgtree.co/preview/SSpLuySU.webp" alt="desktop.jpg" />

---

</div>

## Contents

- [Features](#features)
- [Installation](#installation)
  - [Stage 1: base.sh](#stage-1-basesh)
  - [Stage 2: install.sh](#stage-2-installsh)
- [What Gets Installed](#what-gets-installed)
- [Top Bar](#top-bar)
- [Theming](#theming)
- [Configuration Layout](#configuration-layout)
- [Preconfigured Tools](#preconfigured-tools)
- [Keybinds](#keybinds)

## Features

- Clean borderless look with 10px gaps and 12px rounded window corners that
  match the bar, with subtle window opacity (0.95 normally, 0.87 unfocused)
  while LibreWolf stays fully opaque
- One shell: Noctalia provides the bar, launcher, notifications, wallpaper,
  lock screen, OSD, clipboard, session menu and polkit agent
- The palette follows the wallpaper; Alacritty, GTK and niri are restyled
  automatically
- A single top bar with only useful indicators: hidden media when idle, CPU
  gauge with percentage, and an icon-only network widget
- Fish, Starship and Fastfetch configured out of the box

## Installation

Installation is **two required stages**, run in this order:

1. `base.sh` installs only what is needed to reach a working graphical login,
   then you reboot and log into Niri.
2. `install.sh` runs inside that Niri session and installs the desktop shell
   and links the dotfiles.

Both are necessary. Running `install.sh` on a fresh machine without first
running `base.sh` and logging in will fail: it needs the Wayland session,
`gsettings` and the user D-Bus services that stage 1 makes available.

Requirements for both stages:

```
  Fresh or minimal Arch Linux installation recommended
  Active internet connection required
  Sudo privileges needed
  At least 5GB free disk space
```

### Stage 1: base.sh

```bash
curl -fsSL https://raw.githubusercontent.com/christop23/jupiter/main/base.sh | bash
```

`base.sh` installs Niri, Alacritty, greetd with tuigreet, the GNOME/GTK
xdg-desktop-portal backends and the base build tools. It also sets up the greeter
and the NVIDIA path where applicable. A small PAM change to `/etc/pam.d/greetd`
makes your login password unlock GNOME Keyring, which Noctalia uses for its
encrypted clipboard and notification storage.

When `base.sh` finishes:

```bash
reboot
```

At the tuigreet prompt, select **Niri** and log in. Do not skip this login:
stage 2 needs a running Wayland session for `gsettings` and the user D-Bus
services Noctalia talks to.

### Stage 2: install.sh

From a terminal **inside that Niri session**:

```bash
curl -fsSL https://raw.githubusercontent.com/christop23/jupiter/main/install.sh | bash
```

`install.sh` will:

```
  Verify the system, sudo and the network
  Update packages and install the desktop stack (niri, noctalia, adw-gtk-theme, ...)
  Set the GTK theme to adw-gtk3 and the icon theme to Adwaita
  Verify the installed binaries
  Configure Fish and set it as the default shell
  Back up existing configs, clone the dotfiles and symlink them into ~/.config
  Install the wallpapers into ~/Pictures/Wallpapers
  Prepare the Noctalia state directory
```

Package transactions stream line by line to the terminal. If pacman asks you
to choose between providers, the numbered options appear **before** the prompt,
exactly as they do in `base.sh`.

Installation time is roughly 5-15 minutes depending on your connection.

## What Gets Installed

Core:

    Compositor:       Niri (scrollable-tiling Wayland compositor)
    Desktop shell:    Noctalia (bar, launcher, notifications, lock, wallpaper, OSD)
    Terminal:         Alacritty
    Shell:            Fish
    Prompt:           Starship
    System info:      Fastfetch

Applications and tools:

    Browser:          LibreWolf
    File manager:     Thunar
    Audio:            Pavucontrol
    Authentication:   Noctalia's built-in polkit agent
    Utilities:        eza, bat, bottom, 7zip, man-db, libnotify

There is no separate Waybar, Mako, GTKLock, Vicinae, awww or Matugen any more.
Noctalia replaces all of them.

## Top Bar

`noctalia/config.toml` defines one horizontal bar at the top. It is 34px thick,
uses 8px widget spacing, and is inset 10px from both ends and 10px from the
screen edge (`thickness = 34`, `widget_spacing = 8`, `margin_ends = 10`,
`margin_edge = 10`).

| Lane | Widgets |
| ---- | ------- |
| `start` | launcher, wallpaper, workspaces |
| `center` | clock |
| `end` | media, sysmon, tray, notifications, clipboard, network, bluetooth, volume, brightness, battery, control-center, session |

A few deliberate choices keep it quiet:

- `media` hides itself when nothing is playing, so there is no permanent
  "Nothing playing" label.
- `sysmon` shows CPU usage as a gauge plus a percentage, without the extra
  stat glyph.
- `network` shows only its status glyph; the interface name is still in the
  hover tooltip on wired connections.

Middle-click a bar widget to open its settings. GUI changes are saved to
`~/.local/state/noctalia/settings.toml` and take precedence over the tracked
config, so check that file if a setting appears to be ignored.

## Theming

Noctalia reads the current wallpaper, derives a palette and applies it through
its built-in templates. The tracked configuration in `noctalia/config.toml`
enables the `alacritty`, `gtk3`, `gtk4` and `niri` templates, so a wallpaper
change updates:

- `~/.config/alacritty/themes/noctalia.toml` (imported by `alacritty.toml`)
- `~/.config/gtk-3.0/gtk.css` and `~/.config/gtk-4.0/gtk.css`
  (`adw-gtk3` is the base GTK theme)
- `~/.config/niri/noctalia.kdl` (focus ring, borders, tab indicator, etc.)

Those generated files are gitignored. The imports and includes are already in
the tracked configs, so Noctalia never modifies a file in this repository.

The bar text uses `JetBrainsMono Nerd Font` via `[bar.main]` in
`noctalia/config.toml`. Noctalia's own status glyphs still come from its
bundled Tabler icon font, but app icons in the launcher and tray follow the GTK
icon theme. `install.sh` selects the stock `Adwaita` icon theme, so no extra
icon-theme bundle is needed.

Two settings files are involved:

| File | Role |
| ---- | ---- |
| `~/.config/noctalia/config.toml` | Hand-written defaults shipped here |
| `~/.local/state/noctalia/settings.toml` | GUI-managed overrides, written by Noctalia |

If a change made in Noctalia's Settings window appears to win over
`noctalia/config.toml`, that is expected: the GUI state takes precedence.
`noctalia config validate` checks the merged result.

### Wallpapers

`wallpapers/` is copied to `~/Pictures/Wallpapers` and is what Noctalia
browses. The `<Scheme>/<Dark|Light>/` tree is now just a way to organise the
images; the directory name no longer selects a GTK theme. Use
`MOD + W` to open the wallpaper panel, and its **Flatten** option to see every
scheme at once. Rotating wallpapers is off by default; enable it in
`[wallpaper.automation]` if you want it.

## Configuration Layout

Only these directories are symlinked into `~/.config`, and each is declared in
`CONFIG_FOLDERS` (or `CONFIG_FILES`) in `install.sh`:

    niri/         compositor config
    noctalia/     shell config
    alacritty/    terminal config
    fish/         shell config
    fastfetch/    system info config
    starship/     prompt config
    pavucontrol.ini

`niri/config.kdl` ends with `include "noctalia.kdl" optional=true`, and
`alacritty/alacritty.toml` imports
`~/.config/alacritty/themes/noctalia.toml`. Both are safe before Noctalia has
generated the files: niri skips a missing optional include and Alacritty skips
a missing import.

Qt applications use `QT_QPA_PLATFORMTHEME=gtk3`; `libqgtk3.so` comes from
`qt5-base` and `qt6-base`, so no `qt5ct`/`qt6ct` is needed.

## Preconfigured Tools

- Noctalia (bar, launcher, notifications, lock screen, session menu)
- Niri, Alacritty, Fish, Fastfetch, Starship
- Thunar, pavucontrol, LibreWolf, bottom
- Wallpapers in `~/Pictures/Wallpapers`

## Keybinds

> **Note:** `MOD` is the Super/Windows key when niri runs on a TTY, which is the
> normal case. niri maps it to Alt when running nested inside another
> compositor. Set `input { mod-key "Super" }` explicitly if you want it fixed.

### Applications

| Keybind              | Action                                        |
| -------------------- | --------------------------------------------- |
| `MOD + Return`       | Open terminal (Alacritty)                     |
| `MOD + Space`        | Open Noctalia app launcher                    |
| `MOD + B`            | Open LibreWolf                                |
| `MOD + E`            | Open Thunar                                   |
| `MOD + W`            | Open Noctalia wallpaper panel                 |
| `MOD + P`            | Open Noctalia session menu (lock, exit, ...)  |
| `MOD + V`            | Open clipboard history                        |
| `MOD + Shift + C`    | Open control center                           |
| `MOD + Shift + ,`    | Open Noctalia settings                        |
| `MOD + Shift + Q`    | Lock screen                                   |
| `MOD + G`            | Start Steam in Big Picture mode               |

### Window Management

| Keybind                            | Action                             |
| ---------------------------------- | ---------------------------------- |
| `MOD + Q`                          | Close focused window               |
| `MOD + H` or `MOD + Left`          | Focus window/column left           |
| `MOD + J` or `MOD + Down`          | Focus workspace down / window down |
| `MOD + K` or `MOD + Up`            | Focus workspace up / window up     |
| `MOD + L` or `MOD + Right`         | Focus window/column right          |
| `MOD + Shift + H` / `+ Left`       | Move column left                   |
| `MOD + Shift + J`                  | Move column to workspace down      |
| `MOD + Shift + K`                  | Move column to workspace up        |
| `MOD + Shift + Down`               | Move window down                   |
| `MOD + Shift + Up`                 | Move window up                     |
| `MOD + Shift + L` / `+ Right`      | Move column right                  |
| `MOD + Shift + Home` / `+ End`     | Move column to first/last          |
| `MOD + Home` / `MOD + End`         | Focus first/last column            |
| `ALT + Tab`                        | Noctalia window switcher           |
| `ALT + Shift + Tab`                | Window switcher, reverse order     |

### Mouse Navigation

Scroll without a modifier navigates; with a modifier it moves.

| Keybind                     | Action                        |
| --------------------------- | ----------------------------- |
| `MOD + Scroll Down`         | Focus workspace down          |
| `MOD + Scroll Up`           | Focus workspace up            |
| `MOD + Scroll Right`        | Focus column right            |
| `MOD + Scroll Left`         | Focus column left             |
| `MOD + Shift + Scroll Down` | Move column to workspace down |
| `MOD + Shift + Scroll Up`   | Move column to workspace up   |
| `MOD + Ctrl + Scroll Right` | Move column right             |
| `MOD + Ctrl + Scroll Left`  | Move column left              |
| `MOD + Ctrl + Scroll Down`  | Decrease window height by 5%  |
| `MOD + Ctrl + Scroll Up`    | Increase window height by 5%  |

### Workspaces and Monitors

| Keybind               | Action                        |
| --------------------- | ----------------------------- |
| `MOD + 1-9`           | Switch to workspace 1-9       |
| `MOD + Shift + 1-9`   | Move window to workspace 1-9  |
| `MOD + Tab`           | Previous workspace            |
| `MOD + Escape`        | Toggle overview                |
| `MOD + Ctrl + H/J/K/L`| Focus monitor left/down/up/right |
| `MOD + Ctrl + Arrows` | Focus monitor by direction     |
| `MOD + Shift + Ctrl + H/J/K/L` | Move column to monitor |
| `MOD + Shift + Ctrl + Arrows`  | Move column to monitor |

### Layout and Window Modes

| Keybind                | Action                        |
| ---------------------- | ----------------------------- |
| `MOD + C`              | Center focused column         |
| `MOD + Ctrl + C`       | Center all visible columns    |
| `MOD + [` / `MOD + ]`  | Column width -/+ 10%          |
| `MOD + Shift + [` / `]`| Window height -/+ 10%         |
| `MOD + T`              | Toggle floating window        |
| `MOD + F`              | Toggle fullscreen             |
| `MOD + M`              | Maximize column               |

### Utilities

| Keybind              | Action                              |
| -------------------- | ----------------------------------- |
| `MOD + Shift + Escape` | Show the hotkey overlay           |
| `MOD + S`            | Region screenshot (Noctalia)         |
| `MOD + Shift + S`    | Fullscreen screenshot               |
| `MOD + Ctrl + S`     | Window screenshot                   |
| `MOD + Alt + W`      | Toggle the Noctalia bar              |
| Volume/brightness/media keys | Handled by Noctalia          |

---
