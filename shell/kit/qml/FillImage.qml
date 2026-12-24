import QtQuick

// A picture that covers an area, its owner's: the one way the kit draws one over a whole screen (AppArt, PictureFade).
//
// - As a rule it is cropped from the middle and smoothed, decoded at `decodeSize` (0x0: the file's size).
// - `pixels`, pixel art (04 §5.16): the smallest whole multiple of the file's pixels that covers the area, counted in device
//   pixels, not smoothed, so every pixel of the file is one sharp square. What is left over is cropped evenly: the item is
//   then larger than the area, and the owner clips. The file's size is not trusted: one longer than the area's longer side
//   is decoded down to it, so no file costs more memory than a square of that side, and the multiple counts what was decoded.
Image {
    id: image

    required property real areaWidth
    required property real areaHeight
    required property real dpr
    property size decodeSize: Qt.size(0, 0)
    property bool pixels: false         // set it before `source`: a change decodes again

    // Device pixels to one of the picture's; 0 until it has loaded. The 0.01 is of a device pixel: an area that is a whole
    // number of them but for rounding.
    readonly property int multiple: pixels && implicitWidth > 0 && implicitHeight > 0
        ? Math.max(1, Math.ceil(Math.max((areaWidth * dpr - 0.01) / implicitWidth, (areaHeight * dpr - 0.01) / implicitHeight))) : 0
    readonly property int longSide: Math.max(1, Math.ceil(Math.max(areaWidth, areaHeight) * dpr))

    // On whole device pixels, or the squares would not be of one size.
    x: pixels ? Math.round((areaWidth - width) / 2 * dpr) / dpr : 0
    y: pixels ? Math.round((areaHeight - height) / 2 * dpr) / dpr : 0
    width: pixels ? implicitWidth * multiple / dpr : areaWidth
    height: pixels ? implicitHeight * multiple / dpr : areaHeight
    smooth: !pixels
    // Qt enlarges a picture to its `sourceSize` for a crop only; stretched, a small file keeps its own size.
    fillMode: pixels ? Image.Stretch : Image.PreserveAspectCrop
    sourceSize: pixels ? Qt.size(longSide, longSide) : decodeSize
}
