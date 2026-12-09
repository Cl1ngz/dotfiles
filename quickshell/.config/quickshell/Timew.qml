pragma Singleton

import "tasks/Parse.js" as Parse
import QtQuick
import Quickshell
import Quickshell.Io

// What timewarrior is tracking right now, for the bar.
//
// Polled every 20 s, which catches timers started or stopped from a
// terminal, and refreshed at once when the tasker or the idle script
// changes something:
//   qs -p ~/.config/quickshell/bar.qml ipc call timew refresh
Singleton {
    id: timew

    property bool active: false
    property string label: ""
    property double start: 0
    property double now: Date.now()
    readonly property string clock: active ? Parse.fmtClock(now - start) : ""

    function refresh() {
        poll.running = false;
        poll.running = true;
    }

    function stop() {
        stopProc.running = true;
    }

    // Starts tracking again with the last tags: after the idle script
    // stopped it, this is the one-click way back.
    function resume() {
        continueProc.running = true;
    }

    Process {
        id: poll

        running: true
        command: ["sh", "-c", 'command -v timew >/dev/null 2>&1 || exit 0; [ "$(timew get dom.active 2>/dev/null)" = 1 ] && timew get dom.active.json 2>/dev/null; true']

        stdout: StdioCollector {
            onStreamFinished: {
                const t = text.trim();
                let j = null;
                try {
                    j = t === "" ? null : JSON.parse(t);
                } catch (e) {
                    j = null;
                }
                const start = j ? Parse.parseTimewDate(j.start) : null;
                if (start === null) {
                    timew.active = false;
                    timew.label = "";
                    return ;
                }
                timew.start = start;
                timew.label = (j.tags || []).filter((x) => {
                    return ("" + x).charAt(0) !== "@";
                }).join(", ") || "untagged";
                timew.now = Date.now();
                timew.active = true;
            }
        }

    }

    Process {
        id: stopProc

        command: ["timew", "stop", ":quiet"]
        onExited: timew.refresh()
    }

    Process {
        id: continueProc

        command: ["timew", "continue", ":quiet"]
        onExited: timew.refresh()
    }

    Timer {
        interval: 20000
        repeat: true
        running: true
        onTriggered: timew.refresh()
    }

    // The clock moves by the minute.
    Timer {
        interval: 15000
        repeat: true
        running: timew.active
        onTriggered: timew.now = Date.now()
    }

    IpcHandler {
        function refresh(): void {
            timew.refresh();
        }

        target: "timew"
    }

}
