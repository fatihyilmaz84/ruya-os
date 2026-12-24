#pragma once

#include <QObject>
#include <QPointer>
#include <QElapsedTimer>
#include <QHash>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>

// Decides in C++ which keys the shell keeps when an app item has the focus (ADR-002/003).
// An event filter on the window sees a key before the focused item does. While `appItem` or an
// item inside it has active focus, the Guide keys are taken here and reported as signals, so the app never sees
// them; every other key is left alone and reaches the app by normal focus delivery. The volume
// keys are application shortcuts (Shell.qml) and are matched before any key event.
// With no app focused (home, pages, overlays) every key goes to the focused item, but Guide is taken
// first there too while `takeGuide` is on. While `captureKeys` is on, neither the app nor the
// shell's own items get a key (below).
class KeyRouter : public QObject
{
    Q_OBJECT
    QML_ELEMENT

    Q_PROPERTY(QQuickWindow *window READ window WRITE setWindow NOTIFY windowChanged)
    Q_PROPERTY(QQuickItem *appItem READ appItem WRITE setAppItem NOTIFY appItemChanged)
    // While true (the screen saver or the dark screen is up, T-202) every key, mouse, touch and
    // wheel event is reported through activity() and then eaten: nothing below sees the press that
    // wakes the console, nor its release.
    Q_PROPERTY(bool swallowInput READ swallowInput WRITE setSwallowInput NOTIFY swallowInputChanged)
    // While true the Guide keys are reported as signals whatever has the focus, a dialog that takes
    // every key included (02 §1.4b: the power card opens over it). Off where something has its own use
    // for Guide or none may act.
    Q_PROPERTY(bool takeGuide READ takeGuide WRITE setTakeGuide NOTIFY takeGuideChanged)
    // While true (Guide is held, 02 §1.4b) the Guide keys are reported as signals whatever has the
    // focus, and every other key press is eaten with its repeats and its release, also when that
    // release comes after the capture. The release of a key that was down before the capture passes:
    // who saw the press must see the end of it.
    Q_PROPERTY(bool captureKeys READ captureKeys WRITE setCaptureKeys NOTIFY captureKeysChanged)

public:
    explicit KeyRouter(QObject *parent = nullptr);

    QQuickWindow *window() const { return m_window; }
    void setWindow(QQuickWindow *window);
    QQuickItem *appItem() const { return m_appItem; }
    void setAppItem(QQuickItem *item);
    bool swallowInput() const { return m_swallowInput; }
    void setSwallowInput(bool swallow);
    bool takeGuide() const { return m_takeGuide; }
    void setTakeGuide(bool take);
    bool captureKeys() const { return m_captureKeys; }
    void setCaptureKeys(bool capture);

    // The one place that says which keys are the Guide button. The controller's Guide arrives
    // as HomePage (ruya-inputd); on a keyboard it is Super, left or right (Qt reports the
    // Windows key as Meta on the Windows host). Menu is the context-menu key, not Guide.
    Q_INVOKABLE static bool isGuideKey(int key);

    // A key the shell makes itself (the emergency pad reader, RUY-410): sent to the window like a
    // keyboard's, so the filter below, the idle rule and the screen saver's swallow see it. With an
    // app focused only the Guide key is taken (as for a real keyboard); every other key is dropped,
    // so the reader never feeds an app.
    Q_INVOKABLE void injectKey(int key, bool pressed);

    bool eventFilter(QObject *watched, QEvent *event) override;

signals:
    void windowChanged();
    void appItemChanged();
    void swallowInputChanged();
    void takeGuideChanged();
    void captureKeysChanged();
    // A Guide key taken from the focused app, by `takeGuide` or during the capture (press, or release; `autoRepeat`
    // for held keys).
    void guidePressed(int key, bool autoRepeat);
    void guideReleased(int key, bool autoRepeat);
    // Any key, mouse or touch input reached the window (for the idle rule of the update service;
    // the receiver limits how often it acts on it).
    void activity();

private:
    bool appHasFocus() const;

    QPointer<QQuickWindow> m_window;
    QPointer<QQuickItem> m_appItem;
    bool m_swallowInput = false;
    bool m_takeGuide = false;
    bool m_captureKeys = false;
    // Keys and mouse buttons whose press was eaten: their release is eaten too.
    QHash<int, qint64> m_eatenKeys; // key -> when it was last eaten (ms on m_clock)
    QElapsedTimer m_clock;
    bool m_eatenMouse = false;
};
