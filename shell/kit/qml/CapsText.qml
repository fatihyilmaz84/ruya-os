pragma Singleton
import QtQuick
import RuyaKit

// Text in capitals, in the UI language (RUY-804): Turkish has a dotted and a dotless I, so
// "risk" is "RİSK" and "ışık" is "IŞIK"; a font's AllUppercase (and JS toUpperCase) ignores that.
// The one owner of caps text: badges, headings, eyebrows and avatar initials use it; none sets
// font capitalization or uses JavaScript's locale-blind upper-casing (lint-tokens refuses both;
// `// token-ok:` for an id).
//
// A product or brand name that is not translated (a system's name, a region) is no word of the UI language: it is
// upper-cased without its rules (`properName`), or Turkish would write "PLAYSTATİON". A person's name is not this: the
// monogram of "ilker" is "İ".
//
// `upper` reads `language`, so a binding that calls it is evaluated again when the UI language changes.
QtObject {
    readonly property string language: ThemeSource.language

    function upper(text, properName) {
        return properName ? text.toUpperCase() : text.toLocaleUpperCase(language)      // token-ok: the one owner of caps
    }

    // The first letter in capitals, for an avatar monogram: "ilker" gives "İ" in Turkish. A whole
    // code point: half an emoji would draw as a box.
    function initial(name) {
        const text = String(name ?? "")
        return text.length > 0 ? upper(String.fromCodePoint(text.codePointAt(0))) : ""
    }
}
