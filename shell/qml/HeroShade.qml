import QtQuick
import RuyaShell

// The shade that Home's artwork and the launch splash have in common (04 §5.7 "Shade on the artwork", RUY-2228): the left
// scrim for the words and the bottom fade. The text bed over it is each screen's own (HomeBed, LaunchSplash), as it lies at
// that screen's words. The numbers are `ThemeMath.homeArt`'s; ThemeMath.homeShaded is the sum of all three, for the
// contrast gate. It fills the artwork.
Item {
    Rectangle {
        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
        width: parent.width * ThemeMath.homeArt.scrimClear
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Theme.heroScrim }
            GradientStop { position: 1.0; color: Theme.heroScrimClear }
        }
    }
    Rectangle {
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        height: parent.height * (1 - ThemeMath.homeArt.fadeFrom)
        gradient: Gradient {
            GradientStop { position: 0.0; color: Theme.artCaptionFadeClear }
            GradientStop { position: 1.0; color: Theme.artCaptionFade }
        }
    }
}
