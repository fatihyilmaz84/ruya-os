#include "MockHomeLayout.h"

#include "AppId.h"

#include <QRegularExpression>

#include <algorithm>

namespace {
constexpr int MaxItems = 1024; // as Library1: pins, and hidden items

const QString Ok = QStringLiteral("ok");
const QString Unknown = QStringLiteral("unknown");
const QString Invalid = QStringLiteral("invalid");

// The item id grammar of ruya-ids (parse_item).
bool validItem(const QString &item)
{
    static const QRegularExpression id(
        QRegularExpression::anchoredPattern(QStringLiteral("flatpak:.+|steam:[0-9]{1,10}|rom:[0-9a-f]{32}")));
    return id.match(item).hasMatch();
}

// The row id grammar of Library1.
bool validRow(const QString &row)
{
    const QString app = QStringLiteral("app:");
    return row == QLatin1String("continue") || row == QLatin1String("pinned") || row == QLatin1String("added")
        || (row.startsWith(app) && validAppId(row.mid(app.size())));
}

// Whether entry is item or an installation of the same game.
bool sameGame(const QString &entry, const QString &item, const MockHomeLayout::Holders &holders)
{
    const auto a = holders.constFind(entry);
    const auto b = holders.constFind(item);
    return entry == item || (a != holders.cend() && b != holders.cend() && a->game == b->game);
}

// Takes every entry of item's game out of list, and answers them.
QStringList take(QStringList &list, const QString &item, const MockHomeLayout::Holders &holders)
{
    QStringList taken;
    QStringList kept;
    for (const QString &entry : std::as_const(list))
        (sameGame(entry, item, holders) ? taken : kept).append(entry);
    list = kept;
    return taken;
}

QStringList served(const QStringList &list, const MockHomeLayout::Holders &holders)
{
    QStringList out;
    for (const QString &entry : list) {
        if (holders.contains(entry))
            out.append(holders.value(entry).game);
    }
    out.removeDuplicates();
    return out;
}

} // namespace

LibraryHome MockHomeLayout::home(const Holders &holders) const
{
    LibraryHome h;
    h.rows = m_rows;
    h.pinned = served(m_pinned, holders);
    h.hidden = served(m_hidden, holders);
    return h;
}

void MockHomeLayout::settle(const Holders &holders)
{
    for (QStringList *list : {&m_pinned, &m_hidden}) {
        QStringList kept;
        for (const QString &entry : std::as_const(*list)) {
            const auto holder = holders.constFind(entry);
            if (holder != holders.cend())
                kept.append(holder->listed ? entry : holder->preferred);
        }
        kept.removeDuplicates(); // only a move makes two entries the same
        *list = kept;
    }
}

int MockHomeLayout::rowAt(const QString &row, QString *status) const
{
    const auto at = std::find_if(m_rows.cbegin(), m_rows.cend(), [&](const LibraryHomeRow &r) { return r.id == row; });
    *status = at != m_rows.cend() ? Ok : validRow(row) ? Unknown : Invalid;
    return at != m_rows.cend() ? int(at - m_rows.cbegin()) : -1;
}

QString MockHomeLayout::setRowHidden(const QString &row, bool hidden)
{
    QString status;
    const int at = rowAt(row, &status);
    if (at >= 0)
        m_rows[at].hidden = hidden;
    return status;
}

QString MockHomeLayout::moveRow(const QString &row, uint index)
{
    QString status;
    const int at = rowAt(row, &status);
    if (at >= 0)
        m_rows.move(at, int(std::min<uint>(index, uint(m_rows.size() - 1))));
    return status;
}

QString MockHomeLayout::add(QStringList &list, const QString &item, const Holders &holders)
{
    if (!validItem(item))
        return Invalid;
    if (!holders.value(item).listed)
        return Unknown;
    if (std::any_of(list.cbegin(), list.cend(), [&](const QString &e) { return sameGame(e, item, holders); }))
        return Ok;
    if (list.size() >= MaxItems)
        return QStringLiteral("failed");
    list.append(item);
    return Ok;
}

QString MockHomeLayout::unpin(const QString &item, const Holders &holders)
{
    if (!validItem(item))
        return Invalid;
    return take(m_pinned, item, holders).isEmpty() ? Unknown : Ok;
}

QString MockHomeLayout::movePin(const QString &item, uint index, const Holders &holders)
{
    if (!validItem(item))
        return Invalid;
    // index counts the games GetHome serves; every entry of the game goes beside the game that has that place now.
    const QStringList shown = served(m_pinned, holders);
    const int from = int(shown.indexOf(holders.value(item).game));
    if (from < 0)
        return Unknown;
    const int to = int(std::min<uint>(index, uint(shown.size() - 1)));
    if (to == from)
        return Ok;
    const QStringList moved = take(m_pinned, item, holders);
    const auto beside = std::find_if(m_pinned.cbegin(), m_pinned.cend(),
                                     [&](const QString &e) { return holders.value(e).game == shown.at(to); });
    const qsizetype at = beside - m_pinned.cbegin() + (to > from ? 1 : 0);
    m_pinned = m_pinned.first(at) + moved + m_pinned.sliced(at);
    return Ok;
}

QString MockHomeLayout::setItemHidden(const QString &item, bool hidden, const Holders &holders)
{
    if (hidden)
        return add(m_hidden, item, holders);
    if (!validItem(item))
        return Invalid;
    return !take(m_hidden, item, holders).isEmpty() || holders.contains(item) ? Ok : Unknown;
}
