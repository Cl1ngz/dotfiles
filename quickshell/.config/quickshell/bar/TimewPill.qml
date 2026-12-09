import QtQuick
import Quickshell
import qs

// The running timewarrior timer: its name and how long it has run.
// Only there while something is tracked.
//
//   left click    stop
//   right click   open the tasker
Pill {
    id: timewPill

    visible: Timew.active
    icon: ""
    label: Timew.label + "  " + Timew.clock
    tint: Colors.accent
    onClicked: (button) => {
        if (button === Qt.RightButton)
            Quickshell.execDetached(["sh", "-c", 'qs -p "$HOME/.config/quickshell/tasks.qml"']);
        else
            Timew.stop();
    }
}
