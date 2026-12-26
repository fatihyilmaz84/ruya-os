import QtQuick

// A press of this moment is not meant for what has the focus now. The owner calls `restart()` when that begins, and takes the
// press without acting while this is `running`.
//
// A list whose focused row went, by the player's own press or by itself, and handed the focus on (the Hub's rows, the bell's page):
// it is about A alone, and the list calls `stop()` on Up or Down, as the player has then chosen a row.
// A question that comes up by itself (TrialConfirm, the card of a pulled drive): from each time it is shown, a second.
Timer {
    interval: 500
}
