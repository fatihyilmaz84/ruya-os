#pragma once

#include "RuyaAppHostGlobal.h"

#include <QByteArray>
#include <QFileSystemWatcher>
#include <QJsonObject>
#include <QObject>
#include <QString>
#include <QStringList>

// The app host's reader of ui.json (ADR-015 A2.3, A4; RUY-1783): the console's settings the shell writes
// for this app's own user, `<directory>/<user>/ui.json` (docs/specs/schemas/ui-v1.json; the writer is the
// shell's KitUiWriter). It watches that one folder, not the file (the writer replaces the file by a rename,
// which ends a watch on the file), and reads `ui.json` at each change of the folder; the writer's temporary
// file (.ui.json.tmp) is never read. It never lists or watches `<directory>` itself, and never reads another
// user's folder: the folder is the app's own user name, a plain path component, or there is none.
//
// `values()` is the last good document: a JSON object whose `version` is 1 (RuyaKit::UiJson::Version). A file
// that is missing, unreadable, larger than MaxBytes, not such an object or of another version changes nothing:
// before the first good one every provider keeps the kit's defaults, after it the last good values stay. Each
// provider takes its own fields from it (a field it does not know is ignored, a missing one is its default)
// and clamps them where they land (ThemeSource's setters). One reader per process, shared by the hooks
// RuyaAppHost::install() sets.
//
// If the folder does not exist when the reader starts (the shell has not written it), nothing is watched and
// the defaults stay: the reader never watches the parent to wait for it (the parent is the shell's, 0711).
//
// Experimental (ADR-022): internal to the app host until the app template (RUY-111) publishes it.
class RUYAAPPHOST_EXPORT KitUiReader : public QObject
{
    Q_OBJECT

public:
    // A sane bound on the file: the writer's is a few hundred bytes.
    static constexpr qint64 MaxBytes = 64 * 1024;

    // `directory`: where the per-user folders are (the console's is RuyaKit::UiJson::Directory); `user`: the
    // folder's name, the app's own user (ownUser()). Reads the file once, at once.
    KitUiReader(const QString &directory, const QString &user, QObject *parent = nullptr);

    // The name of the user this process runs as: getpwuid(getuid()). In a Flatpak sandbox flatpak writes the
    // /etc/passwd the app sees with the running user's own entry, so this is the profile user ("ruya-<id>"),
    // the name the shell gives the folder. "" when there is none, and off Unix.
    static QString ownUser();

    // `<directory>/<user>`, or "" when `user` is not a plain path component (empty, starting with a dot, or
    // holding a slash, a backslash or a NUL).
    QString folder() const { return m_folder; }
    // The paths the reader watches: the folder, or nothing.
    QStringList watched() const;
    QJsonObject values() const { return m_values; }
    // What the last read found: "" (nothing read: no folder), "read" (a good document), "missing" (no
    // readable ui.json), "too large", "malformed" (not a JSON object) or "other version". Logged at each change.
    QString state() const { return QString::fromLatin1(m_state); }

signals:
    // values() changed.
    void changed();

private:
    void reload();
    void note(const char *state);   // sets the state; logs it when it changed

    QString m_folder;
    QFileSystemWatcher m_watcher;
    QJsonObject m_values;
    QByteArray m_bytes;       // the file as last read: an event that leaves it unchanged reads no further
    const char *m_state = ""; // the last state logged (one line per change of state)
};
