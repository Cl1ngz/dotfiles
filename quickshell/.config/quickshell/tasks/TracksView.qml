// Tracks: ongoing things you put time into -- typing practice,
// TryHackMe, a book. Each is a timer first; a weekly time goal, a number
// goal and logged values are optional. Finishing one (a book) ticks it
// into FINISHED with a date, like a task, and keeps its history.

import "Parse.js" as Parse
import QtQuick
import qs

Item {
    id: tracksView

    // The tracks.md Store, and the tasks Store, which owns timewarrior.
    required property var store
    required property var time
    // tasks.qml: prompts, pickers, timers, focus.
    required property var host
    property string searchText: ""
    property string filterCat: ""
    // Selection is only drawn while this tab is up and in NORMAL.
    property bool showCursor: false

    property bool showDone: false
    property int selIndex: -1
    property string selKey: ""
    property string pendingSelRaw: ""
    property string confirmRaw: ""

    readonly property string weekStart: Parse.isoDate(Parse.startOfWeek(new Date(host.nowMs)))
    readonly property string today: Parse.isoDate(new Date(host.nowMs))

    function matches(t) {
        if (filterCat !== "" && t.category !== filterCat)
            return false;

        const q = searchText.trim().toLowerCase();
        return q === "" || t.text.toLowerCase().indexOf(q) !== -1 || (t.timer || "").toLowerCase().indexOf(q) !== -1;
    }

    readonly property var openTracks: store.tasks.filter((t) => {
        return !t.done && !t.cancelled && matches(t);
    })
    readonly property var doneTracks: store.tasks.filter((t) => {
        return t.done && matches(t);
    })
    readonly property var rows: {
        const out = openTracks.map((t) => {
            return {
                "kind": "track",
                "t": t
            };
        });
        if (doneTracks.length > 0) {
            out.push({
                "kind": "header",
                "key": "done"
            });
            if (showDone)
                for (const t of doneTracks) out.push({
                "kind": "track",
                "t": t
            })

        }
        return out;
    }
    readonly property var selRow: selIndex >= 0 && selIndex < rows.length ? rows[selIndex] : null
    readonly property var selTrack: selRow && selRow.kind === "track" ? selRow.t : null

    function rowKey(r) {
        return !r ? "" : r.kind === "track" ? "t:" + r.t.raw : "h:" + r.key;
    }

    function select(i) {
        if (rows.length === 0) {
            selIndex = -1;
            selKey = "";
            return ;
        }
        selIndex = Math.max(0, Math.min(rows.length - 1, i));
        selKey = rowKey(rows[selIndex]);
    }

    function move(d) {
        select(selIndex < 0 ? 0 : selIndex + d);
    }

    onRowsChanged: {
        let k = -1;
        if (pendingSelRaw !== "")
            k = rows.findIndex((r) => {
            return r.kind === "track" && r.t.raw === pendingSelRaw;
        });

        if (k === -1 && selKey !== "")
            k = rows.findIndex((r) => {
            return rowKey(r) === selKey;
        });

        if (k !== -1) {
            selIndex = k;
            selKey = rowKey(rows[k]);
            return ;
        }
        select(selIndex < 0 ? 0 : selIndex);
    }
    onSelIndexChanged: {
        if (selIndex >= 0)
            Qt.callLater(() => {
            return trackList.positionViewAtIndex(tracksView.selIndex, ListView.Contain);
        });

    }

    Connections {
        function onRefreshed() {
            tracksView.pendingSelRaw = "";
        }

        target: tracksView.store
    }

    // The line an item becomes after a change, so the cursor follows it.
    function predict(t, changes) {
        return Parse.renderTask(Object.assign({
            "indent": "",
            "bullet": t.raw.charAt(0),
            "mark": t.raw.charAt(3) === "X" ? "x" : t.raw.charAt(3),
            "text": t.text,
            "category": t.category,
            "importance": t.importance,
            "timer": t.timer,
            "weekly": t.weekly,
            "goal": t.goal,
            "unit": t.unit,
            "doneDate": t.doneDate
        }, changes));
    }

    function edit(t, changes) {
        store.edit(t.raw, changes);
        pendingSelRaw = predict(t, changes);
    }

    // ---- figures -----------------------------------------------------------

    function weekMinutes(t) {
        return t.timer ? Parse.minutesFor(time.timeStats, t.timer, weekStart, today) : 0;
    }

    function totalMinutes(t) {
        return t.timer ? (time.timerTotals[t.timer] ?? 0) : 0;
    }

    function lastLog(t) {
        return t.logs.length > 0 ? t.logs[t.logs.length - 1] : null;
    }

    function num(v) {
        return "" + (Math.round(v * 100) / 100);
    }

    function catColor(name) {
        for (const c of store.config.categories) if (c.name === name) {
            return c.color;
        }
        return Colors.textFaint;
    }

    // ---- actions (keys and buttons both land here) -------------------------

    function toggleDone(t) {
        if (t.done) {
            store.untick(t.raw);
            return ;
        }
        if (t.timer && time.isRunning(t.timer))
            time.stopTimer();

        store.tick(t.raw);
    }

    function askLog(t) {
        const last = lastLog(t);
        host.ask({
            "title": "Log a value for “" + t.text + "”",
            "initial": "",
            "placeholder": "72   (a note after it is fine)",
            "hint": (text) => {
                const bits = [];
                if (t.goal !== null)
                    bits.push("goal " + num(t.goal) + (t.unit || ""));

                if (last)
                    bits.push("last " + num(last.value) + (t.unit || "") + " on " + last.date.slice(5));

                return bits.length ? bits.join(" · ") : "any number: wpm, rooms, pages… saved under the track with today's date";
            },
            "submit": (text) => {
                const p = Parse.parseLogInput(text);
                if (p === null)
                    return "start with a number, e.g. 72";

                tracksView.store.addLog(t.raw, tracksView.today, p.value, p.note);
                return "";
            }
        });
    }

    function askWeekly(t) {
        host.ask({
            "title": "Weekly time goal for “" + t.text + "”",
            "initial": t.weekly ? Parse.fmtMinutes(t.weekly).replace(" ", "") : "",
            "placeholder": "3h, 90m — empty for none",
            "hint": (text) => {
                const m = Parse.parseDuration(text);
                return m === null ? "no goal: it just records time" : isNaN(m) ? "like 3h or 90m" : Parse.fmtMinutes(m) + " a week, Monday to Sunday";
            },
            "submit": (text) => {
                const m = Parse.parseDuration(text);
                if (m !== null && isNaN(m))
                    return "like 3h or 90m";

                tracksView.edit(t, {
                    "weekly": m
                });
                return "";
            }
        });
    }

    function askGoal(t) {
        host.ask({
            "title": "Number goal for “" + t.text + "”",
            "initial": t.goal !== null ? num(t.goal) + (t.unit || "") : "",
            "placeholder": "100wpm — empty for none",
            "hint": (text) => {
                const g = Parse.parseGoal(text);
                return g === null ? "no number goal" : g === undefined ? "a number, then a unit if you like: 100wpm" : "reach " + num(g.goal) + (g.unit ? " " + g.unit : "") + " — log values with n";
            },
            "submit": (text) => {
                const g = Parse.parseGoal(text);
                if (g === undefined)
                    return "a number, then a unit if you like: 100wpm";

                tracksView.edit(t, {
                    "goal": g ? g.goal : null,
                    "unit": g ? g.unit : null
                });
                return "";
            }
        });
    }

    // Rename, with the inline markers working as on the add line.
    function askEdit(t) {
        host.ask({
            "title": "Edit track",
            "initial": t.text,
            "placeholder": "name  (@category ~timer 3h/w goal:100wpm work here too)",
            "hint": (text) => {
                return "enter save · esc cancel";
            },
            "submit": (text) => {
                const p = host.parseInline(text);
                if (p.text === "")
                    return "it needs a name";

                const ch = {
                    "text": p.text
                };
                if (p.category !== null)
                    ch.category = p.category;

                if (p.timer !== null)
                    ch.timer = p.timer;

                if (p.weekly !== null)
                    ch.weekly = p.weekly;

                if (p.goal !== null) {
                    ch.goal = p.goal;
                    ch.unit = p.unit;
                }
                tracksView.edit(t, ch);
                return "";
            }
        });
    }

    function pickCategory(t) {
        const anchor = trackList.itemAtIndex(selIndex);
        if (!anchor)
            return ;

        host.showPicker("track-cat", anchor, host.catOptions, t.category, "no category", (v) => {
            return tracksView.edit(t, {
                "category": v
            });
        }, true);
    }

    function remove(t) {
        if (t.timer && time.isRunning(t.timer))
            time.stopTimer();

        store.remove(t.raw);
    }

    // ---- keys ---------------------------------------------------------------

    // Called by tasks.qml in NORMAL mode on this tab. true = handled.
    function key(t, k, ctrl, prev) {
        if (confirmRaw !== "") {
            const raw = confirmRaw;
            confirmRaw = "";
            const tr = store.tasks.find((x) => {
                return x.raw === raw;
            });
            if (tr && (t === "y" || k === Qt.Key_Return || k === Qt.Key_Enter))
                remove(tr);

            return true;
        }
        if (ctrl) {
            if (k === Qt.Key_D || k === Qt.Key_N || k === Qt.Key_J) {
                move(k === Qt.Key_D ? 5 : 1);
                return true;
            }
            if (k === Qt.Key_U || k === Qt.Key_P || k === Qt.Key_K) {
                move(k === Qt.Key_U ? -5 : -1);
                return true;
            }
            return false;
        }
        if (prev === "d") {
            if (t === "d" && selTrack)
                confirmRaw = selTrack.raw;

            return true;
        }
        if (prev === "g") {
            if (t === "g")
                select(0);

            return true;
        }
        if (t === "g" || t === "d") {
            host.pending = t;
            return true;
        }
        if (t === "j" || k === Qt.Key_Down) {
            move(1);
            return true;
        }
        if (t === "k" || k === Qt.Key_Up) {
            move(-1);
            return true;
        }
        if (t === "G" || k === Qt.Key_End) {
            select(rows.length - 1);
            return true;
        }
        if (k === Qt.Key_Home) {
            select(0);
            return true;
        }
        if (t === "a" || t === "o" || t === "O" || t === "A") {
            host.focusAdd();
            return true;
        }
        if (t === "/") {
            host.startSearch();
            return true;
        }
        if (t === "f") {
            host.openFilterPicker();
            return true;
        }
        if (t === "F") {
            host.clearFilters();
            return true;
        }
        if (t === "T") {
            if (time.active !== null)
                time.stopTimer();

            return true;
        }
        const r = selRow;
        if (r === null)
            return t !== "";

        const enter = k === Qt.Key_Return || k === Qt.Key_Enter;
        if (r.kind === "header") {
            if (t === " " || t === "x" || enter || t === "l" || t === "h")
                showDone = t === "h" ? false : t === "l" ? true : !showDone;

            return true;
        }
        const tr = r.t;
        if (t === " " || t === "x") {
            toggleDone(tr);
            return true;
        }
        if (t === "t" && !tr.done) {
            host.toggleTimer(tr, store);
            return true;
        }
        if (t === "n") {
            askLog(tr);
            return true;
        }
        if (t === "w") {
            askWeekly(tr);
            return true;
        }
        if (t === "N") {
            askGoal(tr);
            return true;
        }
        if (t === "e" || t === "i" || enter) {
            askEdit(tr);
            return true;
        }
        if (t === "@") {
            pickCategory(tr);
            return true;
        }
        return t !== "";
    }

    readonly property string hint: confirmRaw !== "" ? "delete “" + (store.tasks.find((x) => {
        return x.raw === confirmRaw;
    }) ?? {
        "text": ""
    }).text + "” and its logs?   y  yes · any other key  no" : "j k move · t track · n log · w weekly goal · N number goal · space done · e edit · dd delete · @ cat · a add · ? help"

    // ---- layout ----------------------------------------------------------------

    ListView {
        id: trackList

        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: detail.visible ? detail.top : parent.bottom
        anchors.bottomMargin: detail.visible ? 10 : 0
        clip: true
        model: tracksView.rows
        boundsBehavior: Flickable.StopAtBounds

        delegate: Item {
            id: trow

            required property var modelData
            required property int index
            readonly property bool isTrack: modelData.kind === "track"
            readonly property var tr: isTrack ? modelData.t : null
            readonly property bool selected: tracksView.showCursor && index === tracksView.selIndex
            readonly property bool running: isTrack && tracksView.time.isRunning(tr.timer)
            readonly property real week: isTrack ? tracksView.weekMinutes(tr) : 0

            width: trackList.width
            height: isTrack ? 32 : 26

            // ---- FINISHED header ----
            Item {
                visible: !trow.isTrack
                anchors.fill: parent

                Rectangle {
                    anchors.fill: parent
                    radius: 6
                    visible: trow.selected
                    color: Colors.surface0
                    border.width: 1
                    border.color: Qt.alpha(Colors.accent, 0.6)
                }

                Text {
                    anchors.left: parent.left
                    anchors.leftMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    text: (tracksView.showDone ? "▾ " : "▸ ") + "FINISHED · " + tracksView.doneTracks.length
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 9
                    font.letterSpacing: 1
                    color: Colors.textFaint
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        tracksView.select(trow.index);
                        tracksView.showDone = !tracksView.showDone;
                    }
                }

            }

            // ---- a track ----
            Rectangle {
                visible: trow.isTrack
                anchors.fill: parent
                anchors.topMargin: 1
                anchors.bottomMargin: 1
                radius: 7
                color: trow.selected || rowHover.hovered ? Colors.surface0 : "transparent"
                border.width: trow.selected ? 1 : 0
                border.color: Qt.alpha(Colors.accent, 0.75)

                HoverHandler {
                    id: rowHover
                }

                TapHandler {
                    onTapped: tracksView.select(trow.index)
                }

                // Done box: finishing a track (a book) is the exception,
                // so it is a quiet circle rather than a checkbox.
                Rectangle {
                    id: box

                    anchors.left: parent.left
                    anchors.leftMargin: 9
                    anchors.verticalCenter: parent.verticalCenter
                    width: 14
                    height: 14
                    radius: 7
                    color: trow.isTrack && trow.tr.done ? Qt.alpha(Colors.accent, 0.8) : "transparent"
                    border.width: 1
                    border.color: boxHover.hovered ? Colors.accent : Colors.outline

                    Text {
                        anchors.centerIn: parent
                        visible: trow.isTrack && trow.tr.done
                        text: "✓"
                        font.pixelSize: 9
                        color: Colors.base
                    }

                    HoverHandler {
                        id: boxHover

                        cursorShape: Qt.PointingHandCursor
                    }

                    TapHandler {
                        onTapped: tracksView.toggleDone(trow.tr)
                    }

                }

                Text {
                    id: tname

                    anchors.left: box.right
                    anchors.leftMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(implicitWidth, 230)
                    text: trow.isTrack ? trow.tr.text : ""
                    elide: Text.ElideRight
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 12
                    color: trow.isTrack && trow.tr.done ? Colors.textFaint : Colors.textMain
                }

                Rectangle {
                    visible: trow.isTrack && trow.tr.category !== null
                    anchors.left: tname.right
                    anchors.leftMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    implicitWidth: catTxt.implicitWidth + 12
                    height: 17
                    radius: 8
                    color: Qt.alpha(tracksView.catColor(trow.isTrack ? trow.tr.category : ""), 0.18)

                    Text {
                        id: catTxt

                        anchors.centerIn: parent
                        text: trow.isTrack && trow.tr.category ? trow.tr.category : ""
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 9
                        color: tracksView.catColor(trow.isTrack ? trow.tr.category : "")
                    }

                }

                // Right side, right to left: number progress, then time.
                Row {
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 14

                    // This week's time: a live clock while running; a bar
                    // against the weekly goal when there is one.
                    Row {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 7
                        visible: trow.isTrack && (trow.running || trow.week >= 1 || trow.tr.weekly)

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            visible: trow.running
                            text: "● " + tracksView.host.activeClock
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Colors.accent
                        }

                        Rectangle {
                            visible: trow.isTrack && trow.tr.weekly !== null
                            anchors.verticalCenter: parent.verticalCenter
                            width: 70
                            height: 5
                            radius: 3
                            color: Colors.surface1

                            Rectangle {
                                width: trow.isTrack && trow.tr.weekly ? Math.max(trow.week > 0 ? 3 : 0, Math.min(1, trow.week / trow.tr.weekly) * parent.width) : 0
                                height: parent.height
                                radius: 3
                                color: trow.isTrack && trow.tr.weekly && trow.week >= trow.tr.weekly ? Colors.accent : Qt.alpha(Colors.accent, 0.7)
                            }

                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: !trow.isTrack ? "" : Parse.fmtMinutes(trow.week) + (trow.tr.weekly ? " / " + Parse.fmtMinutes(trow.tr.weekly) : " this week")
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: 10
                            color: trow.isTrack && trow.tr.weekly && trow.week >= trow.tr.weekly ? Colors.accent : Colors.textDim
                        }

                    }

                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: trow.isTrack && (trow.tr.logs.length > 0 || trow.tr.goal !== null)
                        readonly property var last: trow.isTrack ? tracksView.lastLog(trow.tr) : null
                        text: !trow.isTrack ? "" : (last ? tracksView.num(last.value) : "–") + (trow.tr.goal !== null ? " / " + tracksView.num(trow.tr.goal) : "") + (trow.tr.unit ? " " + trow.tr.unit : "")
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Colors.textMain
                    }

                }

            }

        }

    }

    Text {
        visible: tracksView.store.loaded && tracksView.rows.length === 0
        anchors.top: parent.top
        anchors.topMargin: 16
        anchors.left: parent.left
        anchors.right: parent.right
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        lineHeight: 1.5
        text: tracksView.searchText !== "" || tracksView.filterCat !== "" ? "No track matches." : "No tracks yet — things you put time into that are never really done.\na to add one, e.g.   typing @learning 3h/w goal:100wpm"
        font.family: "JetBrainsMono Nerd Font"
        font.pixelSize: 11
        color: Colors.textFaint
    }

    // ---- the selected track, in detail --------------------------------------

    Rectangle {
        id: detail

        readonly property var t: tracksView.selTrack
        readonly property var weeks: t && t.timer ? Parse.weeklyHistory(tracksView.time.timeStats, t.timer, 8, new Date(tracksView.host.nowMs)) : []

        visible: t !== null
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: 238
        radius: 10
        color: Colors.mantle
        border.width: 1
        border.color: Colors.outline

        onTChanged: Qt.callLater(() => {
            logChart.requestPaint();
            weekChart.requestPaint();
        })

        Connections {
            function onTimeRefreshed() {
                weekChart.requestPaint();
            }

            target: tracksView.time
        }

        Column {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 8

            // one line of numbers
            Text {
                width: parent.width
                elide: Text.ElideRight
                textFormat: Text.StyledText
                text: {
                    const t = detail.t;
                    if (!t)
                        return "";

                    const bits = ["<b>" + t.text + "</b>"];
                    bits.push(t.timer ? "~" + t.timer : "<font color='" + Colors.textFaint + "'>no timer yet — t starts one</font>");
                    bits.push("this week " + Parse.fmtMinutes(tracksView.weekMinutes(t)) + (t.weekly ? " / " + Parse.fmtMinutes(t.weekly) : ""));
                    bits.push("total " + Parse.fmtMinutes(tracksView.totalMinutes(t)));
                    const last = tracksView.lastLog(t);
                    if (last)
                        bits.push("last " + tracksView.num(last.value) + (t.unit ? " " + t.unit : ""));

                    if (t.goal !== null)
                        bits.push("goal " + tracksView.num(t.goal) + (t.unit ? " " + t.unit : ""));

                    return bits.join("   ·   ");
                }
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 11
                color: Colors.textDim
            }

            Row {
                width: parent.width
                height: parent.height - 30
                spacing: 14

                // Logged values over time, against the goal.
                Canvas {
                    id: logChart

                    width: (parent.width - 14) * 0.6
                    height: parent.height
                    renderStrategy: Canvas.Cooperative
                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.reset();
                        ctx.font = "9px 'JetBrainsMono Nerd Font'";
                        const t = detail.t;
                        ctx.fillStyle = Colors.textFaint;
                        ctx.fillText("PROGRESS", 0, 9);
                        if (!t)
                            return ;

                        const logs = t.logs;
                        if (logs.length === 0) {
                            ctx.fillText("n logs a value (wpm, rooms, pages…) — it shows up here", 0, height / 2);
                            return ;
                        }
                        const top = 18, bottom = height - 14, left = 30, right = width - 6;
                        let lo = Math.min(...logs.map((l) => {
                            return l.value;
                        }));
                        let hi = Math.max(...logs.map((l) => {
                            return l.value;
                        }));
                        if (t.goal !== null) {
                            lo = Math.min(lo, t.goal);
                            hi = Math.max(hi, t.goal);
                        }
                        if (hi === lo) {
                            hi += 1;
                            lo -= 1;
                        }
                        const pad = (hi - lo) * 0.1;
                        lo -= pad;
                        hi += pad;
                        const t0 = Parse.parseIso(logs[0].date).getTime();
                        const t1 = Math.max(t0 + 86400000, Parse.parseIso(logs[logs.length - 1].date).getTime());
                        const X = (d) => {
                            return left + (Parse.parseIso(d).getTime() - t0) / (t1 - t0) * (right - left);
                        };
                        const Y = (v) => {
                            return bottom - (v - lo) / (hi - lo) * (bottom - top);
                        };
                        // axis labels: low and high
                        ctx.fillStyle = Colors.textFaint;
                        ctx.fillText(tracksView.num(Math.round(hi)), 0, top + 4);
                        ctx.fillText(tracksView.num(Math.round(lo)), 0, bottom);
                        ctx.fillText(logs[0].date.slice(5), left, height - 2);
                        if (logs.length > 1)
                            ctx.fillText(logs[logs.length - 1].date.slice(5), right - 28, height - 2);

                        // goal: dashed line
                        if (t.goal !== null) {
                            ctx.strokeStyle = Qt.alpha(Colors.accent, 0.7);
                            ctx.lineWidth = 1;
                            if (ctx.setLineDash) ctx.setLineDash([4, 4]);
                            ctx.beginPath();
                            ctx.moveTo(left, Y(t.goal) + 0.5);
                            ctx.lineTo(right, Y(t.goal) + 0.5);
                            ctx.stroke();
                            if (ctx.setLineDash) ctx.setLineDash([]);
                            ctx.fillStyle = Colors.accent;
                            ctx.fillText("goal " + tracksView.num(t.goal), right - 60, Y(t.goal) - 4);
                        }
                        // values
                        ctx.strokeStyle = Colors.textMain;
                        ctx.lineWidth = 1.5;
                        ctx.beginPath();
                        logs.forEach((l, i) => {
                            if (i === 0)
                                ctx.moveTo(X(l.date), Y(l.value));
                            else
                                ctx.lineTo(X(l.date), Y(l.value));
                        });
                        ctx.stroke();
                        ctx.fillStyle = Colors.textMain;
                        for (const l of logs) {
                            ctx.beginPath();
                            ctx.arc(X(l.date), Y(l.value), 2.5, 0, Math.PI * 2);
                            ctx.fill();
                        }
                        const last = logs[logs.length - 1];
                        ctx.fillText(tracksView.num(last.value), Math.min(X(last.date) + 5, right - 20), Y(last.value) - 5);
                    }
                }

                // Hours per week, last 8 weeks, against the weekly goal.
                Canvas {
                    id: weekChart

                    width: (parent.width - 14) * 0.4
                    height: parent.height
                    renderStrategy: Canvas.Cooperative
                    onPaint: {
                        const ctx = getContext("2d");
                        ctx.reset();
                        ctx.font = "9px 'JetBrainsMono Nerd Font'";
                        ctx.fillStyle = Colors.textFaint;
                        ctx.fillText("PER WEEK", 0, 9);
                        const t = detail.t;
                        const w = detail.weeks;
                        if (!t || w.length === 0) {
                            ctx.fillText("t starts a timer for it", 0, height / 2);
                            return ;
                        }
                        const top = 22, bottom = height - 14;
                        let max = Math.max(...w.map((x) => {
                            return x.minutes;
                        }), t.weekly || 0, 1);
                        const slot = width / w.length;
                        const bw = Math.max(4, slot - 6);
                        w.forEach((x, i) => {
                            const h = Math.max(x.minutes > 0 ? 2 : 1, x.minutes / max * (bottom - top));
                            const met = t.weekly && x.minutes >= t.weekly;
                            ctx.fillStyle = x.minutes > 0 ? (met ? Colors.accent : Qt.alpha(Colors.accent, 0.55)) : Colors.surface0;
                            ctx.beginPath();
                            ctx.roundedRect(i * slot + 3, bottom - h, bw, h, 2, 2);
                            ctx.fill();
                            if (i % 2 === 1 || w.length <= 4) {
                                ctx.fillStyle = Colors.textFaint;
                                ctx.fillText(x.label, i * slot + 2, height - 2);
                            }
                        });
                        if (t.weekly) {
                            const y = bottom - t.weekly / max * (bottom - top);
                            ctx.strokeStyle = Qt.alpha(Colors.accent, 0.7);
                            if (ctx.setLineDash) ctx.setLineDash([4, 4]);
                            ctx.beginPath();
                            ctx.moveTo(0, y + 0.5);
                            ctx.lineTo(width, y + 0.5);
                            ctx.stroke();
                            if (ctx.setLineDash) ctx.setLineDash([]);
                            ctx.fillStyle = Colors.accent;
                            ctx.fillText(Parse.fmtMinutes(t.weekly), width - 30, y - 4);
                        }
                        // This week's figure sits on its own bar.
                        const thisWeek = w[w.length - 1].minutes;
                        const th = Math.max(thisWeek > 0 ? 2 : 1, thisWeek / max * (bottom - top));
                        ctx.fillStyle = Colors.textMain;
                        ctx.fillText(Parse.fmtMinutes(thisWeek), Math.min((w.length - 1) * slot + 2, width - 34), Math.max(top + 8, bottom - th - 4));
                    }
                }

            }

        }

    }

}
