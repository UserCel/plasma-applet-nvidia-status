import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.components 3.0 as PlasmaComponents3
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.extras as PlasmaExtras
import org.kde.taskmanager as TaskManager
import org.kde.quickcharts as Charts

PlasmoidItem {
    id: root

    Plasmoid.icon: root.isGpuOnline
        ? Qt.resolvedUrl("../assets/nvidia-active.svg")
        : Qt.resolvedUrl("../assets/nvidia-suspended.svg")
    Plasmoid.status: root.status === "suspended"
        ? PlasmaCore.Types.PassiveStatus
        : PlasmaCore.Types.ActiveStatus
    hideOnWindowDeactivate: !Plasmoid.configuration.pinned

    Layout.minimumWidth: root.isOnDesktop ? Kirigami.Units.gridUnit * 18 : -1
    Layout.minimumHeight: root.isOnDesktop ? Kirigami.Units.gridUnit * 16 : -1

    // --- Properties ---
    property string status: "unknown"
    property string statusText: i18n("Checking...")
    property var lastUpdate: new Date()
    property string sortField: (plasmoid.configuration && plasmoid.configuration.sortField) || "sm"
    property bool sortDescending: plasmoid.configuration && plasmoid.configuration.sortDescending !== undefined ? plasmoid.configuration.sortDescending : true
    property bool allowProcessTermination: plasmoid.configuration && plasmoid.configuration.allowProcessTermination !== undefined ? plasmoid.configuration.allowProcessTermination : true
    property bool showProcessIcons: plasmoid.configuration && plasmoid.configuration.showProcessIcons !== undefined ? plasmoid.configuration.showProcessIcons : true
    property var steamAppMap: ({})
    property string userHome: ""
    property double vramUsedMb: 0
    property double vramTotalMb: 0
    property int gpuTemp: 0
    property var gpuPowerDraw: null
    property var gpuPowerLimit: null
    property var gpuUtil: null
    property string gpuPstate: ""
    property var gpuFanSpeed: null
    property var gpuClockMhz: null
    property var telemetryHistory: []
    property var sleepDiagnostics: []
    property bool onBattery: false
    property double gpuWakeTimestamp: 0
    property bool batteryWakeNotified: false
    property bool overheatNotified: false
    property double lastBgSmiQueryMs: 0
    property bool confirmCloseAll: false
    readonly property double vramPercent: vramTotalMb > 0 ? Math.min(100, Math.max(0, (vramUsedMb / vramTotalMb) * 100)) : 0
    property var processHistory: ({})
    property var rawGpuProcesses: []
    property var gpuProcesses: sortProcesses(rawGpuProcesses, sortField, sortDescending)
    readonly property bool monitorActiveInBackground: plasmoid.configuration && plasmoid.configuration.monitorActiveInBackground !== undefined ? plasmoid.configuration.monitorActiveInBackground : true
    readonly property bool hideSystemProcesses: plasmoid.configuration && plasmoid.configuration.hideSystemProcesses !== undefined ? plasmoid.configuration.hideSystemProcesses : true
    readonly property bool showTelemetryChart: plasmoid.configuration && plasmoid.configuration.showTelemetryChart !== undefined ? plasmoid.configuration.showTelemetryChart : false
    readonly property string compactBadgeMode: (plasmoid.configuration && plasmoid.configuration.compactBadgeMode) || "none"
    readonly property int tempWarningThreshold: (plasmoid.configuration && plasmoid.configuration.tempWarningThreshold) || 75
    readonly property int tempCriticalThreshold: (plasmoid.configuration && plasmoid.configuration.tempCriticalThreshold) || 85
    readonly property bool notifyOnBatteryWake: (plasmoid.configuration && plasmoid.configuration.notifyOnBatteryWake) || false
    readonly property int batteryWakeDelaySec: (plasmoid.configuration && plasmoid.configuration.batteryWakeDelaySec) || 30
    readonly property bool notifyOnOverheat: (plasmoid.configuration && plasmoid.configuration.notifyOnOverheat) || false
    readonly property var visibleGpuProcesses: {
        if (!root.hideSystemProcesses) return root.gpuProcesses;
        return root.gpuProcesses.filter(p => root.isUserProcess(p));
    }
    readonly property int hiddenSystemProcessCount: Math.max(0, root.gpuProcesses.length - root.visibleGpuProcesses.length)
    readonly property int activeUserProcessCount: {
        let count = 0;
        for (let i = 0; i < root.gpuProcesses.length; i++) {
            if (root.isUserProcess(root.gpuProcesses[i])) count++;
        }
        return count;
    }
    readonly property int systemProcessCount: Math.max(0, root.gpuProcesses.length - root.activeUserProcessCount)
    property string nvidiaSmiPath: ""
    property bool hasNvidiaSmi: nvidiaSmiPath !== ""
    readonly property string getProcessCmd: root.buildProcessCmd(root.nvidiaSmiPath, root.configuredPciAddress)
    property bool showGpuModel: plasmoid.configuration && plasmoid.configuration.showGpuModel !== undefined ? plasmoid.configuration.showGpuModel : true
    property string gpuModelName: ""
    property string detectedPciAddress: ""
    readonly property string rawConfiguredPciAddress: (plasmoid.configuration && plasmoid.configuration.pciAddress) ? root.normalizePciAddress(plasmoid.configuration.pciAddress) : "0000:01:00.0"
    readonly property string configuredPciAddress: root.detectedPciAddress || root.rawConfiguredPciAddress || "0000:01:00.0"
    readonly property string shortPciAddress: {
        const addr = root.configuredPciAddress;
        return addr.replace(/^0000:/, "");
    }
    readonly property string cardDisplayName: (root.showGpuModel && root.gpuModelName) ? (root.gpuModelName + " (" + root.shortPciAddress + ")") : ("GPU (" + root.shortPciAddress + ")")
    readonly property string fuserCmd: root.buildFuserCmd(root.configuredPciAddress)
    property bool isBackingOff: false
    property var baselineFuserPids: []
    property int idleCooldownTicks: 0
    readonly property int maxCooldownTicks: 3
    property bool smiQueryInFlight: false
    property int wakeRetriesRemaining: 0
    property var attemptedExeIcons: ({})
    property int taskModelRevision: 0
    readonly property bool isGpuOnline: status === "active" || status === "unsupported"

    function queryProcessesNow(force, includePmon) {
        const allowBg = root.monitorActiveInBackground && root.isGpuOnline;
        if ((!root.isViewActive && !allowBg) || !root.isGpuOnline || !root.hasNvidiaSmi) return;
        const usePmon = (includePmon !== undefined) ? includePmon : root.isViewActive;
        const cmd = root.buildProcessCmd(root.nvidiaSmiPath, root.configuredPciAddress, usePmon);
        if (!cmd) return;
        if (root.smiQueryInFlight && !force) return;
        root.smiQueryInFlight = true;
        if (!root.isViewActive) {
            root.lastBgSmiQueryMs = Date.now();
        }
        gpuProcessesSource.disconnectSource(cmd);
        gpuProcessesSource.connectSource(cmd);
    }

    onRawConfiguredPciAddressChanged: {
        if (root.detectedPciAddress && root.detectedPciAddress !== root.rawConfiguredPciAddress) {
            root.detectedPciAddress = "";
        }
        root.refreshGpuIdentity();
    }

    onConfiguredPciAddressChanged: {
        const addr = root.configuredPciAddress;
        root.processHistory = {};
        root.rawGpuProcesses = [];
        root.vramUsedMb = 0;
        root.vramTotalMb = 0;
        root.gpuTemp = 0;
        root.gpuPowerDraw = null;
        root.gpuPowerLimit = null;
        root.gpuUtil = null;
        root.gpuPstate = "";
        root.gpuFanSpeed = null;
        root.gpuClockMhz = null;
        root.telemetryHistory = [];
        root.sleepDiagnostics = [];
        root.confirmCloseAll = false;
        root.isBackingOff = false;
        root.idleCooldownTicks = 0;
        root.baselineFuserPids = [];
        root.smiQueryInFlight = false;
        if (!root.isValidPciAddress(addr)) return;
        gpuStatusSource.disconnectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
        gpuStatusSource.connectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
        root.queryProcessesNow(true);
    }

    function isValidPciAddress(addr) {
        return typeof addr === "string" && /^[0-9a-f]{4,8}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f]$/.test(addr);
    }

    function normalizePciAddress(raw) {
        if (!raw) return "";
        let s = String(raw).trim().toLowerCase();
        s = s.split(/\s+/)[0].replace(/:$/, "");
        s = s.replace(/^([0-9a-f]{4,8}:[0-9a-f]{2})\.([0-9a-f]{2}\.[0-9a-f])$/, "$1:$2");
        s = s.replace(/^([0-9a-f]{2})\.([0-9a-f]{2}\.[0-9a-f])$/, "$1:$2");
        s = s.replace(/^0000([0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f])$/, "$1");
        if (/^[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f]$/.test(s)) {
            s = "0000:" + s;
        }
        return s;
    }

    function cleanGpuModelName(raw) {
        if (!raw) return "";
        return raw.replace(/^NVIDIA\s+/i, "")
                  .replace(/^GeForce\s+/i, "")
                  .replace(/\s+Laptop\s+GPU/i, "")
                  .replace(/\s+with\s+Max-Q\s+Design/i, " Max-Q")
                  .replace(/\s+Max-Q\s*\/\s*Mobile/i, "")
                  .replace(/\s+GPU$/i, "")
                  .trim();
    }

    function buildGpuDetectCmd(preferredAddr) {
        const norm = root.normalizePciAddress(preferredAddr);
        const addr = root.isValidPciAddress(norm) ? norm : "0000:01:00.0";
        return "addr=\"" + addr + "\"; " +
            "if [ ! -d \"/proc/driver/nvidia/gpus/$addr\" ] && [ ! -e \"/sys/bus/pci/drivers/nvidia/$addr\" ]; then " +
            "  for d in /proc/driver/nvidia/gpus/*:*:*.* /sys/bus/pci/drivers/nvidia/*:*:*.*; do " +
            "    if [ -e \"$d\" ]; then addr=$(basename \"$d\"); break; fi; " +
            "  done; " +
            "  if [ ! -d \"/proc/driver/nvidia/gpus/$addr\" ] && [ ! -e \"/sys/bus/pci/drivers/nvidia/$addr\" ]; then " +
            "    lspci_addr=$(lspci -d 10de:: -D 2>/dev/null | grep -E 'VGA|3D' | head -n 1 | awk '{print $1}'); " +
            "    [ -n \"$lspci_addr\" ] && addr=\"$lspci_addr\"; " +
            "  fi; " +
            "fi; " +
            "echo \"ADDR=$addr\"; " +
            "model=$(grep -s '^Model:' \"/proc/driver/nvidia/gpus/$addr/information\" 2>/dev/null | sed 's/Model:[ \\t]*//'); " +
            "[ -z \"$model\" ] && model=$(lspci -s \"$addr\" 2>/dev/null | sed -n 's/.*\\[\\(.*\\)\\].*/\\1/p'); " +
            "echo \"MODEL=$model\"";
    }

    function parseGpuDetectOutput(stdout) {
        const result = { address: "", model: "" };
        if (!stdout) return result;
        const lines = String(stdout).split(/\r?\n/);
        for (let i = 0; i < lines.length; i++) {
            const line = lines[i].trim();
            if (line.indexOf("ADDR=") === 0) {
                result.address = root.normalizePciAddress(line.substring(5));
            } else if (line.indexOf("MODEL=") === 0) {
                result.model = root.cleanGpuModelName(line.substring(6));
            }
        }
        return result;
    }

    function refreshGpuIdentity() {
        const cmd = root.buildGpuDetectCmd(root.rawConfiguredPciAddress);
        gpuModelSource.disconnectSource(cmd);
        gpuModelSource.connectSource(cmd);
    }

    function buildProcessCmd(smiPath, pciAddr, includePmon) {
        if (!smiPath) return "";
        const norm = root.normalizePciAddress(pciAddr);
        const target = root.isValidPciAddress(norm) ? " -i " + norm : "";
        const usePmon = (includePmon !== false);
        const pmonPart = usePmon ? (smiPath + " pmon -c 1" + target + "; ") : "";
        return pmonPart + "echo \"---PROCESSES---\"; " + smiPath + target + "; echo \"---TELEMETRY---\"; " + smiPath + target + " --query-gpu=memory.used,memory.total,temperature.gpu,power.draw,utilization.gpu,pstate,power.limit,fan.speed,clocks.gr --format=csv,noheader,nounits";
    }

    function buildFuserCmd(pciAddr) {
        const norm = root.normalizePciAddress(pciAddr);
        const addr = root.isValidPciAddress(norm) ? norm : "0000:01:00.0";
        return "dev=\"/dev/nvidia$(grep -s 'Device Minor:' /proc/driver/nvidia/gpus/" + addr + "/information 2>/dev/null | awk '{print $NF}')\"; [ -e \"$dev\" ] || dev=\"/dev/nvidia0\"; fuser \"$dev\" /dev/nvidiactl /dev/nvidia-modeset /dev/nvidia-uvm 2>/dev/null";
    }

    function buildDiagnosticsCmd(pciAddr) {
        const norm = root.normalizePciAddress(pciAddr);
        const addr = root.isValidPciAddress(norm) ? norm : "0000:01:00.0";
        const audioAddr = addr.replace(/\.[0-9a-f]$/, ".1");
        return "ctrl=$(cat /sys/bus/pci/devices/" + addr + "/power/control 2>/dev/null); " +
            "[ -n \"$ctrl\" ] && echo \"PM_CONTROL=$ctrl\"; " +
            "dpm=$(grep -s 'DynamicPowerManagement:' /proc/driver/nvidia/params 2>/dev/null | awk '{print $NF}'); " +
            "[ -n \"$dpm\" ] && echo \"DPM=$dpm\"; " +
            "for st in /sys/class/drm/card*-*/status; do " +
            "  [ -r \"$st\" ] || continue; " +
            "  [ \"$(cat \"$st\" 2>/dev/null)\" = \"connected\" ] || continue; " +
            "  conn=$(basename \"$(dirname \"$st\")\"); " +
            "  card=${conn%%-*}; " +
            "  devpath=$(readlink -f \"/sys/class/drm/$card/device\" 2>/dev/null); " +
            "  [ \"$(basename \"$devpath\")\" = \"" + addr + "\" ] && echo \"DISPLAY=$conn\"; " +
            "done; " +
            "dev=\"/dev/nvidia$(grep -s 'Device Minor:' /proc/driver/nvidia/gpus/" + addr + "/information 2>/dev/null | awk '{print $NF}')\"; [ -e \"$dev\" ] || dev=\"/dev/nvidia0\"; " +
            "pids=$(fuser \"$dev\" /dev/nvidiactl /dev/nvidia-modeset /dev/nvidia-uvm 2>/dev/null | tr ' ' '\\n' | grep -E '^[0-9]+$' | sort -u | tr '\\n' ',' | sed 's/,$//'); " +
            "[ -n \"$pids\" ] && ps -p \"$pids\" -o pid=,comm= 2>/dev/null | sed 's/^ *//' | while read -r p c; do echo \"BLOCKER=$p:$c\"; done; " +
            "if [ -e \"/sys/bus/pci/devices/" + audioAddr + "/power/runtime_status\" ]; then " +
            "  ast=$(cat \"/sys/bus/pci/devices/" + audioAddr + "/power/runtime_status\" 2>/dev/null); " +
            "  [ \"$ast\" = \"active\" ] && echo \"AUDIO_ACTIVE=" + audioAddr + "\"; " +
            "fi";
    }

    function parseDiagnosticsOutput(output) {
        const reasons = [];
        if (!output) return reasons;
        const lines = String(output).split("\n");
        const displays = [];
        const blockers = [];
        let pmControl = "";
        let dpm = "";
        let audioActive = "";

        for (let i = 0; i < lines.length; i++) {
            const line = lines[i].trim();
            if (!line) continue;
            if (line.indexOf("DISPLAY=") === 0) {
                displays.push(line.substring(8));
            } else if (line.indexOf("PM_CONTROL=") === 0) {
                pmControl = line.substring(11).trim();
            } else if (line.indexOf("DPM=") === 0) {
                dpm = line.substring(4).trim();
            } else if (line.indexOf("BLOCKER=") === 0) {
                blockers.push(line.substring(8).trim());
            } else if (line.indexOf("AUDIO_ACTIVE=") === 0) {
                audioActive = line.substring(13).trim();
            }
        }

        if (displays.length > 0) {
            reasons.push({
                icon: "video-display-symbolic",
                title: i18n("External display connected"),
                detail: displays.join(", ")
            });
        }
        if (blockers.length > 0) {
            reasons.push({
                icon: "application-x-executable-symbolic",
                title: i18n("Process holding GPU device"),
                detail: blockers.join(", ")
            });
        }
        if (audioActive) {
            reasons.push({
                icon: "audio-card-symbolic",
                title: i18n("Companion HDMI audio is active"),
                detail: audioActive
            });
        }
        if (pmControl && pmControl !== "auto") {
            reasons.push({
                icon: "configure-symbolic",
                title: i18n("Runtime PM control is '%1' (expected 'auto')", pmControl),
                detail: "/sys/bus/pci/devices/.../power/control"
            });
        }
        if (dpm !== "" && dpm === "0") {
            reasons.push({
                icon: "battery-caution-symbolic",
                title: i18n("DynamicPowerManagement is disabled (0)"),
                detail: "NVreg_DynamicPowerManagement"
            });
        }
        return reasons;
    }

    function parseTelemetryCsv(telemetryOut) {
        if (!telemetryOut) return null;
        const tFields = String(telemetryOut).trim().split(",");
        if (tFields.length < 3) return null;
        const usedMb = parseFloat(tFields[0].trim()) || 0;
        const totalMb = parseFloat(tFields[1].trim()) || 0;
        const tempC = parseInt(tFields[2].trim()) || 0;
        let powerW = null;
        if (tFields.length >= 4) {
            const rawPwr = tFields[3].trim();
            if (rawPwr && rawPwr !== "[N/A]" && !isNaN(parseFloat(rawPwr))) {
                powerW = Math.round(parseFloat(rawPwr) * 10) / 10;
            }
        }
        let utilPct = null;
        if (tFields.length >= 5) {
            const rawUtil = tFields[4].trim();
            if (rawUtil && rawUtil !== "[N/A]" && !isNaN(parseFloat(rawUtil))) {
                utilPct = Math.round(parseFloat(rawUtil));
            }
        }
        let pstate = "";
        if (tFields.length >= 6) {
            const rawPs = tFields[5].trim();
            if (rawPs && rawPs !== "[N/A]" && /^P\d+$/i.test(rawPs)) {
                pstate = rawPs.toUpperCase();
            }
        }
        let powerLimitW = null;
        if (tFields.length >= 7) {
            const rawLim = tFields[6].trim();
            if (rawLim && rawLim !== "[N/A]" && !isNaN(parseFloat(rawLim))) {
                powerLimitW = Math.round(parseFloat(rawLim) * 10) / 10;
            }
        }
        let fanSpeedPct = null;
        if (tFields.length >= 8) {
            const rawFan = tFields[7].trim();
            if (rawFan && rawFan !== "[N/A]" && !isNaN(parseFloat(rawFan))) {
                fanSpeedPct = Math.round(parseFloat(rawFan));
            }
        }
        let gpuClockMhz = null;
        if (tFields.length >= 9) {
            const rawClk = tFields[8].trim();
            if (rawClk && rawClk !== "[N/A]" && !isNaN(parseFloat(rawClk))) {
                gpuClockMhz = Math.round(parseFloat(rawClk));
            }
        }
        return {
            usedMb: usedMb,
            totalMb: totalMb,
            tempC: tempC,
            powerW: powerW,
            utilPct: utilPct,
            pstate: pstate,
            powerLimitW: powerLimitW,
            fanSpeedPct: fanSpeedPct,
            gpuClockMhz: gpuClockMhz
        };
    }

    function parseProcessData(pmonOut, smiOut, prevHistory) {
        const historyIn = prevHistory || {};
        // 1. Parse pmon data
        const pmonMap = {};
        const pmonLines = String(pmonOut || "").split("\n");
        for (let i = 2; i < pmonLines.length; i++) {
            const line = pmonLines[i].trim();
            if (!line || line.startsWith("#")) continue;
            const parts = line.split(/\s+/);
            if (parts.length >= 10) {
                const pid = parts[1];
                const type = parts[2];
                const sm = parts[3];
                const mem = parts[4];
                const name = parts.slice(9).join(" ").trim();
                if (name && name !== "-") {
                    pmonMap[pid] = { pid: pid, type: type, sm: sm, mem: mem, name: name };
                }
            }
        }

        // 2. Parse standard nvidia-smi process table data & overall GPU utilization
        let overallGpuUtil = null;
        const processMap = {};
        const smiLines = String(smiOut || "").split("\n");
        const procRegex = /\|\s*\d+\s+(?:N\/A|\d+)\s+(?:N\/A|\d+)\s+(\d+)\s+(\S+)\s+(.*?)\s+(\d+(?:\.\d+)?\s*(?:MiB|MB|GiB|GB))\s*\|/;

        for (let i = 0; i < smiLines.length; i++) {
            const line = smiLines[i];
            if (line.indexOf("MiB /") !== -1 || line.indexOf("GiB /") !== -1 || line.indexOf("MB /") !== -1) {
                const matchUtil = line.match(/\|\s*(\d+)%\s+(?:Default|Exclusive|Prohibited|Process)/);
                if (matchUtil) {
                    overallGpuUtil = parseFloat(matchUtil[1]);
                }
            }

            const match = line.match(procRegex);
            if (match) {
                const pid = match[1];
                const type = match[2];
                const fullName = match[3].trim();
                let name = fullName;
                const vram = match[4].trim();

                if (name.lastIndexOf("\\") !== -1) {
                    name = name.substring(name.lastIndexOf("\\") + 1);
                } else if (name.lastIndexOf("/") !== -1) {
                    name = name.substring(name.lastIndexOf("/") + 1);
                }

                processMap[pid] = { pid: pid, type: type, name: name, fullName: fullName, vram: vram };
            }
        }

        // If smiOut didn't return process lines, fallback to pmon processes
        for (const pid in pmonMap) {
            if (!processMap[pid]) {
                processMap[pid] = {
                    pid: pid,
                    type: pmonMap[pid].type,
                    name: pmonMap[pid].name,
                    vram: pmonMap[pid].mem !== "-" ? pmonMap[pid].mem + "%" : "0 MB"
                };
            }
        }

        // Count active user processes
        let totalUserProcs = 0;
        for (const pid in processMap) {
            if (root.isUserProcess(processMap[pid])) {
                totalUserProcs++;
            }
        }

        // 3. Build merged process list with smoothing and overall GPU utilization fallback
        const newHistory = {};
        const finalProcesses = [];

        for (const pid in processMap) {
            const item = processMap[pid];
            const pmonItem = pmonMap[pid];

            let name = item.name;
            if (pmonItem && pmonItem.name && pmonItem.name.length > 0 && name.indexOf("...") !== -1) {
                name = pmonItem.name;
            }

            let rawSm = pmonItem ? pmonItem.sm : "-";
            let smVal = (rawSm === "-" || rawSm === undefined) ? null : parseFloat(rawSm);
            if (isNaN(smVal)) smVal = null;

            const key = pid;
            const prev = historyIn[key];

            let smGrace = 0;

            if (smVal !== null && smVal > 0) {
                smGrace = 0;
            } else if (prev && prev.sm > 0 && prev.smGrace < 30) {
                smVal = prev.sm;
                smGrace = prev.smGrace + 1;
            } else if (root.isUserProcess(item) && overallGpuUtil !== null && overallGpuUtil > 0) {
                smVal = (totalUserProcs > 1) ? Math.round(overallGpuUtil / totalUserProcs) : overallGpuUtil;
                smGrace = 0;
            }

            const finalSm = (smVal !== null && !isNaN(smVal)) ? smVal : 0;
            const finalMem = item.vram || (pmonItem && pmonItem.mem !== "-" ? pmonItem.mem + "%" : "0 MB");

            newHistory[key] = {
                sm: finalSm,
                smGrace: smGrace,
                vram: finalMem
            };

            finalProcesses.push({
                "pid": pid,
                "type": item.type,
                "sm": finalSm.toString(),
                "mem": finalMem,
                "name": name,
                "fullName": item.fullName || name
            });
        }

        return {
            processes: finalProcesses,
            history: newHistory,
            overallGpuUtil: overallGpuUtil
        };
    }

    function formatVramMb(mb) {
        if (!mb || isNaN(mb)) return "0 MB";
        if (mb >= 1024) {
            return (mb / 1024).toFixed(2) + " GB";
        }
        return Math.round(mb) + " MB";
    }

    function isUserProcess(proc) {
        if (!proc) return false;
        const rawName = (proc.name || "").toLowerCase();
        let basename = rawName;
        const lastSlash = Math.max(rawName.lastIndexOf("/"), rawName.lastIndexOf("\\"));
        if (lastSlash !== -1) {
            basename = rawName.substring(lastSlash + 1);
        }

        if (basename === "kwin_wayland" || basename === "xwayland" || basename === "xorg" || basename === "systemd" || basename === "plasmashell" || basename === "kwin") {
            return false;
        }
        return true;
    }

    function isGenericTaskIcon(iconVal) {
        if (!iconVal) return true;
        if (typeof iconVal === "string") {
            const s = iconVal.trim().toLowerCase();
            return !s || s === "application-x-executable" || s === "wayland" || s === "xorg" || s === "unknown";
        }
        return false;
    }

    function matchTaskIconFromList(taskEntries, pid, procName) {
        if (!taskEntries || !taskEntries.length) return null;
        const cleanPid = String(pid === undefined || pid === null ? "" : pid).trim();

        // 1. Exact PID match
        if (cleanPid) {
            for (let i = 0; i < taskEntries.length; i++) {
                const entry = taskEntries[i];
                if (String(entry.pid || "") === cleanPid && !root.isGenericTaskIcon(entry.icon)) {
                    return entry.icon;
                }
            }
        }

        // 2. Normalized name/title match (handles Flatpak/Wine PID namespace mismatches)
        if (!procName) return null;
        let base = String(procName).toLowerCase().trim();
        const lastSlash = Math.max(base.lastIndexOf("/"), base.lastIndexOf("\\"));
        if (lastSlash !== -1) base = base.substring(lastSlash + 1);
        base = base.replace(/\.(exe|bin)$/, "").replace(/-bin$/, "");
        const cleanTarget = base.replace(/[^a-z0-9]/g, "");
        if (cleanTarget.length < 4) return null;

        for (let i = 0; i < taskEntries.length; i++) {
            const entry = taskEntries[i];
            if (root.isGenericTaskIcon(entry.icon)) continue;
            const candidates = [entry.appId, entry.appName, entry.display];
            for (let j = 0; j < candidates.length; j++) {
                const c = String(candidates[j] || "").toLowerCase().replace(/[^a-z0-9]/g, "");
                if (!c) continue;
                if (c === cleanTarget || (c.length >= 4 && (c.indexOf(cleanTarget) !== -1 || cleanTarget.indexOf(c) !== -1))) {
                    return entry.icon;
                }
            }
        }
        return null;
    }

    function findTaskIcon(pid, procName) {
        const count = tasksModel ? tasksModel.count : 0;
        if (count <= 0) return null;
        const entries = [];
        for (let i = 0; i < count; i++) {
            const idx = tasksModel.index(i, 0);
            entries.push({
                pid: tasksModel.data(idx, TaskManager.AbstractTasksModel.AppPid),
                appId: tasksModel.data(idx, TaskManager.AbstractTasksModel.AppId),
                appName: tasksModel.data(idx, TaskManager.AbstractTasksModel.AppName),
                display: tasksModel.data(idx, Qt.DisplayRole),
                icon: tasksModel.data(idx, Qt.DecorationRole)
            });
        }
        return root.matchTaskIconFromList(entries, pid, procName);
    }

    function resolveProcessIcon(procName, pid, _taskRev) {
        if (!procName) return "application-x-executable";
        const rawName = (procName || "").toLowerCase().trim();
        let basename = rawName;
        const lastSlash = Math.max(rawName.lastIndexOf("/"), rawName.lastIndexOf("\\"));
        if (lastSlash !== -1) {
            basename = rawName.substring(lastSlash + 1);
        }
        if (basename.endsWith(".exe")) {
            basename = basename.substring(0, basename.length - 4);
        }
        if (basename.endsWith(".bin")) {
            basename = basename.substring(0, basename.length - 4);
        }
        if (basename.endsWith("-bin")) {
            basename = basename.substring(0, basename.length - 4);
        }

        const iconMap = {
            "firefox": "org.mozilla.firefox",
            "chrome": "com.google.Chrome",
            "google-chrome": "com.google.Chrome",
            "chromium": "org.chromium.Chromium",
            "brave": "com.brave.Browser",
            "edge": "msedge",
            "steam": "steam",
            "steamwebhelper": "steam",
            "blender": "org.blender.Blender",
            "obs": "com.obsproject.Studio",
            "obs64": "com.obsproject.Studio",
            "code": "com.visualstudio.code",
            "vscodium": "com.vscodium.codium",
            "discord": "com.discordapp.Discord",
            "spotify": "com.spotify.Client",
            "vlc": "org.videolan.VLC",
            "mpv": "io.mpv.Mpv",
            "gimp": "org.gimp.GIMP",
            "inkscape": "org.inkscape.Inkscape",
            "kwin_wayland": "kwin",
            "plasmashell": "plasma",
            "xwayland": "xorg",
            "xorg": "xorg",
            "alacritty": "alacritty",
            "kitty": "kitty",
            "konsole": "utilities-terminal",
            "heroic": "com.heroicgameslauncher.hgl",
            "lutris": "net.lutris.Lutris",
            "dolphin": "system-file-manager",
            "glxgears": "utilities-system-monitor",
            "vkmark": "utilities-system-monitor",
            "furmark": "preferences-system-performance",
            "gputest": "preferences-system-performance",
            "nvtop": "utilities-terminal",
            "htop": "utilities-terminal",
            "btop": "utilities-terminal"
        };

        if (iconMap[basename]) {
            return iconMap[basename];
        }

        // 1. Live KDE Task Manager window icon (native _NET_WM_ICON / .desktop match)
        const taskIcon = root.findTaskIcon(pid, procName);
        if (taskIcon) {
            return taskIcon;
        }

        const clean = basename.replace(/[^a-z0-9]/g, "");

        // 2. Check if direct extracted .exe icon exists in cache for Windows binaries
        if (rawName.endsWith(".exe") && root.userHome) {
            const cachePath = "file://" + root.userHome + "/.cache/nvidia_status_applet_icons/" + clean + ".png";
            return cachePath;
        }

        // 3. Check Steam appmanifest librarycache logo
        if (root.steamAppMap && root.steamAppMap[clean]) {
            const appId = root.steamAppMap[clean];
            if (root.userHome) {
                return "file://" + root.userHome + "/.local/share/Steam/appcache/librarycache/" + appId + "/logo.png";
            }
        }

        return basename;
    }

    function buildExeIconExtractCmd(procName, userHome, pid) {
        if (!procName || !userHome) return "";
        const rawName = String(procName).trim();
        if (!rawName.toLowerCase().endsWith(".exe")) return "";

        let basename = rawName;
        const lastSlash = Math.max(rawName.lastIndexOf("/"), rawName.lastIndexOf("\\"));
        if (lastSlash !== -1) {
            basename = rawName.substring(lastSlash + 1);
        }
        const safeBasename = basename.replace(/[^a-zA-Z0-9._ -]/g, "").trim();
        const stem = basename.toLowerCase().endsWith(".exe") ? basename.slice(0, -4) : basename;
        const cleanName = stem.toLowerCase().replace(/[^a-z0-9]/g, "");
        if (!cleanName || !safeBasename) return "";

        const cleanPid = String(pid === undefined || pid === null ? "" : pid).trim();
        const validPid = /^\d+$/.test(cleanPid) ? cleanPid : "";

        const sq = (s) => "'" + String(s).replace(/'/g, "'\\''") + "'";
        const cacheDir = userHome + "/.cache/nvidia_status_applet_icons";
        const iconPath = cacheDir + "/" + cleanName + ".png";

        let findExe = "exePath=\"\"; ";
        if (validPid) {
            // 1. Check /proc/<pid>/maps (exact host path mapped by Wine/Bottles/Proton/Lutris)
            findExe += "if [ -r /proc/" + validPid + "/maps ]; then " +
                "exePath=$(grep -iF -- " + sq(safeBasename) + " /proc/" + validPid + "/maps 2>/dev/null | awk '{$1=$2=$3=$4=$5=\"\"; sub(/^[ \\t]+/, \"\"); print}' | head -n 1); " +
                "fi; ";
            // 2. Check /proc/<pid>/cwd + basename
            findExe += "if [ ! -f \"$exePath\" ] && [ -L /proc/" + validPid + "/cwd ]; then " +
                "cwd=$(readlink -f /proc/" + validPid + "/cwd 2>/dev/null); " +
                "[ -f \"$cwd/\"" + sq(safeBasename) + " ] && exePath=\"$cwd/\"" + sq(safeBasename) + "; " +
                "fi; ";
            // 3. Check /proc/<pid>/cmdline (Unix path or Wine Z:\ path)
            findExe += "if [ ! -f \"$exePath\" ] && [ -r /proc/" + validPid + "/cmdline ]; then " +
                "rawArg=$(tr '\\0' '\\n' < /proc/" + validPid + "/cmdline 2>/dev/null | grep -iF -- " + sq(safeBasename) + " | head -n 1); " +
                "rawArg=$(printf '%s' \"$rawArg\" | sed 's/^[Zz]:\\\\/\\//; s/\\\\/\\//g'); " +
                "[ -f \"$rawArg\" ] && exePath=\"$rawArg\"; " +
                "fi; ";
        }
        // 4. Fallback to ps args (Proton waitforexitandrun / direct Unix or Z:\ path)
        findExe += "if [ ! -f \"$exePath\" ]; then " +
            "rawPs=$(ps -eo args= 2>/dev/null | grep -iF -- " + sq(safeBasename) + " | grep -v 'grep -iF' | head -n 1); " +
            "cand=$(printf '%s' \"$rawPs\" | awk -F'waitforexitandrun ' '{print $NF}' | sed 's/^[Zz]:\\\\/\\//; s/\\\\/\\//g; s/^[[:space:]]*//; s/[[:space:]]*$//'); " +
            "[ -f \"$cand\" ] && exePath=\"$cand\"; " +
            "fi; ";

        return "mkdir -p " + sq(cacheDir) + " && [ ! -f " + sq(iconPath) + " ] && " +
            "command -v wrestool >/dev/null 2>&1 && command -v icotool >/dev/null 2>&1 && { " +
            findExe +
            "[ -f \"$exePath\" ] && tmpDir=$(mktemp -d) && { " +
            "wrestool -x -t14 \"$exePath\" > \"$tmpDir/icon.ico\" 2>/dev/null && " +
            "icotool -x -o \"$tmpDir\" \"$tmpDir/icon.ico\" 2>/dev/null && " +
            "highestPng=$(ls -S \"$tmpDir\"/*.png 2>/dev/null | head -n 1) && " +
            "[ -f \"$highestPng\" ] && cp \"$highestPng\" " + sq(iconPath) + " 2>/dev/null; " +
            "rm -rf \"$tmpDir\"; }; }";
    }

    function extractExeIcon(procName, pid) {
        if (!procName || !root.showProcessIcons || !root.userHome) return;
        const rawName = (procName || "").trim();
        if (!rawName.toLowerCase().endsWith(".exe")) return;

        let basename = rawName;
        const lastSlash = Math.max(rawName.lastIndexOf("/"), rawName.lastIndexOf("\\"));
        if (lastSlash !== -1) {
            basename = rawName.substring(lastSlash + 1);
        }
        const stem = basename.toLowerCase().endsWith(".exe") ? basename.slice(0, -4) : basename;
        const cleanName = stem.toLowerCase().replace(/[^a-z0-9]/g, "");
        if (!cleanName || root.attemptedExeIcons[cleanName]) return;

        const cmd = root.buildExeIconExtractCmd(procName, root.userHome, pid);
        if (!cmd) return;

        root.attemptedExeIcons[cleanName] = true;
        exeIconExtractorSource.disconnectSource(cmd);
        exeIconExtractorSource.connectSource(cmd);
    }

    function resolveProcessFallbackIcon(procName) {
        if (!procName) return "application-x-executable";
        const rawName = (procName || "").toLowerCase().trim();
        let basename = rawName;
        const lastSlash = Math.max(rawName.lastIndexOf("/"), rawName.lastIndexOf("\\"));
        if (lastSlash !== -1) {
            basename = rawName.substring(lastSlash + 1);
        }
        if (basename.endsWith(".exe")) {
            basename = basename.substring(0, basename.length - 4);
        }
        if (basename.endsWith(".bin")) {
            basename = basename.substring(0, basename.length - 4);
        }
        if (basename.endsWith("-bin")) {
            basename = basename.substring(0, basename.length - 4);
        }

        const clean = basename.replace(/[^a-z0-9]/g, "");
        if (root.steamAppMap && root.steamAppMap[clean]) {
            const appId = root.steamAppMap[clean];
            return "steam_icon_" + appId;
        }

        const fallbackMap = {
            "vlc": "vlc",
            "firefox": "firefox",
            "chrome": "google-chrome",
            "google-chrome": "google-chrome",
            "chromium": "chromium",
            "brave": "brave-browser",
            "obs": "obs",
            "obs64": "obs",
            "code": "vscode",
            "vscodium": "vscodium",
            "discord": "discord",
            "spotify": "spotify",
            "gimp": "gimp",
            "inkscape": "inkscape",
            "blender": "blender"
        };

        if (fallbackMap[basename]) {
            return fallbackMap[basename];
        }

        if (rawName.endsWith(".exe") || basename === "gamescope" || basename.startsWith("proton")) {
            return "steam";
        }
        if (basename.startsWith("wine")) {
            return "wine";
        }
        return "application-x-executable";
    }

    function buildKillCmd(pid, force) {
        const cleanPid = String(pid || "").trim();
        if (!/^\d+$/.test(cleanPid)) return "";
        return force ? ("kill -9 " + cleanPid) : ("kill " + cleanPid);
    }

    function killProcess(pid, force) {
        const cmd = root.buildKillCmd(pid, force);
        if (!cmd) return;
        processActionSource.disconnectSource(cmd);
        processActionSource.connectSource(cmd);
    }

    function closeAllUserProcesses() {
        const pids = [];
        for (let i = 0; i < root.gpuProcesses.length; i++) {
            const p = root.gpuProcesses[i];
            if (root.isUserProcess(p) && /^\d+$/.test(String(p.pid || ""))) {
                pids.push(String(p.pid));
            }
        }
        if (pids.length === 0) return;
        const cmd = "kill " + pids.join(" ");
        processActionSource.disconnectSource(cmd);
        processActionSource.connectSource(cmd);
    }

    function formatProcessType(typeStr) {
        const t = String(typeStr || "").trim().toUpperCase();
        if (t === "G") return i18n("Graphics");
        if (t === "C") return i18n("Compute");
        if (t === "C+G" || t === "G+C") return i18n("Graphics + Compute");
        return typeStr || "";
    }

    function findTaskIndex(pid, procName) {
        const count = tasksModel ? tasksModel.count : 0;
        if (count <= 0) return null;
        const cleanPid = String(pid === undefined || pid === null ? "" : pid).trim();
        if (cleanPid) {
            for (let i = 0; i < count; i++) {
                const idx = tasksModel.index(i, 0);
                if (String(tasksModel.data(idx, TaskManager.AbstractTasksModel.AppPid) || "") === cleanPid) {
                    return idx;
                }
            }
        }
        if (!procName) return null;
        let base = String(procName).toLowerCase().trim();
        const lastSlash = Math.max(base.lastIndexOf("/"), base.lastIndexOf("\\"));
        if (lastSlash !== -1) base = base.substring(lastSlash + 1);
        base = base.replace(/\.(exe|bin)$/, "").replace(/-bin$/, "");
        const cleanTarget = base.replace(/[^a-z0-9]/g, "");
        if (cleanTarget.length < 4) return null;
        for (let i = 0; i < count; i++) {
            const idx = tasksModel.index(i, 0);
            const candidates = [
                tasksModel.data(idx, TaskManager.AbstractTasksModel.AppId),
                tasksModel.data(idx, TaskManager.AbstractTasksModel.AppName),
                tasksModel.data(idx, Qt.DisplayRole)
            ];
            for (let j = 0; j < candidates.length; j++) {
                const c = String(candidates[j] || "").toLowerCase().replace(/[^a-z0-9]/g, "");
                if (c && (c === cleanTarget || (c.length >= 4 && (c.indexOf(cleanTarget) !== -1 || cleanTarget.indexOf(c) !== -1)))) {
                    return idx;
                }
            }
        }
        return null;
    }

    function activateProcessWindow(pid, procName) {
        const idx = root.findTaskIndex(pid, procName);
        if (idx && tasksModel && typeof tasksModel.requestActivate === "function") {
            tasksModel.requestActivate(idx);
            return true;
        }
        return false;
    }

    function shellQuoteSingle(str) {
        return "'" + String(str || "").replace(/'/g, "'\\''") + "'";
    }

    function sendDesktopNotification(title, body, iconName) {
        const cmd = "command -v notify-send >/dev/null 2>&1 && notify-send -a " +
            root.shellQuoteSingle(i18n("NVIDIA GPU Status")) +
            " -i " + root.shellQuoteSingle(iconName || "dialog-warning") +
            " " + root.shellQuoteSingle(title) +
            " " + root.shellQuoteSingle(body);
        notificationSource.disconnectSource(cmd);
        notificationSource.connectSource(cmd);
    }

    function parseVramInMb(memStr) {
        if (!memStr) return 0;
        const str = memStr.toString().trim();
        const val = parseFloat(str);
        if (isNaN(val)) return 0;
        if (str.indexOf("GiB") !== -1 || str.indexOf("GB") !== -1) {
            return val * 1024;
        }
        return val;
    }

    function sortProcesses(procList, field, descending) {
        if (!procList || !procList.length) return [];
        const listCopy = procList.slice();
        listCopy.sort((a, b) => {
            let valA, valB;
            if (field === "name") {
                valA = (a.name || "").toLowerCase();
                valB = (b.name || "").toLowerCase();
                if (valA < valB) return descending ? 1 : -1;
                if (valA > valB) return descending ? -1 : 1;
                return 0;
            } else if (field === "mem") {
                valA = parseVramInMb(a.mem);
                valB = parseVramInMb(b.mem);
            } else { // "sm" / GPU usage (default)
                valA = parseFloat(a.sm) || 0;
                valB = parseFloat(b.sm) || 0;
            }
            if (valA === valB) {
                return (a.name || "").localeCompare(b.name || "");
            }
            return descending ? (valB - valA) : (valA - valB);
        });
        return listCopy;
    }

    property color statusColor: {
        const cfg = plasmoid.configuration;
        if (root.isGpuOnline) return cfg.activeColor || "#76b900";
        if (status === "suspended") return cfg.suspendedColor || "#888888";
        if (status === "resuming" || status === "suspending") return cfg.resumingColor || "#3daee9";
        return cfg.unknownColor || "#ffaa00";
    }

    // --- Tooltip ---
    toolTipMainText: (root.showGpuModel && root.gpuModelName) ? (root.gpuModelName + " (" + root.shortPciAddress + ")") : i18n("NVIDIA GPU Status (%1)", root.shortPciAddress)
    toolTipSubText: {
        let base = i18n("Current State: %1", statusText);
        if (!root.isGpuOnline) return base;
        const parts = [];
        if (root.gpuTemp > 0) parts.push(root.gpuTemp + "°C");
        if (root.gpuPowerDraw !== null) {
            parts.push(root.gpuPowerLimit !== null ? (root.gpuPowerDraw + " / " + root.gpuPowerLimit + " W") : (root.gpuPowerDraw + " W"));
        }
        if (root.gpuUtil !== null) parts.push(root.gpuUtil + "%");
        if (root.gpuPstate) parts.push(root.gpuPstate);
        if (root.vramTotalMb > 0) parts.push(root.formatVramMb(root.vramUsedMb) + " / " + root.formatVramMb(root.vramTotalMb));
        if (root.gpuProcesses.length > 0) parts.push(i18np("%1 app", "%1 apps", root.gpuProcesses.length));
        return parts.length > 0 ? (base + "\n" + parts.join(" • ")) : base;
    }

    // --- Desktop / Panel Representation Helper ---
    readonly property bool isOnDesktop: Plasmoid.location === PlasmaCore.Types.Floating || Plasmoid.location === PlasmaCore.Types.Desktop || Plasmoid.formFactor === PlasmaCore.Types.Planar
    readonly property bool isViewActive: root.expanded || isOnDesktop
    readonly property bool containmentDrawsHeading: Boolean(Plasmoid.containmentDisplayHints & PlasmaCore.Types.ContainmentDrawsPlasmoidHeading)

    function refreshNow() {
        const addr = root.configuredPciAddress;
        if (root.isValidPciAddress(addr)) {
            gpuStatusSource.disconnectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
            gpuStatusSource.connectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
        }
        root.isBackingOff = false;
        root.idleCooldownTicks = 0;
        root.baselineFuserPids = [];
        root.queryProcessesNow(true, true);
    }

    Plasmoid.contextualActions: [
        PlasmaCore.Action {
            text: i18n("Refresh Now")
            icon.name: "view-refresh-symbolic"
            onTriggered: root.refreshNow()
        },
        PlasmaCore.Action {
            visible: root.allowProcessTermination && root.isGpuOnline && root.activeUserProcessCount > 0
            text: i18n("Close All GPU Apps")
            icon.name: "edit-clear-all-symbolic"
            onTriggered: root.confirmCloseAll = !root.confirmCloseAll
        }
    ]

    // --- Representations ---
    preferredRepresentation: isOnDesktop ? fullRepresentation : null

    compactRepresentation: Item {
        id: compactRoot

        readonly property bool isVertical: Plasmoid.formFactor === PlasmaCore.Types.Vertical

        Layout.preferredWidth: isVertical ? -1 : layout.implicitWidth
        Layout.preferredHeight: isVertical ? layout.implicitHeight : -1

        HoverHandler {
            onHoveredChanged: {
                if (hovered && !root.isViewActive && root.isGpuOnline && root.hasNvidiaSmi && !root.isBackingOff) {
                    root.queryProcessesNow(false, false);
                }
            }
        }

        MouseArea {
            anchors.fill: parent
            property bool wasExpanded: false

            onPressed: (mouse) => {
                wasExpanded = root.expanded;
            }

            onClicked: (mouse) => {
                root.expanded = !wasExpanded;
            }
        }

        RowLayout {
            id: layout
            anchors.fill: parent
            spacing: Kirigami.Units.smallSpacing

            Item {
                Layout.alignment: Qt.AlignCenter
                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                implicitHeight: Kirigami.Units.iconSizes.smallMedium

                Kirigami.Icon {
                    anchors.fill: parent
                    source: root.isGpuOnline
                        ? Qt.resolvedUrl("../assets/nvidia-active.svg")
                        : Qt.resolvedUrl("../assets/nvidia-suspended.svg")

                    isMask: true
                    color: root.statusColor
                }

                Rectangle {
                    visible: root.compactBadgeMode === "count" && root.isGpuOnline && root.activeUserProcessCount > 0
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    width: Math.max(height, countBadgeLabel.implicitWidth + 4)
                    height: Kirigami.Units.gridUnit * 0.7
                    radius: height / 2
                    color: Kirigami.Theme.highlightColor

                    PlasmaComponents3.Label {
                        id: countBadgeLabel
                        anchors.centerIn: parent
                        text: root.activeUserProcessCount
                        color: Kirigami.Theme.highlightedTextColor
                        font.pixelSize: Math.max(8, parent.height * 0.72)
                        font.bold: true
                    }
                }
            }

            PlasmaComponents3.Label {
                visible: root.compactBadgeMode === "telemetry" && root.isGpuOnline && (root.gpuTemp > 0 || root.gpuPowerDraw !== null)
                text: {
                    const parts = [];
                    if (root.gpuTemp > 0) parts.push(root.gpuTemp + "°C");
                    if (root.gpuPowerDraw !== null) parts.push(Math.round(root.gpuPowerDraw) + "W");
                    return parts.join(" · ");
                }
                color: Kirigami.Theme.textColor
                font.pointSize: Kirigami.Theme.smallFont.pointSize
                font.bold: true
                Layout.alignment: Qt.AlignVCenter
            }

            PlasmaComponents3.Label {
                visible: (plasmoid.configuration && plasmoid.configuration.showTextInCompact) || false
                text: root.statusText
                color: root.statusColor
                font.bold: true
                Layout.alignment: Qt.AlignVCenter
            }
        }
    }

    fullRepresentation: PlasmaExtras.Representation {
        id: fullRep
        Layout.minimumWidth: Kirigami.Units.gridUnit * 18
        Layout.minimumHeight: Kirigami.Units.gridUnit * 16
        implicitWidth: Kirigami.Units.gridUnit * 22
        implicitHeight: Kirigami.Units.gridUnit * 20

        header: PlasmaExtras.PlasmoidHeading {
            visible: !root.containmentDrawsHeading
            height: visible ? implicitHeight : 0
            contentHeight: visible ? headerLayout.implicitHeight : 0
            RowLayout {
                id: headerLayout
                anchors.fill: parent
                visible: !root.containmentDrawsHeading
                PlasmaExtras.Heading {
                    Layout.fillWidth: true
                    text: i18n("NVIDIA Status")
                    level: 2
                }
                PlasmaComponents3.ToolButton {
                    visible: root.allowProcessTermination && root.isGpuOnline && root.activeUserProcessCount > 0
                    icon.name: "edit-clear-all-symbolic"
                    display: PlasmaComponents3.ToolButton.IconOnly
                    PlasmaComponents3.ToolTip.text: i18n("Close All GPU Apps")
                    onClicked: root.confirmCloseAll = !root.confirmCloseAll
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "view-refresh-symbolic"
                    display: PlasmaComponents3.ToolButton.IconOnly
                    PlasmaComponents3.ToolTip.text: i18n("Refresh Now")
                    onClicked: root.refreshNow()
                }
                PlasmaComponents3.ToolButton {
                    icon.name: "configure-symbolic"
                    display: PlasmaComponents3.ToolButton.IconOnly
                    PlasmaComponents3.ToolTip.text: i18n("Settings")
                    onClicked: Plasmoid.internalAction("configure").trigger()
                }
                PlasmaComponents3.ToolButton {
                    visible: !root.isOnDesktop || Qt.application.name === "plasmawindowed"
                    icon.name: "window-pin-symbolic"
                    display: PlasmaComponents3.ToolButton.IconOnly
                    checkable: true
                    checked: Plasmoid.configuration.pinned
                    PlasmaComponents3.ToolTip.text: checked ? i18n("Unpin") : i18n("Pin Open")
                    onToggled: Plasmoid.configuration.pinned = checked
                }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: Kirigami.Units.largeSpacing
            spacing: Kirigami.Units.largeSpacing

            // Dynamic Status Card & Telemetry
            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.largeSpacing

                Kirigami.Icon {
                    implicitWidth: Kirigami.Units.iconSizes.huge
                    implicitHeight: Kirigami.Units.iconSizes.huge
                    source: root.isGpuOnline
                        ? Qt.resolvedUrl("../assets/nvidia-active.svg")
                        : Qt.resolvedUrl("../assets/nvidia-suspended.svg")
                    isMask: true
                    color: root.statusColor
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing / 2

                    RowLayout {
                        spacing: Kirigami.Units.largeSpacing
                        PlasmaComponents3.Label {
                            text: root.statusText
                            color: root.statusColor
                            font.bold: true
                            font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.2
                        }

                        // Telemetry Badges (Temp, Power, Util, P-State, Fan, Clock)
                        Flow {
                            Layout.fillWidth: true
                            visible: root.isGpuOnline && (root.gpuTemp > 0 || root.gpuPowerDraw !== null || root.gpuUtil !== null)
                            spacing: Kirigami.Units.smallSpacing

                            Rectangle {
                                visible: root.gpuTemp > 0
                                implicitWidth: tempRow.implicitWidth + Kirigami.Units.smallSpacing * 2
                                implicitHeight: tempRow.implicitHeight + Kirigami.Units.smallSpacing / 2
                                radius: 4
                                color: {
                                    if (root.gpuTemp >= root.tempCriticalThreshold) {
                                        return Qt.rgba(Kirigami.Theme.negativeTextColor.r, Kirigami.Theme.negativeTextColor.g, Kirigami.Theme.negativeTextColor.b, 0.22);
                                    }
                                    if (root.gpuTemp >= root.tempWarningThreshold) {
                                        return Qt.rgba(Kirigami.Theme.neutralTextColor.r, Kirigami.Theme.neutralTextColor.g, Kirigami.Theme.neutralTextColor.b, 0.22);
                                    }
                                    return Qt.rgba(Kirigami.Theme.highlightColor.r, Kirigami.Theme.highlightColor.g, Kirigami.Theme.highlightColor.b, 0.15);
                                }

                                RowLayout {
                                    id: tempRow
                                    anchors.centerIn: parent
                                    spacing: 3

                                    Kirigami.Icon {
                                        implicitWidth: Kirigami.Units.iconSizes.small * 0.85
                                        implicitHeight: Kirigami.Units.iconSizes.small * 0.85
                                        source: Qt.resolvedUrl("../assets/thermometer.svg")
                                        isMask: true
                                        color: {
                                            if (root.gpuTemp >= root.tempCriticalThreshold) return Kirigami.Theme.negativeTextColor;
                                            if (root.gpuTemp >= root.tempWarningThreshold) return Kirigami.Theme.neutralTextColor;
                                            return Kirigami.Theme.textColor;
                                        }
                                    }

                                    PlasmaComponents3.Label {
                                        text: root.gpuTemp + "°C"
                                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                                        font.bold: true
                                        color: {
                                            if (root.gpuTemp >= root.tempCriticalThreshold) return Kirigami.Theme.negativeTextColor;
                                            if (root.gpuTemp >= root.tempWarningThreshold) return Kirigami.Theme.neutralTextColor;
                                            return Kirigami.Theme.textColor;
                                        }
                                    }
                                }
                            }

                            RowLayout {
                                visible: root.gpuPowerDraw !== null
                                spacing: 2

                                Kirigami.Icon {
                                    implicitWidth: Kirigami.Units.iconSizes.small * 0.85
                                    implicitHeight: Kirigami.Units.iconSizes.small * 0.85
                                    source: Qt.resolvedUrl("../assets/bolt.svg")
                                    isMask: true
                                    color: Kirigami.Theme.textColor
                                    opacity: 0.85
                                }

                                PlasmaComponents3.Label {
                                    text: root.gpuPowerLimit !== null
                                        ? (root.gpuPowerDraw + " / " + root.gpuPowerLimit + " W")
                                        : (root.gpuPowerDraw + " W")
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    font.bold: true
                                    opacity: 0.85
                                }
                            }

                            PlasmaComponents3.Label {
                                text: root.gpuUtil + "%"
                                visible: root.gpuUtil !== null
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                                font.bold: true
                                opacity: 0.75
                            }

                            PlasmaComponents3.Label {
                                text: root.gpuPstate
                                visible: root.gpuPstate !== ""
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                                opacity: 0.65
                            }

                            PlasmaComponents3.Label {
                                text: root.gpuFanSpeed + "%"
                                visible: root.gpuFanSpeed !== null
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                                opacity: 0.65
                            }

                            PlasmaComponents3.Label {
                                text: root.gpuClockMhz + " MHz"
                                visible: root.gpuClockMhz !== null
                                font.pointSize: Kirigami.Theme.smallFont.pointSize
                                opacity: 0.65
                            }
                        }
                    }

                    RowLayout {
                        spacing: Kirigami.Units.smallSpacing
                        PlasmaComponents3.Label {
                            opacity: 0.8
                            font.bold: true
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                            text: root.cardDisplayName
                            Layout.maximumWidth: root.width - Kirigami.Units.gridUnit * 10
                            elide: Text.ElideRight
                        }
                        PlasmaComponents3.Label {
                            opacity: 0.5
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                            text: "• " + i18n("Updates every %1s", plasmoid.configuration.updateInterval)
                        }
                    }
                }
            }

            // Total VRAM Usage Bar (Active State)
            ColumnLayout {
                Layout.fillWidth: true
                visible: root.isGpuOnline && root.vramTotalMb > 0
                spacing: Kirigami.Units.smallSpacing / 2

                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents3.Label {
                        text: i18n("VRAM Allocation")
                        font.bold: true
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                        opacity: 0.8
                    }
                    Item { Layout.fillWidth: true }
                    PlasmaComponents3.Label {
                        text: root.formatVramMb(root.vramUsedMb) + " / " + root.formatVramMb(root.vramTotalMb) + " (" + root.vramPercent.toFixed(1) + "%)"
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                        font.bold: true
                    }
                }

                PlasmaComponents3.ProgressBar {
                    Layout.fillWidth: true
                    from: 0
                    to: 100
                    value: root.vramPercent
                }
            }

            // Rolling GPU Utilization Mini-Chart
            ColumnLayout {
                Layout.fillWidth: true
                visible: root.showTelemetryChart && root.isGpuOnline && root.telemetryHistory.length >= 2
                spacing: 2

                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents3.Label {
                        text: i18n("GPU Utilization History")
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                        opacity: 0.7
                    }
                    Item { Layout.fillWidth: true }
                    PlasmaComponents3.Label {
                        text: root.gpuUtil !== null ? (root.gpuUtil + "%") : ""
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                        font.bold: true
                        opacity: 0.8
                    }
                }

                Charts.LineChart {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Kirigami.Units.gridUnit * 2.5
                    smooth: true
                    lineWidth: 2
                    fillOpacity: 0.2
                    yRange {
                        from: 0
                        to: 100
                        automatic: false
                    }
                    valueSources: Charts.ArraySource {
                        array: root.telemetryHistory
                    }
                    colorSource: Charts.SingleValueSource {
                        value: root.statusColor
                    }
                }
            }

            // Inline Confirmation for "Close All GPU Apps"
            Kirigami.InlineMessage {
                Layout.fillWidth: true
                visible: root.confirmCloseAll && root.activeUserProcessCount > 0
                type: Kirigami.MessageType.Warning
                text: i18np("Terminate %1 active GPU application (SIGTERM)?", "Terminate %1 active GPU applications (SIGTERM)?", root.activeUserProcessCount)
                actions: [
                    Kirigami.Action {
                        text: i18n("Terminate All")
                        icon.name: "process-stop-symbolic"
                        onTriggered: {
                            root.confirmCloseAll = false;
                            root.closeAllUserProcesses();
                        }
                    },
                    Kirigami.Action {
                        text: i18n("Cancel")
                        onTriggered: root.confirmCloseAll = false
                    }
                ]
            }

            Kirigami.Separator { Layout.fillWidth: true }

            // Process List Section
            ListView {
                id: processList
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                headerPositioning: ListView.OverlayHeader
                header: Item {
                    id: headerItem
                    width: processList.width
                    height: Kirigami.Units.gridUnit * 1.5
                    visible: root.visibleGpuProcesses.length > 0
                    
                    readonly property int colWidth: Kirigami.Units.gridUnit * 4.5
                    readonly property int actionWidth: Kirigami.Units.iconSizes.medium
                    readonly property int margin: Kirigami.Units.largeSpacing

                    function getSortIndicator(field) {
                        if (root.sortField !== field) return "";
                        return root.sortDescending ? " ▼" : " ▲";
                    }

                    // Memory Column Header
                    MouseArea {
                        id: headerMemArea
                        width: parent.colWidth
                        height: parent.height
                        anchors.right: parent.right
                        anchors.rightMargin: root.allowProcessTermination ? (parent.margin + parent.actionWidth + parent.margin) : parent.margin
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (plasmoid.configuration.sortField === "mem") {
                                plasmoid.configuration.sortDescending = !plasmoid.configuration.sortDescending;
                            } else {
                                plasmoid.configuration.sortField = "mem";
                                plasmoid.configuration.sortDescending = true;
                            }
                        }

                        PlasmaComponents3.Label { 
                            id: headerMem
                            text: i18n("Mem") + headerItem.getSortIndicator("mem")
                            font.bold: true
                            anchors.fill: parent
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignHCenter 
                            color: headerMemArea.containsMouse || root.sortField === "mem" ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
                        }
                    }

                    // GPU Column Header
                    MouseArea {
                        id: headerGpuArea
                        width: parent.colWidth
                        height: parent.height
                        anchors.right: headerMemArea.left
                        anchors.rightMargin: parent.margin
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (plasmoid.configuration.sortField === "sm") {
                                plasmoid.configuration.sortDescending = !plasmoid.configuration.sortDescending;
                            } else {
                                plasmoid.configuration.sortField = "sm";
                                plasmoid.configuration.sortDescending = true;
                            }
                        }

                        PlasmaComponents3.Label { 
                            id: headerGpu
                            text: i18n("GPU") + headerItem.getSortIndicator("sm")
                            font.bold: true
                            anchors.fill: parent
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignHCenter 
                            color: headerGpuArea.containsMouse || root.sortField === "sm" ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
                        }
                    }

                    // Process Name Column Header
                    MouseArea {
                        id: headerNameArea
                        height: parent.height
                        anchors.left: parent.left
                        anchors.leftMargin: parent.margin
                        anchors.right: headerGpuArea.left
                        anchors.rightMargin: parent.margin
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (plasmoid.configuration.sortField === "name") {
                                plasmoid.configuration.sortDescending = !plasmoid.configuration.sortDescending;
                            } else {
                                plasmoid.configuration.sortField = "name";
                                plasmoid.configuration.sortDescending = false;
                            }
                        }

                        PlasmaComponents3.Label { 
                            text: i18n("Process Name") + headerItem.getSortIndicator("name")
                            font.bold: true
                            anchors.fill: parent
                            verticalAlignment: Text.AlignVCenter
                            horizontalAlignment: Text.AlignLeft
                            elide: Text.ElideRight
                            color: headerNameArea.containsMouse || root.sortField === "name" ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
                        }
                    }
                }

                model: root.isGpuOnline ? root.visibleGpuProcesses : []
                visible: root.hasNvidiaSmi && root.isGpuOnline && root.visibleGpuProcesses.length > 0
                
                delegate: PlasmaComponents3.ItemDelegate {
                    id: delegateRoot
                    width: processList.width
                    height: Kirigami.Units.gridUnit * 2.5
                    
                    readonly property int colWidth: Kirigami.Units.gridUnit * 4.5
                    readonly property int margin: Kirigami.Units.largeSpacing
                    readonly property bool hasWindow: root.findTaskIndex(modelData.pid, modelData.name, root.taskModelRevision) !== null

                    PlasmaComponents3.ToolTip.visible: hovered && ((modelData.fullName && modelData.fullName !== modelData.name) || delegateRoot.hasWindow)
                    PlasmaComponents3.ToolTip.delay: 500
                    PlasmaComponents3.ToolTip.text: {
                        const cmd = modelData.fullName || modelData.name;
                        return delegateRoot.hasWindow ? (cmd + "\n" + i18n("Click to focus window")) : cmd;
                    }

                    onClicked: {
                        if (delegateRoot.hasWindow) {
                            root.activateProcessWindow(modelData.pid, modelData.name);
                        }
                    }

                    contentItem: Item {
                        Item {
                            id: killBtnContainer
                            anchors.right: parent.right
                            anchors.rightMargin: parent.parent.margin
                            anchors.verticalCenter: parent.verticalCenter
                            implicitWidth: Kirigami.Units.iconSizes.medium
                            implicitHeight: Kirigami.Units.iconSizes.medium
                            visible: root.allowProcessTermination

                            readonly property bool isUserProc: root.isUserProcess(modelData)

                            // For user processes: a real interactive ToolButton
                            PlasmaComponents3.ToolButton {
                                id: killBtn
                                anchors.fill: parent
                                icon.name: "process-stop-symbolic"
                                display: PlasmaComponents3.ToolButton.IconOnly
                                visible: killBtnContainer.isUserProc

                                PlasmaComponents3.ToolTip.text: i18n("Terminate or Force Kill %1 (PID: %2)", modelData.name, modelData.pid)

                                onClicked: processMenu.open()

                                PlasmaComponents3.Menu {
                                    id: processMenu

                                    PlasmaComponents3.MenuItem {
                                        text: i18n("Terminate (SIGTERM)")
                                        icon.name: "process-stop-symbolic"
                                        onTriggered: root.killProcess(modelData.pid, false)
                                    }

                                    PlasmaComponents3.MenuItem {
                                        text: i18n("Force Kill (SIGKILL)")
                                        icon.name: "edit-delete-symbolic"
                                        onTriggered: root.killProcess(modelData.pid, true)
                                    }
                                }
                            }

                            // For system processes: a static icon + hover area for tooltip
                            Item {
                                anchors.fill: parent
                                visible: !killBtnContainer.isUserProc

                                Kirigami.Icon {
                                    id: sysKillIcon
                                    anchors.centerIn: parent
                                    implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                    implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                    source: "process-stop-symbolic"
                                    isMask: true
                                    color: Kirigami.Theme.disabledTextColor
                                }

                                HoverHandler {
                                    id: sysKillHover
                                }

                                PlasmaComponents3.ToolTip {
                                    visible: sysKillHover.hovered
                                    text: i18n("System process (%1) cannot be terminated", modelData.name)
                                }
                            }
                        }

                        PlasmaComponents3.Label { 
                            id: dataMem
                            text: {
                                const m = (modelData.mem || "0").toString();
                                if (m.indexOf("B") !== -1 || m.indexOf("%") !== -1) return m;
                                return m + "%";
                            }
                            width: parent.parent.colWidth
                            anchors.right: root.allowProcessTermination ? killBtnContainer.left : parent.right
                            anchors.rightMargin: parent.parent.margin
                            anchors.verticalCenter: parent.verticalCenter
                            horizontalAlignment: Text.AlignHCenter 
                            color: root.parseVramInMb(modelData.mem) > 0 ? Kirigami.Theme.textColor : Kirigami.Theme.disabledTextColor 
                        }
                        PlasmaComponents3.Label { 
                            id: dataGpu
                            text: modelData.sm + "%"
                            width: parent.parent.colWidth
                            anchors.right: dataMem.left
                            anchors.rightMargin: parent.parent.margin
                            anchors.verticalCenter: parent.verticalCenter
                            horizontalAlignment: Text.AlignHCenter 
                            color: parseFloat(modelData.sm) > 0 ? Kirigami.Theme.textColor : Kirigami.Theme.disabledTextColor 
                        }
                        RowLayout {
                            spacing: Kirigami.Units.smallSpacing
                            anchors.left: parent.left
                            anchors.leftMargin: parent.parent.margin
                            anchors.right: dataGpu.left
                            anchors.rightMargin: parent.parent.margin
                            anchors.verticalCenter: parent.verticalCenter

                            Kirigami.Icon {
                                visible: root.showProcessIcons
                                implicitWidth: Kirigami.Units.iconSizes.smallMedium
                                implicitHeight: Kirigami.Units.iconSizes.smallMedium
                                source: root.resolveProcessIcon(modelData.name, modelData.pid, root.taskModelRevision)
                                fallback: root.resolveProcessFallbackIcon(modelData.name)
                                Layout.alignment: Qt.AlignVCenter
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 0
                                PlasmaComponents3.Label { 
                                    text: modelData.name
                                    font.bold: true
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight 
                                }
                                PlasmaComponents3.Label { 
                                    text: "PID: " + modelData.pid + " • " + root.formatProcessType(modelData.type)
                                    opacity: 0.6
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                            }
                        }
                    }
                }

                PlasmaComponents3.Label {
                    anchors.centerIn: parent
                    text: i18n("No apps currently using GPU")
                    opacity: 0.5
                    visible: root.isGpuOnline && root.visibleGpuProcesses.length === 0
                }
            }

            // Info Placeholders & "Why Won't the GPU Sleep?" Diagnostics
            PlasmaComponents3.ScrollView {
                id: infoScrollView
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: 0
                visible: !processList.visible
                clip: true
                PlasmaComponents3.ScrollBar.horizontal.policy: PlasmaComponents3.ScrollBar.AlwaysOff

                Flickable {
                    id: infoFlickable
                    contentWidth: width
                    contentHeight: infoColumn.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: infoColumn
                        width: infoFlickable.width
                        height: Math.max(implicitHeight, infoFlickable.height)
                        spacing: Kirigami.Units.smallSpacing

                        Kirigami.PlaceholderMessage {
                            Layout.fillWidth: true
                            Layout.fillHeight: root.sleepDiagnostics.length === 0
                            icon.name: !root.hasNvidiaSmi ? "error-symbolic" : (root.isGpuOnline ? "utilities-system-monitor-symbolic" : "system-suspend-symbolic")
                            text: !root.hasNvidiaSmi ? i18n("nvidia-smi Not Found") : (root.isGpuOnline ? i18n("GPU is Active") : i18n("GPU is Suspended"))
                            explanation: !root.hasNvidiaSmi
                                ? i18n("Check your NVIDIA driver installation.")
                                : (root.isGpuOnline
                                    ? (root.hiddenSystemProcessCount > 0
                                        ? i18np("Only %1 hidden system process is active.", "Only %1 hidden system processes are active.", root.hiddenSystemProcessCount)
                                        : (root.sleepDiagnostics.length > 0 ? i18n("Possible reasons keeping the GPU awake:") : i18n("No active processes detected.")))
                                    : i18n("Monitoring is paused to save power."))
                        }

                        Repeater {
                            model: (root.isGpuOnline && root.hasNvidiaSmi) ? root.sleepDiagnostics : []
                            delegate: RowLayout {
                                Layout.fillWidth: true
                                Layout.leftMargin: Kirigami.Units.largeSpacing
                                Layout.rightMargin: Kirigami.Units.largeSpacing
                                spacing: Kirigami.Units.smallSpacing

                                Kirigami.Icon {
                                    implicitWidth: Kirigami.Units.iconSizes.small
                                    implicitHeight: Kirigami.Units.iconSizes.small
                                    source: modelData.icon || "dialog-information-symbolic"
                                    isMask: true
                                    color: Kirigami.Theme.textColor
                                    opacity: 0.8
                                }

                                PlasmaComponents3.Label {
                                    Layout.fillWidth: true
                                    text: modelData.detail ? (modelData.title + " (" + modelData.detail + ")") : modelData.title
                                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                                    opacity: 0.85
                                    wrapMode: Text.WordWrap
                                }
                            }
                        }
                    }
                }
            }

            // Subtle Footer to toggle system processes (Show / Hide)
            RowLayout {
                Layout.fillWidth: true
                visible: root.isGpuOnline && root.systemProcessCount > 0
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents3.Label {
                    text: root.hideSystemProcesses
                        ? i18np("%1 system process hidden", "%1 system processes hidden", root.systemProcessCount)
                        : i18np("%1 system process shown", "%1 system process shown", root.systemProcessCount)
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                    opacity: 0.65
                }
                Item { Layout.fillWidth: true }
                PlasmaComponents3.ToolButton {
                    text: root.hideSystemProcesses ? i18n("Show") : i18n("Hide")
                    flat: true
                    onClicked: plasmoid.configuration.hideSystemProcesses = !root.hideSystemProcesses
                }
            }
        }
    }

    // --- KDE Native Task Manager Model (Live Window Icons) ---
    TaskManager.TasksModel {
        id: tasksModel
        groupMode: TaskManager.TasksModel.GroupDisabled
        filterByVirtualDesktop: false
        filterByActivity: false
        filterByScreen: false
        filterMinimized: false
        onCountChanged: root.taskModelRevision++
        onDataChanged: root.taskModelRevision++
        onModelReset: root.taskModelRevision++
    }

    // --- Data Source ---
    Plasma5Support.DataSource {
        id: processActionSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            if (root.isViewActive && root.isGpuOnline && root.hasNvidiaSmi) {
                root.isBackingOff = false;
                root.idleCooldownTicks = 0;
                root.baselineFuserPids = [];
                root.queryProcessesNow(true);
            }
        }
    }

    Plasma5Support.DataSource {
        id: gpuStatusSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            const wasOnline = root.isGpuOnline;
            const result = data["stdout"] ? data["stdout"].trim() : "";
            root.status = result;
            root.lastUpdate = new Date();

            if (result === "suspended") {
                root.statusText = i18n("Suspended (D3cold)");
                root.processHistory = {};
                root.rawGpuProcesses = []; // Clear processes when suspended
                root.vramUsedMb = 0;
                root.vramTotalMb = 0;
                root.gpuTemp = 0;
                root.gpuPowerDraw = null;
                root.gpuPowerLimit = null;
                root.gpuUtil = null;
                root.gpuPstate = "";
                root.gpuFanSpeed = null;
                root.gpuClockMhz = null;
                root.telemetryHistory = [];
                root.sleepDiagnostics = [];
                root.gpuWakeTimestamp = 0;
                root.batteryWakeNotified = false;
                root.overheatNotified = false;
                root.confirmCloseAll = false;
                root.isBackingOff = false;
                root.idleCooldownTicks = 0;
                root.baselineFuserPids = [];
                root.smiQueryInFlight = false;
                root.wakeRetriesRemaining = 0;
                wakeRetryTimer.stop();
                resumeStatusTimer.stop();
            } else if (result === "active") {
                root.statusText = i18n("Active (D0)");
                if (!wasOnline) {
                    root.gpuWakeTimestamp = Date.now();
                    root.batteryWakeNotified = false;
                    root.overheatNotified = false;
                    root.isBackingOff = false;
                    root.idleCooldownTicks = 0;
                    root.baselineFuserPids = [];
                    if (root.isViewActive) {
                        root.wakeRetriesRemaining = 1;
                        root.queryProcessesNow(true, true);
                    } else if (root.monitorActiveInBackground && root.hasNvidiaSmi) {
                        // fuser-first on wake while minimized to avoid stretching transient probes
                        wakeFuserCheckSource.disconnectSource(root.fuserCmd);
                        wakeFuserCheckSource.connectSource(root.fuserCmd);
                    }
                }
            } else if (result === "unsupported") {
                root.statusText = i18n("Active (Always On)");
                if (!wasOnline) {
                    root.gpuWakeTimestamp = Date.now();
                    root.batteryWakeNotified = false;
                    root.overheatNotified = false;
                    root.isBackingOff = false;
                    root.idleCooldownTicks = 0;
                    root.baselineFuserPids = [];
                    if (root.isViewActive) {
                        root.wakeRetriesRemaining = 1;
                        root.queryProcessesNow(true, true);
                    } else if (root.monitorActiveInBackground && root.hasNvidiaSmi) {
                        wakeFuserCheckSource.disconnectSource(root.fuserCmd);
                        wakeFuserCheckSource.connectSource(root.fuserCmd);
                    }
                }
            } else if (result === "resuming") {
                root.statusText = i18n("Resuming...");
                resumeStatusTimer.restart();
            } else if (result === "suspending") {
                root.statusText = i18n("Suspending...");
            } else {
                root.statusText = result || i18n("Unknown");
            }
            disconnectSource(sourceName);
        }
    }

    Plasma5Support.DataSource {
        id: gpuProcessesSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            const stdout = data["stdout"] || "";
            // Handle Discovery
            if (sourceName.indexOf("p in") !== -1 || sourceName.indexOf("which") !== -1) {
                const discoveredPath = stdout.trim();
                if (discoveredPath.length > 0) {
                    root.nvidiaSmiPath = discoveredPath;
                    root.queryProcessesNow(true);
                }
            } else {
                root.smiQueryInFlight = false;
                const partsOut = stdout.split("---TELEMETRY---");
                const mainOut = partsOut[0] || "";
                const telemetryOut = (partsOut[1] || "").trim();

                const tParsed = root.parseTelemetryCsv(telemetryOut);
                if (tParsed) {
                    root.vramUsedMb = tParsed.usedMb;
                    root.vramTotalMb = tParsed.totalMb;
                    root.gpuTemp = tParsed.tempC;
                    root.gpuPowerDraw = tParsed.powerW;
                    root.gpuPowerLimit = tParsed.powerLimitW;
                    root.gpuUtil = tParsed.utilPct;
                    root.gpuPstate = tParsed.pstate;
                    root.gpuFanSpeed = tParsed.fanSpeedPct;
                    root.gpuClockMhz = tParsed.gpuClockMhz;

                    if (tParsed.utilPct !== null) {
                        const hist = root.telemetryHistory.slice();
                        hist.push(tParsed.utilPct);
                        if (hist.length > 30) hist.shift();
                        root.telemetryHistory = hist;
                    }

                    if (root.notifyOnOverheat && root.gpuTemp >= root.tempCriticalThreshold && !root.overheatNotified) {
                        root.overheatNotified = true;
                        root.sendDesktopNotification(
                            i18n("NVIDIA GPU Overheat Warning"),
                            i18n("%1 reached %2°C (threshold: %3°C)", root.cardDisplayName, root.gpuTemp, root.tempCriticalThreshold),
                            "dialog-warning"
                        );
                    } else if (root.overheatNotified && root.gpuTemp > 0 && root.gpuTemp <= root.tempCriticalThreshold - 5) {
                        root.overheatNotified = false;
                    }
                }

                const procParts = mainOut.split("---PROCESSES---");
                const pmonOut = procParts[0] || "";
                const smiOut = procParts[1] || "";

                const parsedProcs = root.parseProcessData(pmonOut, smiOut, root.processHistory);
                const finalProcesses = parsedProcs.processes;

                let userProcCount = 0;
                for (let i = 0; i < finalProcesses.length; i++) {
                    if (root.isUserProcess(finalProcesses[i])) {
                        userProcCount++;
                        root.extractExeIcon(finalProcesses[i].name, finalProcesses[i].pid);
                    }
                }

                if (userProcCount === 0) {
                    if (root.isViewActive && root.isGpuOnline) {
                        const diagCmd = root.buildDiagnosticsCmd(root.configuredPciAddress);
                        diagnosticsSource.disconnectSource(diagCmd);
                        diagnosticsSource.connectSource(diagCmd);
                    }
                    if (root.wakeRetriesRemaining > 0 && root.isViewActive && root.isGpuOnline && root.hasNvidiaSmi) {
                        root.wakeRetriesRemaining--;
                        root.isBackingOff = false;
                        wakeRetryTimer.restart();
                    } else {
                        root.isBackingOff = true;
                        root.idleCooldownTicks = 0;
                        fuserBaselineSnapshotSource.disconnectSource(root.fuserCmd);
                        fuserBaselineSnapshotSource.connectSource(root.fuserCmd);
                    }
                } else {
                    root.wakeRetriesRemaining = 0;
                    root.isBackingOff = false;
                    root.idleCooldownTicks = 0;
                    root.baselineFuserPids = [];
                    root.sleepDiagnostics = [];
                }

                root.processHistory = parsedProcs.history;
                root.rawGpuProcesses = finalProcesses;
            }
            disconnectSource(sourceName);
        }
    }

    Plasma5Support.DataSource {
        id: exeIconExtractorSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            // Trigger process array reference refresh so Kirigami.Icon re-evaluates file:// image source
            root.rawGpuProcesses = root.rawGpuProcesses.slice();
        }
    }

    Plasma5Support.DataSource {
        id: steamAppsSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            const stdout = data["stdout"] || "";
            const lines = stdout.split("\n");
            const map = {};
            let currentAppId = "";
            let currentName = "";

            for (let i = 0; i < lines.length; i++) {
                const line = lines[i].trim();
                if (line.startsWith("HOME=")) {
                    root.userHome = line.substring(5).trim();
                } else if (line.startsWith('"appid"')) {
                    const parts = line.split('"');
                    if (parts.length >= 4) currentAppId = parts[3];
                } else if (line.startsWith('"name"')) {
                    const parts = line.split('"');
                    if (parts.length >= 4) currentName = parts[3];
                } else if (line.startsWith('"installdir"')) {
                    const parts = line.split('"');
                    if (parts.length >= 4) {
                        const installDir = parts[3];
                        if (currentAppId) {
                            const cName = currentName.toLowerCase().replace(/[^a-z0-9]/g, "");
                            const cDir = installDir.toLowerCase().replace(/[^a-z0-9]/g, "");
                            if (cName) map[cName] = currentAppId;
                            if (cDir) map[cDir] = currentAppId;
                        }
                    }
                }
            }
            root.steamAppMap = map;
            disconnectSource(sourceName);
        }
    }

    Plasma5Support.DataSource {
        id: gpuModelSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const parsed = root.parseGpuDetectOutput(data["stdout"] || "");
            root.gpuModelName = parsed.model || "";
            if (parsed.address) {
                root.detectedPciAddress = parsed.address;
                if (plasmoid.configuration && (!plasmoid.configuration.pciAddress || root.normalizePciAddress(plasmoid.configuration.pciAddress) === "0000:01:00.0") && parsed.address !== "0000:01:00.0") {
                    plasmoid.configuration.pciAddress = parsed.address;
                }
            }
        }
    }

    Component.onCompleted: {
        // Resolve valid NVIDIA PCI address and fetch GPU model passively from sysfs/proc (zero wake)
        root.refreshGpuIdentity();
        // Search in common system paths, user path, and then system-wide which
        gpuProcessesSource.connectSource("for p in /usr/bin/nvidia-smi /usr/local/bin/nvidia-smi ~/.local/bin/nvidia-smi; do [ -x \"$p\" ] && echo \"$p\" && exit 0; done; which nvidia-smi");
        steamAppsSource.connectSource("echo \"HOME=$HOME\"; grep -hE '\"appid\"|\"name\"|\"installdir\"' ~/.local/share/Steam/steamapps/appmanifest_*.acf ~/.steam/root/steamapps/appmanifest_*.acf ~/.steam/steam/steamapps/appmanifest_*.acf 2>/dev/null");
    }

    Plasma5Support.DataSource {
        id: fuserBaselineSnapshotSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const stdout = (data["stdout"] || "").trim();
            root.baselineFuserPids = stdout ? stdout.split(/\s+/).filter(Boolean) : [];
        }
    }

    Plasma5Support.DataSource {
        id: fuserSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const stdout = (data["stdout"] || "").trim();
            const currentPids = stdout ? stdout.split(/\s+/).filter(Boolean) : [];

            let hasNewPid = false;
            for (let i = 0; i < currentPids.length; i++) {
                if (root.baselineFuserPids.indexOf(currentPids[i]) === -1) {
                    hasNewPid = true;
                    break;
                }
            }

            if (hasNewPid) {
                // A new process opened the dGPU! Immediately exit backoff and trigger nvidia-smi
                root.isBackingOff = false;
                root.idleCooldownTicks = 0;
                root.baselineFuserPids = [];
                root.queryProcessesNow(false, root.isViewActive);
            } else if (root.isViewActive) {
                root.idleCooldownTicks++;
                if (root.idleCooldownTicks >= root.maxCooldownTicks) {
                    // Grace window completed in active view: GPU is still active (e.g. external display / desktop GPU)
                    // Resume regular nvidia-smi polling!
                    root.isBackingOff = false;
                    root.idleCooldownTicks = 0;
                    root.baselineFuserPids = [];
                    root.queryProcessesNow(false, true);
                }
            }
        }
    }

    Plasma5Support.DataSource {
        id: wakeFuserCheckSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const stdout = (data["stdout"] || "").trim();
            const pids = stdout ? stdout.split(/\s+/).filter(Boolean) : [];
            if (pids.length > 0 && root.isGpuOnline && root.hasNvidiaSmi) {
                root.isBackingOff = false;
                root.queryProcessesNow(false, false);
            } else {
                // Transient wake with no open /dev/nvidia* handles: stay backed off so D3cold isn't delayed
                root.isBackingOff = true;
                root.baselineFuserPids = [];
            }
        }
    }

    Plasma5Support.DataSource {
        id: diagnosticsSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            root.sleepDiagnostics = root.parseDiagnosticsOutput(data["stdout"] || "");
        }
    }

    Plasma5Support.DataSource {
        id: batteryStatusSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const out = (data["stdout"] || "").trim();
            // If any AC/mains supply reports "1", we are on AC power; otherwise on battery
            if (out.length > 0) {
                const lines = out.split(/\s+/);
                root.onBattery = (lines.indexOf("1") === -1);
            }
        }
    }

    Plasma5Support.DataSource {
        id: notificationSource
        engine: "executable"
        connectedSources: []
        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
        }
    }

    // Refresh processes when expanded
    onExpandedChanged: (expanded) => {
        if (!expanded) {
            root.confirmCloseAll = false;
            return;
        }
        if (expanded && root.isGpuOnline && root.hasNvidiaSmi) {
            root.isBackingOff = false;
            root.idleCooldownTicks = 0;
            root.baselineFuserPids = [];
            root.queryProcessesNow(true, true);
        }
    }

    // Fast follow-up timers for GPU wake transitions (avoids waiting a full updateInterval)
    Timer {
        id: resumeStatusTimer
        interval: 250
        repeat: false
        onTriggered: {
            const addr = root.configuredPciAddress;
            if (!root.isValidPciAddress(addr)) return;
            gpuStatusSource.disconnectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
            gpuStatusSource.connectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
        }
    }

    Timer {
        id: wakeRetryTimer
        interval: 500
        repeat: false
        onTriggered: {
            root.queryProcessesNow(true);
        }
    }

    // Safe Timer: Polls every X seconds
    Timer {
        interval: (plasmoid.configuration.updateInterval || 3) * 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            const addr = root.configuredPciAddress;
            if (!root.isValidPciAddress(addr)) return;
            gpuStatusSource.disconnectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
            gpuStatusSource.connectSource("cat /sys/bus/pci/devices/" + addr + "/power/runtime_status");
            
            // Only query processes if view is active (expanded popup or desktop widget) AND gpu is online AND tool was found
            if (root.isViewActive && root.isGpuOnline && root.hasNvidiaSmi) {
                if (root.isBackingOff) {
                    // Passively monitor fuser without waking or resetting autosuspend timer
                    fuserSource.disconnectSource(root.fuserCmd);
                    fuserSource.connectSource(root.fuserCmd);
                } else {
                    root.queryProcessesNow(false, true);
                }
            } else if (!root.isViewActive && root.monitorActiveInBackground && root.isGpuOnline && root.hasNvidiaSmi) {
                if (root.isBackingOff) {
                    fuserSource.disconnectSource(root.fuserCmd);
                    fuserSource.connectSource(root.fuserCmd);
                } else {
                    const bgIntervalMs = Math.max(10000, (plasmoid.configuration.updateInterval || 3) * 1000);
                    if (Date.now() - root.lastBgSmiQueryMs >= bgIntervalMs) {
                        root.queryProcessesNow(false, false);
                    }
                }
            }

            // Passive battery check & unexpected wake alert
            if (root.notifyOnBatteryWake && root.isGpuOnline) {
                const batCmd = "cat /sys/class/power_supply/AC*/online /sys/class/power_supply/ADP*/online 2>/dev/null";
                batteryStatusSource.disconnectSource(batCmd);
                batteryStatusSource.connectSource(batCmd);

                if (!root.batteryWakeNotified && root.onBattery && root.gpuWakeTimestamp > 0 &&
                    (Date.now() - root.gpuWakeTimestamp >= root.batteryWakeDelaySec * 1000)) {
                    root.batteryWakeNotified = true;
                    let procSummary = i18n("No active user apps detected");
                    for (let i = 0; i < root.gpuProcesses.length; i++) {
                        if (root.isUserProcess(root.gpuProcesses[i])) {
                            procSummary = i18n("Triggered by %1", root.gpuProcesses[i].name);
                            break;
                        }
                    }
                    root.sendDesktopNotification(
                        i18n("NVIDIA GPU Awake on Battery"),
                        root.cardDisplayName + " — " + procSummary,
                        "battery-caution-symbolic"
                    );
                }
            }
        }
    }
}
