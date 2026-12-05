#pragma once

// Private to the RuyaKit library: not installed, not included by a host. The hooks a host fills through
// RuyaKit::setThemeProvider(), setSoundProvider() and setInputProvider() (RuyaKit.h), one per adapter
// singleton (ThemeSource, Sfx, InputSource), and the one way each adapter's create() asks them; and the
// art fetchers of RuyaKit::setArtFetcher(), by scheme, which ArtPalette asks.

#include "RuyaKit.h"

#include <QHash>
#include <QQmlEngine>
#include <QString>
#include <QtGlobal>

#include <functional>

namespace RuyaKit::Hooks {

// The art fetchers by lower-case URL scheme, one registry per process (GUI thread only).
inline QHash<QString, ArtFetcher> &artFetchers()
{
    static QHash<QString, ArtFetcher> fetchers;
    return fetchers;
}

// One provider per adapter type and process: the host registers it before its first engine.
template <typename T>
std::function<T *(QQmlEngine *)> &provider()
{
    static std::function<T *(QQmlEngine *)> p;
    return p;
}

// The engine's instance of an adapter: the host's subclass when a provider is registered, else
// `makeDefault()`, the kit's own type with its defaults (the adapter's create() passes it in, since only
// the class itself reaches its protected constructor).
template <typename T, typename MakeDefault>
T *create(QQmlEngine *engine, const char *what, MakeDefault makeDefault)
{
    if (const auto &p = provider<T>()) {
        if (T *fromHost = p(engine))
            return fromHost;
        qWarning("RuyaKit: the %s provider returned nothing; using the defaults", what);
    }
    return makeDefault();
}

}
