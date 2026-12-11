import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import org.kde.kirigami as Kirigami

ScrollView {
    id: scrollRoot
    contentWidth: availableWidth
    implicitWidth: Math.max(Kirigami.Units.gridUnit * 34, page.implicitWidth + Kirigami.Units.largeSpacing * 2)
    implicitHeight: Math.min(Kirigami.Units.gridUnit * 40, page.implicitHeight + Kirigami.Units.largeSpacing * 4)

    property alias cfg_activeColor: page.cfg_activeColor
    property alias cfg_suspendedColor: page.cfg_suspendedColor
    property alias cfg_unknownColor: page.cfg_unknownColor
    property alias cfg_resumingColor: page.cfg_resumingColor

    Kirigami.FormLayout {
        id: page
        width: scrollRoot.availableWidth

        property color cfg_activeColor: "#76b900"
        property color cfg_suspendedColor: "#888888"
        property color cfg_unknownColor: "#ffaa00"
        property color cfg_resumingColor: "#3daee9"

        ColorDialog {
            id: activeColorDialog
            title: i18n("Pick Active State Color")
            selectedColor: page.cfg_activeColor
            onAccepted: page.cfg_activeColor = selectedColor
        }
        ColorDialog {
            id: suspendedColorDialog
            title: i18n("Pick Suspended State Color")
            selectedColor: page.cfg_suspendedColor
            onAccepted: page.cfg_suspendedColor = selectedColor
        }
        ColorDialog {
            id: unknownColorDialog
            title: i18n("Pick Unknown State Color")
            selectedColor: page.cfg_unknownColor
            onAccepted: page.cfg_unknownColor = selectedColor
        }
        ColorDialog {
            id: resumingColorDialog
            title: i18n("Pick Resuming State Color")
            selectedColor: page.cfg_resumingColor
            onAccepted: page.cfg_resumingColor = selectedColor
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Status Colors")
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Active (D0):")
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                implicitWidth: Kirigami.Units.iconSizes.medium
                implicitHeight: Kirigami.Units.iconSizes.medium
                source: Qt.resolvedUrl("../../assets/nvidia-active.svg")
                isMask: true
                color: page.cfg_activeColor
                MouseArea { anchors.fill: parent; onClicked: activeColorDialog.open() }
            }
            Label { text: page.cfg_activeColor; opacity: 0.7; font.family: "monospace" }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Suspended (D3cold):")
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                implicitWidth: Kirigami.Units.iconSizes.medium
                implicitHeight: Kirigami.Units.iconSizes.medium
                source: Qt.resolvedUrl("../../assets/nvidia-suspended.svg")
                isMask: true
                color: page.cfg_suspendedColor
                MouseArea { anchors.fill: parent; onClicked: suspendedColorDialog.open() }
            }
            Label { text: page.cfg_suspendedColor; opacity: 0.7; font.family: "monospace" }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Resuming/Suspending:")
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                implicitWidth: Kirigami.Units.iconSizes.medium
                implicitHeight: Kirigami.Units.iconSizes.medium
                source: Qt.resolvedUrl("../../assets/nvidia-suspended.svg")
                isMask: true
                color: page.cfg_resumingColor
                MouseArea { anchors.fill: parent; onClicked: resumingColorDialog.open() }
            }
            Label { text: page.cfg_resumingColor; opacity: 0.7; font.family: "monospace" }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Unknown:")
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                implicitWidth: Kirigami.Units.iconSizes.medium
                implicitHeight: Kirigami.Units.iconSizes.medium
                source: Qt.resolvedUrl("../../assets/nvidia-suspended.svg")
                isMask: true
                color: page.cfg_unknownColor
                MouseArea { anchors.fill: parent; onClicked: unknownColorDialog.open() }
            }
            Label { text: page.cfg_unknownColor; opacity: 0.7; font.family: "monospace" }
        }

        Button {
            Kirigami.FormData.label: ""
            text: i18n("Restore Defaults")
            icon.name: "edit-undo"
            onClicked: {
                page.cfg_activeColor = "#76b900";
                page.cfg_suspendedColor = "#888888";
                page.cfg_unknownColor = "#ffaa00";
                page.cfg_resumingColor = "#3daee9";
            }
        }
    }
}
