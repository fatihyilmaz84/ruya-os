#pragma once

#include <QByteArray>
#include <QVariant>

#include <memory>

// A file a reply of the door carries (an `h` of the contract): open while the object lives, closed by its end, so
// whoever drops a reply drops its files, on every path. In a value list it is a std::shared_ptr<DoorFile>.
class DoorFile
{
public:
    DoorFile() = default;
    virtual ~DoorFile() = default;
    DoorFile(const DoorFile &) = delete;
    DoorFile &operator=(const DoorFile &) = delete;

    // At most `most` bytes from the file's start; empty when it cannot be read. Reads from the disk: never on the
    // GUI thread.
    virtual QByteArray read(qint64 most) = 0;
    // The picture format the contract promises for it (QImageReader's name). The mock's pictures are PNG: a
    // developer's Qt may have no WebP plugin.
    virtual QByteArray format() const { return QByteArrayLiteral("webp"); }
};

using DoorFilePtr = std::shared_ptr<DoorFile>;
