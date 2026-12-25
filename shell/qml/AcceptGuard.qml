import QtQuick

// The focused row of a list went, by the player's own press or by itself, and handed the focus on: an A of that moment is not
// meant for the row that has it now (the Hub's rows, the bell's page). The list calls `restart()` as the focus moves on, takes
// A without acting while this is `running`, and calls `stop()` on Up or Down: the player has chosen a row.
Timer {
    interval: 500
}
