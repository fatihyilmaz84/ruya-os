#include "PadMapper.h"

#include <Qt>

#include <algorithm>
#include <cmath>
#include <iterator>

namespace {
constexpr double StickPress = 0.6;
constexpr double StickRelease = 0.35;

// In the order of PadMapper::Nav.
constexpr int KeyOf[] = { Qt::Key_Up,     Qt::Key_Down,   Qt::Key_Left, Qt::Key_Right,    Qt::Key_Return,
                          Qt::Key_Escape, Qt::Key_Menu,   Qt::Key_HomePage, Qt::Key_PageUp, Qt::Key_PageDown };
} // namespace

void PadMapper::setAxisRange(int code, int minimum, int maximum)
{
    if (code != AbsX && code != AbsY)
        return;
    m_min[code] = minimum;
    m_max[code] = maximum;
}

QList<int> PadMapper::heldKeys() const
{
    static_assert(std::size(KeyOf) == NavCount, "one Qt key per navigation key");
    QList<int> out;
    for (int i = 0; i < NavCount; ++i) {
        if (m_held[i] > 0)
            out.append(KeyOf[i]);
    }
    return out;
}

void PadMapper::press(Nav key, std::vector<KeyEvent> &out)
{
    if (++m_held[key] == 1)
        out.push_back({ KeyOf[key], true });
}

void PadMapper::release(Nav key, std::vector<KeyEvent> &out)
{
    if (m_held[key] > 0 && --m_held[key] == 0)
        out.push_back({ KeyOf[key], false });
}

// A source (a hat axis, a stick axis) lets go of the key it held and takes another, if any.
void PadMapper::move(int &slot, int to, std::vector<KeyEvent> &out)
{
    if (slot == to)
        return;
    if (slot >= 0)
        release(static_cast<Nav>(slot), out);
    if (to >= 0)
        press(static_cast<Nav>(to), out);
    slot = to;
}

// The navigation key a button press gives now, -1 for none (not in the table, or Guide turned off).
int PadMapper::navOf(int code) const
{
    switch (code) {
    case BtnSouth: return m_confirm == Confirm::South ? Accept : Back;
    case BtnEast: return m_confirm == Confirm::East ? Accept : Back;
    case BtnStart: return Menu;
    case BtnMode: return m_guide ? Guide : -1;
    case BtnTl: return PrevTab;
    case BtnTr: return NextTab;
    case BtnDpadUp: return Up;
    case BtnDpadDown: return Down;
    case BtnDpadLeft: return Left;
    case BtnDpadRight: return Right;
    default: return -1;
    }
}

void PadMapper::hat(int axis, int value, std::vector<KeyEvent> &out)
{
    const int to = value == 0 ? -1 : axis == 0 ? (value < 0 ? Left : Right) : (value < 0 ? Up : Down);
    move(m_hat[axis], to, out);
}

void PadMapper::stick(int axis, int value, std::vector<KeyEvent> &out)
{
    const double half = (static_cast<double>(m_max[axis]) - m_min[axis]) / 2.0;
    if (half <= 0.0)
        return;
    const double deflection = (value - (m_min[axis] + half)) / half;
    const bool held = m_stick[axis] >= 0;
    int to = -1;
    if (std::fabs(deflection) >= StickPress || (held && std::fabs(deflection) > StickRelease))
        to = axis == 0 ? (deflection < 0 ? Left : Right) : (deflection < 0 ? Up : Down);
    move(m_stick[axis], to, out);
}

std::vector<PadMapper::KeyEvent> PadMapper::handle(int type, int code, int value)
{
    std::vector<KeyEvent> out;
    if (type == EvKey) {
        if (value == 2)
            return out;
        const auto slot = std::find(Buttons.begin(), Buttons.end(), code);
        if (slot == Buttons.end())
            return out;
        int &held = m_buttons[static_cast<size_t>(slot - Buttons.begin())];
        // A press takes the key the table gives now; a repeated press is no second hold (the same key),
        // and a release lets go of what the press took (nothing for a release never seen pressed).
        if (value == 0)
            move(held, -1, out);
        else if (held < 0)
            move(held, navOf(code), out);
    } else if (type == EvAbs) {
        switch (code) {
        case AbsHat0X: hat(0, value, out); break;
        case AbsHat0Y: hat(1, value, out); break;
        case AbsX: stick(0, value, out); break;
        case AbsY: stick(1, value, out); break;
        default: break;
        }
    }
    return out;
}

std::vector<PadMapper::KeyEvent> PadMapper::releaseEverything()
{
    std::vector<KeyEvent> out;
    for (int i = 0; i < NavCount; ++i) {
        if (m_held[i] > 0)
            out.push_back({ KeyOf[i], false });
    }
    m_hat = { { -1, -1 } };
    m_stick = { { -1, -1 } };
    m_buttons = released();
    m_held = {};
    return out;
}
