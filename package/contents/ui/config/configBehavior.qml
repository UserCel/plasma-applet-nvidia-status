import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami

ScrollView {
    id: scrollRoot
    contentWidth: availableWidth
    implicitWidth: Math.max(Kirigami.Units.gridUnit * 34, page.implicitWidth + Kirigami.Units.largeSpacing * 2)
    implicitHeight: Math.min(Kirigami.Units.gridUnit * 46, page.implicitHeight + Kirigami.Units.largeSpacing * 4)

    property alias cfg_allowProcessTermination: page.cfg_allowProcessTermination
    property alias cfg_showProcessIcons: page.cfg_showProcessIcons
    property alias cfg_sortField: page.cfg_sortField
    property alias cfg_sortDescending: page.cfg_sortDescending
    property alias cfg_hideSystemProcesses: page.cfg_hideSystemProcesses
    property alias cfg_tempWarningThreshold: page.cfg_tempWarningThreshold
    property alias cfg_tempCriticalThreshold: page.cfg_tempCriticalThreshold
    property alias cfg_notifyOnOverheat: page.cfg_notifyOnOverheat
    property alias cfg_notifyOnBatteryWake: page.cfg_notifyOnBatteryWake
    property alias cfg_batteryWakeDelaySec: page.cfg_batteryWakeDelaySec

    Kirigami.FormLayout {
        id: page
        width: scrollRoot.availableWidth

        property alias cfg_allowProcessTermination: allowProcessTerminationCheckBox.checked
        property alias cfg_showProcessIcons: showProcessIconsCheckBox.checked
        property string cfg_sortField: "sm"
        property alias cfg_sortDescending: sortDescendingCheckBox.checked
        property alias cfg_hideSystemProcesses: hideSystemProcsCheckBox.checked
        property alias cfg_tempWarningThreshold: tempWarningSpin.value
        property alias cfg_tempCriticalThreshold: tempCriticalSpin.value
        property alias cfg_notifyOnOverheat: notifyOverheatCheckBox.checked
        property alias cfg_notifyOnBatteryWake: notifyBatteryWakeCheckBox.checked
        property alias cfg_batteryWakeDelaySec: batteryWakeDelaySpin.value

        onCfg_sortFieldChanged: {
            if (sortFieldCombo.model) {
                for (let i = 0; i < sortFieldCombo.model.length; i++) {
                    if (sortFieldCombo.model[i].value === cfg_sortField) {
                        sortFieldCombo.currentIndex = i;
                        break;
                    }
                }
            }
        }

        // --- Process List Options ---
        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Process List & Actions")
        }

        CheckBox {
            id: allowProcessTerminationCheckBox
            Kirigami.FormData.label: i18n("Process Termination:")
            text: i18n("Allow terminating processes (Terminate / Force Kill)")
        }

        CheckBox {
            id: showProcessIconsCheckBox
            Kirigami.FormData.label: i18n("Process Icons:")
            text: i18n("Show application icons in process list")
        }

        ComboBox {
            id: sortFieldCombo
            Kirigami.FormData.label: i18n("Default Sort By:")
            textRole: "text"
            model: [
                { "text": i18n("GPU Usage (SM %)"), "value": "sm" },
                { "text": i18n("Memory Usage (VRAM)"), "value": "mem" },
                { "text": i18n("Process Name"), "value": "name" }
            ]
            onActivated: (index) => {
                page.cfg_sortField = model[index].value;
            }
            Component.onCompleted: {
                for (let i = 0; i < model.length; i++) {
                    if (model[i].value === page.cfg_sortField) {
                        currentIndex = i;
                        break;
                    }
                }
            }
        }

        CheckBox {
            id: sortDescendingCheckBox
            Kirigami.FormData.label: i18n("Sort Order:")
            text: i18n("Sort descending (highest first)")
        }

        CheckBox {
            id: hideSystemProcsCheckBox
            Kirigami.FormData.label: i18n("System Processes:")
            text: i18n("Hide compositor & system processes (kwin_wayland, plasmashell, Xwayland)")
        }

        // --- Alerts & Thresholds ---
        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Thermal & Battery Alerts")
        }

        SpinBox {
            id: tempWarningSpin
            Kirigami.FormData.label: i18n("Warning Temperature (°C):")
            from: 40
            to: 110
            stepSize: 1
            editable: true
        }

        SpinBox {
            id: tempCriticalSpin
            Kirigami.FormData.label: i18n("Critical Temperature (°C):")
            from: 50
            to: 120
            stepSize: 1
            editable: true
        }

        CheckBox {
            id: notifyOverheatCheckBox
            Kirigami.FormData.label: i18n("Overheat Alert:")
            text: i18n("Send desktop notification when critical temperature is reached")
        }

        CheckBox {
            id: notifyBatteryWakeCheckBox
            Kirigami.FormData.label: i18n("Battery Wake Alert:")
            text: i18n("Notify if GPU stays awake on battery power")
        }

        SpinBox {
            id: batteryWakeDelaySpin
            Kirigami.FormData.label: i18n("Battery Wake Delay (s):")
            enabled: notifyBatteryWakeCheckBox.checked
            from: 5
            to: 600
            stepSize: 5
            editable: true
        }
    }
}
