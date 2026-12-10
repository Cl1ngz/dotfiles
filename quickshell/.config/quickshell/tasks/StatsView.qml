// Completion stats, in the shape Loop Habit Tracker uses: a heatmap, a
// bar chart and four numbers.
// Both charts are ONE Canvas each. A heatmap of ten years is ~3650
// cells; as QML Items that is 3650 scene-graph nodes to create, lay out
// and keep alive, which is slow to build and expensive to hold. Drawn
// into a single Canvas it is one node and a few milliseconds of 2D
// calls, repainted only when something actually changes.

import "Parse.js" as Parse
import QtQuick
import qs

// Nothing here re-reads or re-parses the file. Every number comes from
// store.stats.byDate, the table built once per file change, so flipping
// ranges and filters is pure arithmetic over a small object.
Item {
    // ---- date helpers ------------------------------------------------
    // ---- aggregates ----------------------------------------------------
    // ---- layout ---------------------------------------------------------

    id: statsView

    required property var store
    // The tracks.md Store, so a timer that belongs to a track is named
    // after it in the timers list.
    property var tracks: null
    // week, month, quarter, year, 3 years, all
    property int range: 1
    readonly property var rangeNames: ["week", "month", "quarter", "year", "3 years", "all"]
    property string filterCat: ""
    property var filterImp: null
    property bool pickerOpen: false
    // Done counts or tracked minutes. Both tables have the same shape
    // (byDate -> total / cat / imp), so every chart below works on
    // either; only the labels change.
    property bool timeMode: false
    readonly property var src: timeMode ? store.timeStats : store.stats
    // The accent for every chart: the category's own colour when one is
    // selected, as the spec asks, otherwise the theme accent.
    readonly property color tone: {
        if (filterCat !== "" && filterCat !== "uncategorized") {
            for (const c of store.config.categories) if (c.name === filterCat) {
                return c.color;
            }
        }
        if (filterImp !== null) {
            for (const i of store.config.importance) if (i.level === filterImp) {
                return i.color;
            }
        }
        return Colors.accent;
    }
    readonly property var todayDate: new Date()
    // Inclusive [start, end] for the selected range.
    readonly property var span: {
        const end = new Date(todayDate);
        end.setHours(0, 0, 0, 0);
        let start;
        switch (range) {
        case 0:
            start = startOfWeek(end);
            break;
        case 1:
            start = new Date(end.getFullYear(), end.getMonth(), 1);
            break;
        case 2:
            start = new Date(end.getFullYear(), end.getMonth() - 2, 1);
            break;
        case 3:
            start = new Date(end.getFullYear(), 0, 1);
            break;
        case 4:
            start = new Date(end.getFullYear() - 2, 0, 1);
            break;
        default:
            start = src.first ? fromIso(src.first) : new Date(end.getFullYear(), 0, 1);
            start = new Date(start.getFullYear(), 0, 1);
            break;
        }
        return {
            "start": start,
            "end": end
        };
    }
    // Both of these come from Parse.js, where they are unit-tested,
    // rather than being written out again in QML.
    readonly property var agg: Parse.aggregateRange(src, iso(span.start), iso(span.end), filterCat === "" ? null : filterCat, filterImp)
    // Counted back from today regardless of the range: a streak is a
    // fact about now, and truncating it at the range start would show
    // "3" in week view for a streak that is really 40 days long.
    readonly property int streakNow: Parse.currentStreak(src, filterCat === "" ? null : filterCat, filterImp)
    readonly property var timers: timeMode ? Parse.topTimers(src, iso(span.start), iso(span.end), filterCat === "" ? null : filterCat, filterImp, store.timerImp).slice(0, 8) : []
    // Bars: per day for week and month, per week for quarter and year,
    // per month beyond that. Anything else and a ten-year view would be
    // 3650 bars in a 690px box.
    readonly property string barUnit: range <= 1 ? "day" : (range <= 3 ? "week" : "month")
    readonly property var bars: Parse.bucketBars(agg.days, barUnit)
    // Heatmap shape. A week or month reads best as a calendar; a year
    // as GitHub's 7x53; several years as one row each, aggregated by
    // week, because 3x365 cells side by side are unreadable.
    readonly property string heatMode: range <= 1 ? "calendar" : (range <= 3 ? "github" : "years")
    // Heatmap geometry, computed once and read by both the Canvas
    // height and its paint handler, so the box can never be a different
    // size from the thing inside it.
    readonly property int heatGap: 3
    readonly property int heatLabelW: 24
    readonly property int heatLabelH: 15
    readonly property var heatGeom: {
        const w = Math.max(100, width);
        if (heatMode === "calendar") {
            // Whole calendar month (or week), Monday first. Showing the
            // full month rather than stopping at today keeps the grid a
            // stable shape and makes "the rest of the month" visible.
            const gridStart = Parse.startOfWeek(span.start);
            const gridEnd = range === 0 ? Parse.addDays(gridStart, 6) : new Date(span.start.getFullYear(), span.start.getMonth() + 1, 0);
            const weeks = Math.max(1, Math.ceil(((gridEnd - gridStart) / 8.64e+07 + 1) / 7));
            const cell = Math.max(14, Math.min(26, Math.floor((w - heatLabelW - heatGap * 6) / 7)));
            return {
                "mode": "calendar",
                "cell": cell,
                "weeks": weeks,
                "gridStart": gridStart,
                "height": heatLabelH + weeks * (cell + heatGap) + 2
            };
        }
        if (heatMode === "github") {
            const gridStart = Parse.startOfWeek(span.start);
            const weeks = Math.max(1, Math.ceil(((span.end - gridStart) / 8.64e+07 + 1) / 7));
            const cell = Math.max(5, Math.min(13, Math.floor((w - heatLabelW) / weeks) - heatGap));
            return {
                "mode": "github",
                "cell": cell,
                "weeks": weeks,
                "gridStart": gridStart,
                "height": heatLabelH + 7 * (cell + heatGap) + 2
            };
        }
        const years = Math.max(1, span.end.getFullYear() - span.start.getFullYear() + 1);
        const cell = Math.max(5, Math.min(14, Math.floor((w - heatLabelW) / 53) - 1));
        return {
            "mode": "years",
            "cell": cell,
            "years": years,
            "height": heatLabelH + years * (cell + 8) + 2
        };
    }

    function pad2(n) {
        return n < 10 ? "0" + n : "" + n;
    }

    function iso(d) {
        return d.getFullYear() + "-" + pad2(d.getMonth() + 1) + "-" + pad2(d.getDate());
    }

    function fromIso(s) {
        const p = s.split("-");
        return new Date(+p[0], +p[1] - 1, +p[2]);
    }

    function addDays(d, n) {
        return Parse.addDays(d, n);
    }

    function startOfWeek(d) {
        return Parse.startOfWeek(d);
    }

    function countFor(dateStr) {
        return Parse.countOn(src, dateStr, filterCat === "" ? null : filterCat, filterImp);
    }

    // A number as the charts show it: tasks as-is, minutes as time.
    function fmt(v) {
        return timeMode ? Parse.fmtMinutes(v) : "" + v;
    }

    // Shorter, for labels squeezed over bars: "45m", "2.5h", "12h".
    function fmtShort(v) {
        if (!timeMode)
            return "" + v;

        if (v < 59.5)
            return Math.round(v) + "m";

        const h = v / 60;
        return (h >= 10 ? Math.round(h) : Math.round(h * 10) / 10) + "h";
    }

    function taskForTimer(name) {
        const all = tracks ? store.tasks.concat(tracks.tasks) : store.tasks;
        return all.find((t) => {
            return t.timer === name;
        }) ?? null;
    }

    function catColorOf(name) {
        for (const c of store.config.categories) if (c.name === name) {
            return c.color;
        }
        return Colors.textFaint;
    }

    function repaintAll() {
        heat.requestPaint();
        barsCanvas.requestPaint();
    }

    // Five steps, like a contribution graph: empty plus four weights.
    // Scaled against the busiest day in view so a quiet month still
    // shows contrast instead of four shades of nearly-nothing.
    function cellColor(n) {
        if (n <= 0)
            return Colors.surface0;

        const m = Math.max(1, agg.max);
        const step = Math.min(4, Math.ceil((n / m) * 4));
        return Qt.alpha(tone, 0.18 + 0.2 * step);
    }

    implicitHeight: col.implicitHeight
    onRangeChanged: repaintAll()
    onTimeModeChanged: repaintAll()
    onFilterCatChanged: repaintAll()
    onFilterImpChanged: repaintAll()
    onWidthChanged: repaintAll()
    // The canvas is sized from heatGeom, so a geometry change and a
    // repaint have to happen together or the drawing lags its box.
    onHeatGeomChanged: heat.requestPaint()

    Connections {
        function onRefreshed() {
            statsView.repaintAll();
        }

        function onTimeRefreshed() {
            if (statsView.timeMode)
                statsView.repaintAll();

        }

        target: statsView.store
    }

    Column {
        // ---- numbers ---------------------------------------------------
        // ---- heatmap ----------------------------------------------------
        // ---- bars --------------------------------------------------------

        id: col

        anchors.left: parent.left
        anchors.right: parent.right
        spacing: 10

        // what to count, then the range
        Flow {
            width: col.width
            spacing: 5

            Chip {
                label: "done"
                tint: Colors.accent
                active: !statsView.timeMode
                onClicked: statsView.timeMode = false
            }

            Chip {
                label: "time"
                tint: Colors.accent
                active: statsView.timeMode
                onClicked: statsView.timeMode = true
            }

            Item {
                width: 10
                height: 1
            }

            Repeater {
                model: statsView.rangeNames

                Chip {
                    required property var modelData
                    required property int index

                    label: modelData
                    tint: Colors.accent
                    active: statsView.range === index
                    onClicked: statsView.range = index
                }

            }

        }

        // Category through a picker, importance as chips: there are
        // five levels at most, and any number of categories.
        Item {
            width: col.width
            implicitHeight: Math.max(statCatPicker.implicitHeight, statImpFlow.implicitHeight, 26)

            Picker {
                id: statCatPicker

                width: 200
                anchors.left: parent.left
                anchors.top: parent.top
                placeholder: "all categories"
                options: statsView.store.config.categories.map((c) => {
                    return ({
                        "name": c.name,
                        "color": c.color
                    });
                })
                current: statsView.filterCat === "" ? null : statsView.filterCat
                open: statsView.pickerOpen
                onToggled: statsView.pickerOpen = !statsView.pickerOpen
                onPicked: (v) => {
                    statsView.filterCat = v === null ? "" : v;
                    statsView.pickerOpen = false;
                }
            }

            // Flow, not Row: a Row would run off the edge of the
            // card if the importance list ever grew past a handful.
            Flow {
                id: statImpFlow

                anchors.left: statCatPicker.right
                anchors.leftMargin: 8
                anchors.right: parent.right
                anchors.top: parent.top
                spacing: 5

                Chip {
                    label: "any !"
                    active: statsView.filterImp === null
                    onClicked: statsView.filterImp = null
                }

                Repeater {
                    model: statsView.store.config.importance

                    Chip {
                        required property var modelData

                        label: "!" + modelData.level
                        tint: modelData.color
                        active: statsView.filterImp === modelData.level
                        onClicked: statsView.filterImp = (statsView.filterImp === modelData.level ? null : modelData.level)
                    }

                }

            }

        }

        // Both filters at once is deliberately not supported by the
        // cache -- say so rather than quietly showing a wrong number.
        Text {
            visible: statsView.filterCat !== "" && statsView.filterImp !== null
            width: col.width
            text: "⚠  Category and importance together is an estimate: the cache " + "counts them separately."
            wrapMode: Text.WordWrap
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 10
            color: Colors.warn
        }

        Row {
            width: col.width
            spacing: 8

            Stat {
                value: statsView.fmt(statsView.agg.total)
                caption: statsView.timeMode ? "tracked" : "done"
            }

            Stat {
                value: "" + statsView.streakNow
                caption: "streak now"
            }

            Stat {
                value: "" + statsView.agg.longest
                caption: "longest"
            }

            Stat {
                value: statsView.fmt(statsView.agg.best.count)
                caption: statsView.agg.best.date ? "best \u00b7 " + statsView.agg.best.date.slice(5) : "best day"
            }

        }

        Canvas {
            id: heat

            width: col.width
            // Sized from what is actually drawn. A fixed height left a
            // month view -- two rows of squares -- sitting in a 150px
            // box with a third of the card empty underneath it.
            height: statsView.heatGeom.height
            renderStrategy: Canvas.Cooperative
            onPaint: {
                const ctx = getContext("2d");
                ctx.reset();
                ctx.font = "9px 'JetBrainsMono Nerd Font'";
                ctx.textBaseline = "middle";
                const g = statsView.heatGeom;
                const gap = statsView.heatGap;
                const labelW = statsView.heatLabelW;
                const labelH = statsView.heatLabelH;
                const step = g.cell + gap;
                if (g.mode === "calendar") {
                    const dows = ["M", "T", "W", "T", "F", "S", "S"];
                    ctx.fillStyle = Colors.textFaint;
                    for (let c = 0; c < 7; c++) ctx.fillText(dows[c], labelW + c * step + g.cell / 2 - 3, 7)
                    for (let w = 0; w < g.weeks; w++) {
                        for (let c = 0; c < 7; c++) {
                            const d = Parse.addDays(g.gridStart, w * 7 + c);
                            const key = statsView.iso(d);
                            // Days of the month that have not happened
                            // yet are drawn as outlines, so the shape of
                            // the month stays readable instead of the
                            // grid just stopping mid-row.
                            const inMonth = statsView.range === 0 || d.getMonth() === statsView.span.start.getMonth();
                            if (!inMonth)
                                continue;

                            const future = d > statsView.span.end;
                            const n = future ? 0 : statsView.countFor(key);
                            const x = labelW + c * step;
                            const y = labelH + w * step;
                            ctx.beginPath();
                            ctx.roundedRect(x, y, g.cell, g.cell, 4, 4);
                            if (future) {
                                ctx.strokeStyle = Qt.alpha(Colors.outline, 0.5);
                                ctx.lineWidth = 1;
                                ctx.stroke();
                            } else {
                                ctx.fillStyle = statsView.cellColor(n);
                                ctx.fill();
                            }
                            // Today gets a ring, so "where am I" needs
                            // no counting.
                            if (key === statsView.iso(statsView.span.end)) {
                                ctx.strokeStyle = statsView.tone;
                                ctx.lineWidth = 1;
                                ctx.beginPath();
                                ctx.roundedRect(x + 0.5, y + 0.5, g.cell - 1, g.cell - 1, 4, 4);
                                ctx.stroke();
                            }
                            ctx.fillStyle = future ? Qt.alpha(Colors.textFaint, 0.5) : n > 0 ? Colors.base : Colors.textFaint;
                            ctx.fillText("" + d.getDate(), x + 4, y + g.cell / 2);
                        }
                    }
                } else if (g.mode === "github") {
                    for (let w = 0; w < g.weeks; w++) {
                        for (let c = 0; c < 7; c++) {
                            const d = Parse.addDays(g.gridStart, w * 7 + c);
                            if (d < statsView.span.start || d > statsView.span.end)
                                continue;

                            ctx.fillStyle = statsView.cellColor(statsView.countFor(statsView.iso(d)));
                            ctx.beginPath();
                            ctx.roundedRect(labelW + w * step, labelH + c * step, g.cell, g.cell, 2, 2);
                            ctx.fill();
                        }
                    }
                    // A month tick each time the month changes, so a
                    // year of squares is readable without counting.
                    ctx.fillStyle = Colors.textFaint;
                    let lastMonth = -1;
                    for (let w = 0; w < g.weeks; w++) {
                        // The first column starts on a Monday that can
                        // fall in the previous month; label it by the
                        // range's own start, or "Dec" and "Jan" print
                        // on top of each other.
                        const wd = Parse.addDays(g.gridStart, w * 7);
                        const d = wd < statsView.span.start ? statsView.span.start : wd;
                        if (d.getMonth() !== lastMonth) {
                            lastMonth = d.getMonth();
                            ctx.fillText(["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][lastMonth], labelW + w * step, 7);
                        }
                    }
                } else {
                    // One row per year, each cell a week. Weekly totals
                    // are scaled against the busiest WEEK, not the
                    // busiest day, or every cell saturates.
                    const y0 = statsView.span.start.getFullYear();
                    let weekMax = 1;
                    const rows = [];
                    for (let y = y0; y < y0 + g.years; y++) {
                        const cursor = Parse.startOfWeek(new Date(y, 0, 1));
                        const row = [];
                        for (let w = 0; w < 53; w++) {
                            let sum = 0;
                            let any = false;
                            for (let k = 0; k < 7; k++) {
                                const d = Parse.addDays(cursor, w * 7 + k);
                                if (d.getFullYear() !== y)
                                    continue;

                                if (d > statsView.span.end)
                                    continue;

                                any = true;
                                sum += statsView.countFor(statsView.iso(d));
                            }
                            row.push(any ? sum : -1);
                            if (sum > weekMax)
                                weekMax = sum;

                        }
                        rows.push(row);
                    }
                    for (let r = 0; r < rows.length; r++) {
                        const rowY = labelH + r * (g.cell + 8);
                        ctx.fillStyle = Colors.textFaint;
                        ctx.fillText("" + (y0 + r), 0, rowY + g.cell / 2);
                        for (let w = 0; w < 53; w++) {
                            const v = rows[r][w];
                            if (v < 0)
                                continue;

                            ctx.fillStyle = v <= 0 ? Colors.surface0 : Qt.alpha(statsView.tone, 0.18 + 0.2 * Math.min(4, Math.ceil((v / weekMax) * 4)));
                            ctx.beginPath();
                            ctx.roundedRect(labelW + w * (g.cell + 1), rowY, g.cell, g.cell, 2, 2);
                            ctx.fill();
                        }
                    }
                }
            }
        }

        Item {
            width: col.width
            height: 104

            Text {
                id: barTitle

                text: "PER " + statsView.barUnit.toUpperCase()
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 9
                font.letterSpacing: 1
                color: Colors.textFaint
            }

            Canvas {
                id: barsCanvas

                anchors.top: barTitle.bottom
                anchors.topMargin: 6
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                renderStrategy: Canvas.Cooperative
                onPaint: {
                    const ctx = getContext("2d");
                    ctx.reset();
                    ctx.font = "9px 'JetBrainsMono Nerd Font'";
                    const data = statsView.bars;
                    if (data.length === 0)
                        return ;

                    const axisH = 14;
                    const plotH = height - axisH;
                    let max = 0;
                    for (const b of data) if (b.count > max) {
                        max = b.count;
                    }
                    const slot = width / data.length;
                    const barW = Math.max(2, Math.min(26, slot - 3));
                    // Baseline
                    ctx.strokeStyle = Colors.outline;
                    ctx.lineWidth = 1;
                    ctx.beginPath();
                    ctx.moveTo(0, plotH + 0.5);
                    ctx.lineTo(width, plotH + 0.5);
                    ctx.stroke();
                    if (max === 0) {
                        ctx.fillStyle = Colors.textFaint;
                        ctx.fillText(statsView.timeMode ? "nothing tracked in this range" : "nothing completed in this range", 2, plotH / 2);
                        return ;
                    }
                    // A faint line at the peak gives the bars a scale
                    // instead of leaving them floating.
                    ctx.strokeStyle = Qt.alpha(Colors.outline, 0.6);
                    ctx.beginPath();
                    ctx.moveTo(0, 8.5);
                    ctx.lineTo(width, 8.5);
                    ctx.stroke();
                    ctx.fillStyle = Colors.textFaint;
                    ctx.fillText(statsView.fmtShort(max), 2, 6);
                    // Roughly one label per 44px, so a year of weeks
                    // does not smear into a grey band.
                    const everyN = Math.max(1, Math.ceil(data.length / Math.max(1, Math.floor(width / 44))));
                    for (let i = 0; i < data.length; i++) {
                        const b = data[i];
                        const x = Math.round(i * slot + (slot - barW) / 2);
                        if (b.count === 0) {
                            // An empty bucket is drawn as a sliver
                            // rather than nothing: a chart of mostly
                            // blank space reads as broken, and this
                            // shows the day existed and was empty.
                            ctx.fillStyle = Colors.surface0;
                            ctx.beginPath();
                            ctx.roundedRect(x, plotH - 2, barW, 2, 1, 1);
                            ctx.fill();
                        } else {
                            const h = Math.max(3, Math.round((b.count / max) * (plotH - 12)));
                            ctx.fillStyle = Qt.alpha(statsView.tone, 0.85);
                            ctx.beginPath();
                            ctx.roundedRect(x, plotH - h, barW, h, 3, 3);
                            ctx.fill();
                            // Value on top, when the bars are wide
                            // enough that it will not collide.
                            if (barW >= 14) {
                                ctx.fillStyle = Colors.textFaint;
                                const lbl = statsView.fmtShort(b.count);
                                ctx.fillText(lbl, x + barW / 2 - lbl.length * 2.6, plotH - h - 4);
                            }
                        }
                        if (i % everyN === 0) {
                            ctx.fillStyle = Colors.textFaint;
                            ctx.fillText(b.label, x, height - 3);
                        }
                    }
                }
            }

        }

        // Where the time went: one row per timer, biggest first.
        Column {
            visible: statsView.timeMode && statsView.timers.length > 0
            width: col.width
            spacing: 4

            Text {
                text: "TIMERS"
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 9
                font.letterSpacing: 1
                color: Colors.textFaint
            }

            Repeater {
                model: statsView.timers

                Item {
                    id: timerRow

                    required property var modelData
                    readonly property var task: statsView.taskForTimer(modelData.label)
                    readonly property real share: statsView.timers.length > 0 ? modelData.minutes / statsView.timers[0].minutes : 0

                    width: col.width
                    height: 22

                    Rectangle {
                        id: tDot

                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        width: 8
                        height: 8
                        radius: 4
                        color: timerRow.modelData.cat === "uncategorized" ? Colors.textFaint : statsView.catColorOf(timerRow.modelData.cat)
                    }

                    Text {
                        id: tName

                        anchors.left: tDot.right
                        anchors.leftMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 150
                        text: timerRow.modelData.label
                        elide: Text.ElideRight
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Colors.textMain
                    }

                    Text {
                        anchors.left: tName.right
                        anchors.leftMargin: 6
                        anchors.right: tBar.left
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        text: timerRow.task ? timerRow.task.text + (timerRow.task.done ? "  ✓" : "") : ""
                        elide: Text.ElideRight
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 10
                        color: Colors.textFaint
                    }

                    Rectangle {
                        id: tBar

                        anchors.right: tVal.left
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        width: 160
                        height: 6
                        radius: 3
                        color: Colors.surface0

                        Rectangle {
                            width: Math.max(3, parent.width * timerRow.share)
                            height: parent.height
                            radius: 3
                            color: Qt.alpha(statsView.tone, 0.85)
                        }

                    }

                    Text {
                        id: tVal

                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: 62
                        horizontalAlignment: Text.AlignRight
                        text: Parse.fmtMinutes(timerRow.modelData.minutes)
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: 11
                        color: Colors.textMain
                    }

                }

            }

        }

        Text {
            visible: statsView.timeMode && !statsView.store.timewOk
            width: col.width
            text: "timew was not found, so there is no time to show."
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 11
            color: Colors.warn
        }

        Text {
            visible: statsView.agg.total === 0 && !(statsView.timeMode && !statsView.store.timewOk)
            width: col.width
            text: statsView.timeMode ? "Nothing tracked in this range." : "Nothing completed in this range."
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: 11
            color: Colors.textFaint
        }

    }

    // Inline components have to be declared at the top level of the
    // file's root object -- nested inside a Row this silently fails to
    // load the whole file.
    component Stat: Rectangle {
        id: statBox

        property string value: ""
        property string caption: ""

        width: (statsView.width - 24) / 4
        height: 52
        radius: 10
        color: Colors.surface0

        Column {
            anchors.centerIn: parent
            spacing: 2

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: statBox.value
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 17
                font.weight: Font.DemiBold
                color: Colors.textMain
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: statBox.caption
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: 9
                color: Colors.textFaint
            }

        }

    }

}
