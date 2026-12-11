# NVIDIA Status
<img src="screenshot.png" width="500" alt="NVIDIA Status Screenshot">
<img src="screenshot2.png" width="250" alt="NVIDIA Status Screenshot 2">

KDE Plasma 6 widget for monitoring NVIDIA GPU power state (`Suspended / D3cold` vs `Active / D0`), hardware telemetry, and active processes.

## Features
- **GPU Status Monitor**: Real-time monitoring of `Suspended (D3cold)` and `Active (D0)` power states via sysfs, plus `Active (Always On)` support for desktop GPUs without runtime PM.
- **Multi-GPU Support**: Configurable per-instance PCI address binding to independently monitor multiple NVIDIA cards on the same system (with `/proc/driver/nvidia/gpus` fallback when `lspci` is unavailable).
- **GPU Model Detection**: Automatically detects and displays your clean GPU model name (e.g. `RTX 4060`, `RTX 5060 Ti`) with a toggle in settings.
- **Process Tracking**: Lists applications using the dGPU with GPU utilization (%) and VRAM memory consumption.
- **Process Icon Resolution**: Automatically resolves desktop icons for apps, games, tools, and system processes running on the dGPU (native apps, Flatpaks, live KDE Task Manager window icons, Steam library cache, and direct `.exe` icon extraction for Wine/Bottles/Proton/Lutris games).
- **Flexible Display Modes**: Works natively as a **System Tray** applet (auto-hides into `^` when suspended under *Shown when relevant*), a standalone panel widget, or a floating desktop widget—with optional compact panel badges (active app count or `°C · W`) and a live hover tooltip.
- **"Why Won't the GPU Sleep?" Diagnostics**: When the GPU is active (`D0`) with zero detected CUDA/graphics apps, passively checks DRM external displays, non-CUDA `fuser` device blockers, companion HDMI audio state, `power/control`, and `DynamicPowerManagement` without waking the GPU.
- **GPU Telemetry, VRAM Meter & Mini-Chart**: Visual progress bar for total dGPU VRAM allocation along with live temperature (°C with warning/critical states), power draw & power limit (Watts), overall GPU utilization (%), performance state (`P0`–`P8`), fan speed (%), GPU clock (MHz), and a rolling utilization mini-chart in desktop widget mode.
- **Process Management**: Click a process row to focus its window, terminate (`SIGTERM`) or force kill (`SIGKILL`) individual user apps, or use **Close All GPU Apps** (with confirmation). Supports hiding system/compositor processes (`kwin_wayland`, `plasmashell`, `Xwayland`) into a compact footer.
- **Smart Power Guardian & Background Monitoring**: Automatically pauses polling when user applications close (monitoring `/dev/nvidia*` and `/dev/nvidia-uvm` passively via `fuser`) so the dGPU enters `D3cold` sleep. Optional lightweight background polling keeps tooltips and badges fresh without `pmon` overhead or stretching brief probes.
- **Thermal & Battery Alerts**: Optional desktop notifications when the GPU reaches a critical temperature or stays awake on battery power past a configurable delay.
- **Configurable Process Sorting**: Sort processes by GPU Usage (SM %), VRAM allocation, or Process Name with ascending/descending toggles.
- **Proton / DXVK Support**: Accurately tracks GPU percentage for Vulkan and Direct3D games.
- **Dynamic Discovery**: Automatically detects `nvidia-smi` across system and user binary paths.
- **Persistent Header**: Optional pinning to keep popups open, manual Refresh button, and shortcut to settings.

## Requirements
- KDE Plasma 6
- NVIDIA Proprietary Driver
- `nvidia-smi` (optional — for process list & telemetry)

## Installation

### From KDE Store (Recommended)
You can install this applet directly through KDE Plasma:
1. Right-click your panel or desktop and select **Add Widgets...**
2. Click **Get New Widgets...** -> **Download New Plasma Widgets**
3. Search for **NVIDIA Status** and click **Install**

Alternatively, view or download it directly from the [KDE Store](https://store.kde.org/p/2354531/).

### From Source
1. Clone the repository:
   ```bash
   git clone https://github.com/UserCel/plasma-applet-nvidia-status.git
   ```
2. Install the widget:
   ```bash
   kpackagetool6 -t Plasma/Applet -i package/
   ```
   *To update an existing installation (preserving System Tray visibility settings):*
   ```bash
   systemctl --user stop plasma-plasmashell
   kpackagetool6 -t Plasma/Applet -u package/
   systemctl --user start plasma-plasmashell
   ```

## Configuration
Settings are organized into three tabs:
- **General**: Panel layout & compact badge mode (icon only, app count, or `°C · W`), GPU model display, desktop utilization mini-chart, polling interval, background monitoring toggle, and multi-GPU PCI address selection.
- **Processes & Alerts**: Process termination toggle, app icons, default sorting & order, hide system processes toggle, thermal warning/critical thresholds & overheat notifications, and battery wake notifications.
- **Appearance**: Customizable colors for `Active (D0)`, `Suspended (D3cold)`, `Resuming/Suspending`, and `Unknown` states.
- **System Tray Visibility**: Disabled by default so existing desktop/panel/multi-GPU setups aren't altered on update. To enable it in the tray, open **Configure System Tray → Entries** and switch **NVIDIA Status** from **Disabled** to **Shown when relevant** (auto-hides into `^` when suspended), **Always shown**, or **Always hidden**.

## License
GPL-3.0-or-later
