import QtQuick

// A modal layer (T-272): full screen, above the pages. It offers the L0 layer (`glassSource`) that
// the glass sheets of picker modals blur: GlassSheet finds it by walking up its parents. In RuyaKit
// (RUY-1404) because GlassSheet needs the type; the shell's is `modalLayer` in Shell.qml.
Item {
    property Item glassSource: null
    // Something covers the pages (the shell: the Hub or "Who's playing?" is open): a trailer in a
    // viewer pauses (RUY-802).
    property bool covered: false
}
