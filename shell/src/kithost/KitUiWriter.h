#pragma once

#include <QByteArray>
#include <QHash>
#include <QObject>
#include <QPointer>
#include <QQmlEngine>
#include <QQmlParserStatus>
#include <QSet>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>

#include "UiJson.h"
#include "UserAcl.h"

class Audio;
class DeviceSettings;
class Input;
class InputSource;
class ThemeSource;

// The file-system steps KitUiWriter takes, one call each, so a test can record their order and keep the
// files in a temporary folder (the host has neither the profile users nor ACLs). The shell's own is the
// platform's (KitUiWriter.cpp, Linux only; elsewhere a writer has none and writes nothing): no step
// ever follows a symbolic link.
class KitUiFs : public QObject
{
    Q_OBJECT
    QML_ANONYMOUS

public:
    using QObject::QObject;

    // The uid of a Unix user, or -1.
    virtual qint64 uidOf(const QString &user) = 0;
    // Makes `path` a folder (mode 0700 when new); true when it is then a folder owned by this process.
    virtual bool makeDir(const QString &path) = 0;
    // True when `path` is a folder (not a link) owned by this process.
    virtual bool ownDir(const QString &path) = 0;
    // The names of the folders in `path` (links and files left out).
    virtual QStringList dirsIn(const QString &path) = 0;
    virtual bool setMode(const QString &path, int mode) = 0;
    virtual bool setAcl(const QString &path, UserAcl::Kind kind, const QByteArray &xattr) = 0;
    // Writes `bytes` to a new file `path` (mode 0640; a file or link already there is replaced, never
    // followed).
    virtual bool writeNew(const QString &path, const QByteArray &bytes) = 0;
    // Renames `from` over `to` in one step.
    virtual bool rename(const QString &from, const QString &to) = 0;
    // Removes the file or link `path` (never what a link points to); true when it is gone.
    virtual bool remove(const QString &path) = 0;
    // Removes the empty folder `path`.
    virtual bool removeDir(const QString &path) = 0;
};

// The shell's half of the kit's ThemeSource outside the shell (ADR-015 A2.3, A3.2; Kit-3a, RUY-1782): it
// writes `<directory>/<user>/ui.json` (docs/specs/schemas/ui-v1.json) for every profile user it is given,
// from the values the shell's own kit adapters hold: ThemeSource (theme, tier with the thermal limit,
// uiScale, reducedMotion, safeArea, language), InputSource (confirmButton, padFamily), Input (pad1Confirm:
// the button that confirms on seat 1's pad, RUY-1788), DeviceSettings (soundTheme) and Audio (uiSoundGain,
// Audio.uiSoundGain, the "UI sounds" channel as SoundPlayer applies it). An app's kit
// (Kit-3b) reads it through `--filesystem=/run/ruya-ui:ro`. The fields are one table in document().
//
// Per user ("ruya-<id>", a plain name with a uid that is neither root nor the shell's): a folder of the
// shell, made 0700, then 0750 with the access ACL user:<user>:r-x and the same default ACL (so ui.json
// inherits user:<user>:r--); nobody else gets anything. Each write goes to `.ui.json.tmp` in that folder
// and is renamed over `ui.json`, so a reader never sees a partial file (the dot keeps the kit's directory
// watch off it). A folder of a user no longer listed (or left from an earlier run) is closed (0700) first,
// then emptied and removed: no stale access. The directory holds these folders and nothing else (A15 g).
//
// A change of any value or of the user list is written once, `DebounceMs` later, off the change's own
// call path; only the users whose file differs from the new document are written. A failed file write
// leaves that user's last good ui.json in place (the rename is the only step that replaces it), a failed
// folder step leaves no folder; either is tried again by the next write, which any later change of a value,
// of the user list, of the directory or of the file system starts: no timer retries it (a full disk would spin).
class KitUiWriter : public QObject, public QQmlParserStatus
{
    Q_OBJECT
    QML_ELEMENT
    Q_INTERFACES(QQmlParserStatus)

    // Where the per-user folders are: the compositor unit's RuntimeDirectory.
    Q_PROPERTY(QString directory READ directory WRITE setDirectory NOTIFY directoryChanged)
    // The profile users, as Compositor.qml lists them (AppGate.unixUser of each profile).
    Q_PROPERTY(QStringList users READ users WRITE setUsers NOTIFY usersChanged)
    // The file system it writes through: the platform's (a child of the writer) unless a test gives its own.
    Q_PROPERTY(KitUiFs *fs READ fs WRITE setFs NOTIFY fsChanged)
    // True from a change until its write (DebounceMs later).
    Q_PROPERTY(bool pending READ pending NOTIFY pendingChanged)

public:
    static constexpr int DebounceMs = 50;
    // The file's names and version are the kit's (UiJson.h), which its reader uses too.
    static constexpr int Version = RuyaKit::UiJson::Version;
    static inline const QString FileName = QString::fromLatin1(RuyaKit::UiJson::FileName);
    static inline const QString TempName = QString::fromLatin1(RuyaKit::UiJson::TempName);

    explicit KitUiWriter(QObject *parent = nullptr);

    QString directory() const { return m_directory; }
    void setDirectory(const QString &directory);
    QStringList users() const { return m_users; }
    void setUsers(const QStringList &users);
    KitUiFs *fs() const { return m_fs; }
    void setFs(KitUiFs *fs);
    bool pending() const { return m_timer.isActive(); }

    // The ui.json of the current values (ui-v1): compact JSON, keys sorted.
    QByteArray document() const;
    // pad1Confirm from Input: the button that confirms ("south" | "east") on seat 1's pad (the player of
    // slot 1 in `players`, its family from `devices`, its Confirm mode from `confirmButtons`, "family" when
    // it has none), by InputSource::acceptPositionOf; "" when seat 1 has no pad (a keyboard sign-in, or
    // nobody signed in): then no ruya-input/pad1 exists and nothing on a pad confirms.
    static QString pad1Confirm(const QVariantList &players, const QVariantList &devices,
                               const QVariantMap &confirmButtons);

    void classBegin() override {}
    void componentComplete() override;

signals:
    void directoryChanged();
    void usersChanged();
    void fsChanged();
    void pendingChanged();

private:
    void schedule();
    void write();
    bool open(const QString &user);
    void close(const QString &user);
    bool writeFile(const QString &user, const QByteArray &bytes);
    QString folderOf(const QString &user) const;

    QString m_directory = QString::fromLatin1(RuyaKit::UiJson::Directory);
    QStringList m_users;
    QPointer<KitUiFs> m_fs;
    QPointer<ThemeSource> m_theme;
    QPointer<InputSource> m_input;
    QPointer<DeviceSettings> m_settings;
    QPointer<Audio> m_audio;
    QPointer<Input> m_seats;   // the shell's Input: seat 1's pad and its Confirm mode
    QTimer m_timer;
    bool m_complete = false;
    QSet<QString> m_open;                 // the users whose folder is ready this run
    QHash<QString, QByteArray> m_written; // user -> the document its ui.json holds
};
