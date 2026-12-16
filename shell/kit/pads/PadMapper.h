#pragma once

#include <QList>

#include <array>
#include <vector>

// One pad's evdev events turned into the console's navigation keys (RUY-410, ADR-015 A3.3): the copy of
// ruya-inputd's Phase 0 table (services/ruya-inputd/src/mapping.rs, 06 section 8) that the shell's
// emergency reader uses, and a first-party app's pad reader will. Kit-private C++ (the RuyaKitPads
// library, shell/kit/CMakeLists.txt): no QML type, not RuyaKit's API. Free of the kernel's headers (the
// codes are plain numbers), so it is tested on any host (shell/kit/tests/tst_kitpads.cpp).
//   D-pad (hat axes or the BTN_DPAD buttons) and left stick  Up Down Left Right
//   south (A)  Return    east (B)  Escape    start  Menu    guide  HomePage
//   left shoulder (LB)  PageUp    right shoulder (RB)  PageDown
// The stick presses at 60 % of its half range and lets go below 35 %, so it does not chatter at
// the edge. A key several sources hold (the hat and the stick both say Down) goes down once and up
// when the last source lets go. A button released that was never seen pressed (the pad was opened
// with it held) holds nothing and takes nothing away; a button's release lets go of the key its press
// gave, so a change of the confirm button while it is held leaves no key down (as mapping.rs's Mapper).
// An app's reader (RUY-1788) sets two things the shell's never changes: which of south and east
// confirms (seat 1's resolved button from ui.json; the other goes back), and no Guide (BTN_MODE gives
// nothing: Guide in an app is the shell's, ruya-inputd sends it as KEY_HOMEPAGE).
class PadMapper
{
public:
    struct KeyEvent
    {
        int key;      // Qt::Key
        bool pressed;
    };

    // The button that confirms (Return); the other of south and east goes back (Escape).
    enum class Confirm { South, East };

    // The kernel's numbers (linux/input-event-codes.h).
    static constexpr int EvKey = 0x01;
    static constexpr int EvAbs = 0x03;
    static constexpr int AbsX = 0x00;
    static constexpr int AbsY = 0x01;
    static constexpr int AbsHat0X = 0x10;
    static constexpr int AbsHat0Y = 0x11;
    static constexpr int BtnSouth = 0x130;
    static constexpr int BtnEast = 0x131;
    static constexpr int BtnTl = 0x136;
    static constexpr int BtnTr = 0x137;
    static constexpr int BtnStart = 0x13b;
    static constexpr int BtnMode = 0x13c;
    static constexpr int BtnDpadUp = 0x220;
    static constexpr int BtnDpadDown = 0x221;
    static constexpr int BtnDpadLeft = 0x222;
    static constexpr int BtnDpadRight = 0x223;

    // Every button and axis the table reads: what a reader reads again after the kernel dropped
    // events (PadDevices::resync), so the list cannot fall behind the table.
    static constexpr std::array<int, 10> Buttons{ { BtnSouth, BtnEast, BtnStart, BtnMode, BtnTl, BtnTr, BtnDpadUp,
                                                    BtnDpadDown, BtnDpadLeft, BtnDpadRight } };
    static constexpr std::array<int, 4> Axes{ { AbsX, AbsY, AbsHat0X, AbsHat0Y } };

    // The raw range of an axis (EVIOCGABS); until set a stick axis is taken as -32768..32767.
    void setAxisRange(int code, int minimum, int maximum);
    // South by default. Takes effect at the next press; a held button lets go of the key it pressed.
    void setConfirm(Confirm confirm) { m_confirm = confirm; }
    Confirm confirm() const { return m_confirm; }
    // True by default (BTN_MODE gives HomePage); false: BTN_MODE gives nothing.
    void setGuide(bool guide) { m_guide = guide; }
    bool guide() const { return m_guide; }
    // One evdev event (type EV_KEY or EV_ABS) as key transitions, in order. Other events and key
    // repeats (value 2) give none.
    std::vector<KeyEvent> handle(int type, int code, int value);
    // The pad is gone: a release for every key it holds, then it holds nothing.
    std::vector<KeyEvent> releaseEverything();
    // The Qt keys held now, in the table's order.
    QList<int> heldKeys() const;

private:
    enum Nav { Up, Down, Left, Right, Accept, Back, Menu, Guide, PrevTab, NextTab, NavCount };

    void press(Nav key, std::vector<KeyEvent> &out);
    void release(Nav key, std::vector<KeyEvent> &out);
    void move(int &slot, int to, std::vector<KeyEvent> &out);
    int navOf(int code) const;
    void hat(int axis, int value, std::vector<KeyEvent> &out);
    void stick(int axis, int value, std::vector<KeyEvent> &out);

    using ButtonSlots = std::array<int, Buttons.size()>;
    // Every button's slot empty.
    static ButtonSlots released()
    {
        ButtonSlots none;
        none.fill(-1);
        return none;
    }

    // The key each source holds now, -1 for none; a button's slot is its place in Buttons.
    std::array<int, 2> m_hat{ { -1, -1 } };
    std::array<int, 2> m_stick{ { -1, -1 } };
    ButtonSlots m_buttons = released();
    std::array<int, NavCount> m_held{};
    std::array<int, 2> m_min{ { -32768, -32768 } };
    std::array<int, 2> m_max{ { 32767, 32767 } };
    Confirm m_confirm = Confirm::South;
    bool m_guide = true;
};
