pragma Singleton
import QtQuick

// The shell's one rule for matching what the player typed in a search (T-295, RUY-1766): the time zone chooser's
// cities and the ROM access picker's games.
QtObject {
    // Lower case, no accents, Turkish dotless i as i, "_" as a space: "İstanbul" and "istanbul" match,
    // "Zürich" and "zurich" too. NFD splits an accent off its letter; the combining marks go.
    function normalize(text) {
        let out = ""
        for (const ch of (text ?? "").normalize("NFD")) {
            const code = ch.codePointAt(0)
            if (code >= 0x300 && code <= 0x36f)
                continue                    // a combining accent
            out += code === 0x131 ? "i" : ch    // the Turkish dotless i
        }
        return out.toLowerCase().split("_").join(" ").trim()
    }

    // `text` holds the query (already normalized) somewhere.
    function contains(text, normalizedQuery) {
        return normalize(text).indexOf(normalizedQuery) >= 0
    }
}
