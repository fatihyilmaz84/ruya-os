pragma ComponentBehavior: Bound
import QtQuick
import RuyaShell

// Controls in games -> Left stick / Right stick (RUY-465, 06 §7). Opened with params { id, side }
// (side "left" | "right"; id the pad shown, none: the first connected one). Left, not focusable, the
// preview panel: two StickPlots (Position, Response) live from the pad's test stream (StartTest
// while the page is open, StopTest when it closes; started again after the service ended it), the
// readout "In 0.74 · Out 0.71" and a legend; no pad: "Connect a controller to see the stick move.".
// Right, a pane: Inner, Outer and Anti dead zone, Response curve, Sensitivity, Invert up and down,
// Reset this stick. Every change saves at once (a held slider 300 ms after its last step) and the
// plots follow every step; a refused save puts the stored value back (GameControls).
// Where the pane beside the preview would get too little (04 §5.20), one small square stands beside the rows and
// follows the focused row (position for the dead zones, invert and reset; response for the others), with the readout
// at its right; without room for that either, the readout is a line over the rows.
PadControlsPage {
    id: page

    readonly property string side: (params ?? {}).side === "right" ? "right" : "left"
    readonly property var settings: GameControls.stick(side)
    // The left stick's arrow keys are held while its test runs (06 §11.1), so trying it does not move
    // the focus; the right stick sends none.
    readonly property bool holdsStick: side === "left"

    // The title names the game first (PadControlsPage); a long name is cut at its own end (Page).
    title: titleOf(side === "right" ? qsTr("Right stick") : qsTr("Left stick"))
    pane: body

    // The stick's position from the stream, -1..1 (y down, as the pad sends it).
    property real stickX: 0
    property real stickY: 0
    PadGone { id: padGone; page: page; padId: page.padId }
    readonly property bool gone: padGone.gone

    function centre() {
        stickX = 0
        stickY = 0
    }

    PadTest {
        id: stream
        padId: page.gone || !page.pad || page.unread ? "" : page.pad.id
        holdLeftStick: page.holdsStick
        covered: page.covered
        onInterrupted: page.centre()
        onInput: (input, value, source) => {
            const v = Math.max(-1, Math.min(1, value / 32767))
            if (input === page.side + "_x")
                page.stickX = v
            else if (input === page.side + "_y")
                page.stickY = v
        }
        // Nothing for 2 minutes: the preview stays live.
        onEnded: reason => { if (reason === "idle") stream.sync() }
    }

    // Saved: the stick's reset says so.
    Connections {
        target: GameControls
        function onSaved(tag) {
            if (tag === "resetStick:" + page.side)
                Notifications.show(page.side === "right" ? qsTr("Right stick reset") : qsTr("Left stick reset"), "success")
        }
    }

    // A row's second line: for a game whether this value is stored for it or comes from below (RUY-2500), then what
    // the setting does. Only wide rows have room for both beside a slider's track; else a game's row says the first.
    function detailOf(key, text) {
        if (!ofGame)
            return text
        const stored = GameControls.doc?.settings?.[side + "_stick"]?.[key] !== undefined
        const origin = stored ? qsTr("Changed") : unsetText(side)
        return body.width >= 880 * u ? qsTr("%1 · %2").arg(origin).arg(text) : origin    // token-ok: component-local, 04 §5.20
    }

    // "0,74" in Turkish: two decimals, the language's decimal mark.
    function decimal(v) {
        return v.toFixed(2).replace(".", Qt.locale(DeviceSettings.language).decimalPoint)
    }

    // The big preview also needs the height of what it holds: a long caption wraps and makes it taller. From the parts'
    // own heights, which a hidden preview has too.
    readonly property real previewWanted: 2 * Theme.spaceXl * u + responseName.implicitHeight + responsePlot.height + axes.height
                                          + 2 * Theme.spaceXs * u + readout.implicitHeight + Math.max(20 * u, legendMetrics.height)
                                          + 2 * Theme.spaceM * u
    readonly property real roomHeight: contentHeight - whoseHeight
    readonly property bool bigPreview: keepsColumn(760, body) && roomHeight >= previewWanted - 0.5
    FontMetrics {
        id: legendMetrics
        font.pixelSize: Theme.typeCaption * page.u
    }
    // The small square's side, and its panel's width, in u: the readout is 64 wide, `spaceS` right of the plot.
    readonly property real squareSide: Math.min(240, roomHeight / u)                                 // token-ok: component-local, 04 §5.20
    readonly property real squareWidth: pad ? squareSide + 72 : squareSide                           // token-ok: component-local, 04 §5.20
    readonly property bool smallPreview: !unread && !bigPreview && keepsColumn(squareWidth, body)
    readonly property bool readoutAbove: !unread && !bigPreview && !smallPreview && pad !== null
    // The plot the focused row is about.
    readonly property string rowPlot: antiRow.focus || curveRow.focus || sensitivityRow.focus ? "response" : "position"

    // ---- the preview -------------------------------------------------------------------------------
    Rectangle {
        id: preview
        objectName: "stickPreview"
        visible: !page.unread && page.bigPreview     // a curve that was not read is not drawn; "can't be read" takes the page
        y: page.whoseHeight
        width: 760 * page.u
        height: Math.min(684 * page.u, page.roomHeight)
        radius: Theme.radiusL * page.u
        color: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque
        GlassLayers {
            anchors.fill: parent
            u: page.u
            radius: preview.radius
            grain: false
        }

        Column {
            objectName: "stickPreviewLive"
            visible: page.pad !== null
            x: Theme.spaceXl * page.u
            y: Theme.spaceXl * page.u
            width: parent.width - 2 * Theme.spaceXl * page.u
            spacing: Theme.spaceM * page.u

            Row {
                spacing: Theme.spaceM * page.u
                Column {
                    spacing: Theme.spaceXs * page.u
                    Text {
                        text: qsTr("Position")
                        color: Theme.text
                        font.pixelSize: Theme.typeCaption * page.u
                        font.weight: Theme.weightDemiBold
                    }
                    StickPlot {
                        objectName: "plotPosition"
                        u: page.u
                        kind: "position"
                        settings: page.settings
                        stickX: page.stickX
                        stickY: page.stickY
                    }
                }
                Column {
                    spacing: Theme.spaceXs * page.u
                    Text {
                        id: responseName
                        text: qsTr("Response")
                        color: Theme.text
                        font.pixelSize: Theme.typeCaption * page.u
                        font.weight: Theme.weightDemiBold
                    }
                    StickPlot {
                        id: responsePlot
                        objectName: "plotResponse"
                        u: page.u
                        kind: "response"
                        settings: page.settings
                        stickX: page.stickX
                        stickY: page.stickY
                    }
                    // The axes' captions: a long one ("↑ Oyunun gördüğü") wraps rather than meet the other.
                    Item {
                        id: axes
                        width: responsePlot.width
                        height: Math.max(axisLeft.height, axisRight.height)
                        Text {
                            id: axisLeft
                            objectName: "axisStick"
                            text: qsTr("Stick →")
                            color: Theme.text
                            font.pixelSize: Theme.typeCaption * page.u
                        }
                        Text {
                            id: axisRight
                            objectName: "axisGameSees"
                            anchors.right: parent.right
                            width: Math.min(implicitWidth, parent.width - axisLeft.width - Theme.spaceS * page.u)
                            horizontalAlignment: Text.AlignRight
                            wrapMode: Text.Wrap
                            text: qsTr("↑ Game sees")
                            color: Theme.text
                            font.pixelSize: Theme.typeCaption * page.u
                        }
                    }
                }
            }

            Text {
                id: readout
                objectName: "stickReadout"
                text: qsTr("In %1 · Out %2").arg(page.decimal(responsePlot.r)).arg(page.decimal(responsePlot.out))
                color: Theme.text
                font.pixelSize: Theme.typeBody * page.u
                font.features: { "tnum": 1 }
            }

            // The legend: what the ring, the dot and the band are (literal 20 u markers).
            Row {
                spacing: Theme.spaceL * page.u
                Repeater {
                    model: [{ key: "ring", text: qsTr("Stick") }, { key: "dot", text: qsTr("Game sees") },
                            { key: "zone", text: qsTr("Dead zone") }]
                    Row {
                        id: legendItem
                        required property var modelData
                        spacing: Theme.spaceXs * page.u
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 20 * page.u
                            height: width
                            radius: legendItem.modelData.key === "zone" ? 0 : width / 2
                            color: legendItem.modelData.key === "dot" ? Theme.primaryFill
                                   : legendItem.modelData.key === "zone" ? Theme.selectedFill : "transparent"
                            border.width: legendItem.modelData.key === "ring" ? 3 * page.u : 0
                            border.color: Theme.text
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: legendItem.modelData.text
                            color: Theme.text
                            font.pixelSize: Theme.typeCaption * page.u
                        }
                    }
                }
            }
        }

        // No controller: the rows still work.
        Column {
            objectName: "stickPreviewEmpty"
            visible: page.pad === null
            anchors.centerIn: parent
            spacing: Theme.spaceM * page.u
            Icon {
                anchors.horizontalCenter: parent.horizontalCenter
                u: page.u
                size: Theme.iconL
                name: "sports_esports"
            }
            Text {
                objectName: "stickPreviewEmptyText"
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(implicitWidth, 520 * page.u)
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                text: qsTr("Connect a controller to see the stick move.")
                color: Theme.text
                font.pixelSize: Theme.typeBody * page.u
            }
        }
    }

    // ---- the small preview -------------------------------------------------------------------------
    Rectangle {
        id: square
        objectName: "stickSquare"
        visible: page.smallPreview
        y: page.whoseHeight
        width: page.squareWidth * page.u
        height: page.squareSide * page.u
        radius: Theme.radiusL * page.u
        color: Theme.blurMax > 0 ? Theme.glass : Theme.glassOpaque
        Accessible.role: Accessible.Graphic
        Accessible.name: page.rowPlot === "response" ? qsTr("Response") : qsTr("Position")
        GlassLayers {
            anchors.fill: parent
            u: page.u
            radius: square.radius
            grain: false
        }

        StickPlot {
            id: smallPlot
            objectName: "plotSmall"
            x: Theme.spaceS * page.u
            y: Theme.spaceS * page.u
            u: page.u * (page.squareSide - 32) / 320     // the whole plot, scaled to side - 32 (04 §5.20)
            kind: page.rowPlot
            live: page.pad !== null
            settings: page.settings
            stickX: page.stickX
            stickY: page.stickY
        }
        Column {
            objectName: "stickSquareReadout"
            // In a square too low for four lines (the largest text, under the line about whose controls) the numbers
            // stand alone, In over Out.
            id: smallReadout
            readonly property bool words: 4 * legendMetrics.height + Theme.spaceXs * page.u <= square.height
            visible: page.pad !== null
            anchors { left: smallPlot.right; leftMargin: Theme.spaceS * page.u; verticalCenter: parent.verticalCenter }
            ReadoutText { u: page.u; visible: smallReadout.words; text: qsTr("In") }
            ReadoutText { u: page.u; objectName: "readoutIn"; text: page.decimal(smallPlot.r); font.weight: Theme.weightDemiBold }
            Item { width: 1; height: Theme.spaceXs * page.u }
            ReadoutText { u: page.u; visible: smallReadout.words; text: qsTr("Out") }
            ReadoutText { u: page.u; objectName: "readoutOut"; text: page.decimal(smallPlot.out); font.weight: Theme.weightDemiBold }
        }
    }
    component ReadoutText: Text {
        property real u: 1
        width: 64 * u               // token-ok: component-local, 04 §5.20
        color: Theme.text
        font.pixelSize: Theme.typeCaption * u
        font.features: { "tnum": 1 }
    }

    Text {
        id: readoutLine
        objectName: "stickReadoutLine"
        visible: page.readoutAbove
        x: Theme.spaceL * page.u
        y: page.whoseHeight
        text: qsTr("In %1 · Out %2").arg(page.decimal(lineInput.r)).arg(page.decimal(lineInput.out))
        color: Theme.text
        font.pixelSize: Theme.typeBody * page.u
        font.features: { "tnum": 1 }
    }
    // The line's numbers: what a plot would show, not drawn.
    StickPlot {
        id: lineInput
        visible: false
        settings: page.settings
        stickX: page.stickX
        stickY: page.stickY
    }

    // ---- the settings ------------------------------------------------------------------------------
    SettingsPane {
        id: body
        objectName: "stickBody"
        // Without the preview "can't be read" stands at the left, as wide as an options page's rows.
        anchors { left: parent.left; right: parent.right
                  leftMargin: page.unread ? 0 : page.bigPreview ? page.besideColumn(760) : page.smallPreview ? page.besideColumn(page.squareWidth) : 0
                  rightMargin: page.unread ? Math.max(0, parent.width - 1100 * page.u) : 0; top: parent.top; bottom: parent.bottom
                  topMargin: (page.readoutAbove ? readoutLine.height + Theme.spaceS * page.u : 0) + page.whoseHeight }
        u: page.u
        focus: true
        twoLineRows: true
        rowsHeld: !GameControls.ready
        onExitRequested: page.backRequested()

        SettingNote {
            objectName: "noPadNote"
            u: page.u
            visible: page.pad === null && !page.bigPreview
            text: qsTr("Connect a controller to see the stick move.")
        }
        SliderRow {
            id: innerRow
            objectName: "rowInner"
            u: page.u
            label: qsTr("Inner dead zone")
            detail: page.detailOf("inner_deadzone", qsTr("Ignores small moves"))
            from: 0
            to: 30
            stepSize: 1
            unit: "%"
            onEdited: v => GameControls.setStick(page.side, "inner_deadzone", v / 100, true)
        }
        Binding { target: innerRow; property: "value"; value: Math.round(page.settings.inner_deadzone * 100) }

        SliderRow {
            id: outerRow
            objectName: "rowOuter"
            u: page.u
            label: qsTr("Outer dead zone")
            detail: page.detailOf("outer_deadzone", qsTr("Full tilt before the edge"))
            from: 0
            to: 20
            stepSize: 1
            unit: "%"
            onEdited: v => GameControls.setStick(page.side, "outer_deadzone", v / 100, true)
        }
        Binding { target: outerRow; property: "value"; value: Math.round(page.settings.outer_deadzone * 100) }

        SliderRow {
            id: antiRow
            objectName: "rowAnti"
            u: page.u
            label: qsTr("Anti dead zone")
            detail: page.detailOf("anti_deadzone", qsTr("Skips a game's dead zone"))
            from: 0
            to: 30
            stepSize: 1
            unit: "%"
            onEdited: v => GameControls.setStick(page.side, "anti_deadzone", v / 100, true)
        }
        Binding { target: antiRow; property: "value"; value: Math.round(page.settings.anti_deadzone * 100) }

        ChoiceRow {
            id: curveRow
            objectName: "rowCurve"
            u: page.u
            label: qsTr("Response curve")
            readonly property var curveDetails: ({ precise: qsTr("Slow near the centre"), aggressive: qsTr("Quick near the centre"),
                                                   linear: qsTr("Same all the way") })
            detail: page.detailOf("curve", curveDetails[curveRow.value] ?? curveDetails.linear)
            otherDetails: Object.values(curveDetails).map(text => page.detailOf("curve", text))
            options: [{ value: "linear", label: qsTr("Linear") }, { value: "precise", label: qsTr("Precise") },
                      { value: "aggressive", label: qsTr("Aggressive") }]
            onEdited: v => GameControls.setStick(page.side, "curve", v, false)
        }
        Binding { target: curveRow; property: "value"; value: page.settings.curve }

        SliderRow {
            id: sensitivityRow
            objectName: "rowSensitivity"
            u: page.u
            label: qsTr("Sensitivity")
            detail: page.detailOf("sensitivity", qsTr("Higher: full tilt sooner"))
            from: 50
            to: 150
            stepSize: 5
            unit: "%"
            onEdited: v => GameControls.setStick(page.side, "sensitivity", v / 100, true)
        }
        Binding { target: sensitivityRow; property: "value"; value: Math.round(page.settings.sensitivity * 100) }

        ToggleRow {
            id: invertRow
            objectName: "rowInvert"
            u: page.u
            label: qsTr("Invert up and down")
            detail: page.detailOf("invert_y", qsTr("Push up to look down"))
            onToggled: on => GameControls.setStick(page.side, "invert_y", on, false)
        }
        Binding { target: invertRow; property: "checked"; value: page.settings.invert_y === true }

        SettingRow {
            objectName: "rowResetStick"
            kind: "action"
            u: page.u
            label: qsTr("Reset this stick")
            onActivated: GameControls.resetStick(page.side)
        }
    }
}
