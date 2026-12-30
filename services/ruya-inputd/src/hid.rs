//! The report descriptor of a pad made through uhid, written field by field: the HID short items the
//! matched pads (`matched`) need. They declare the reports a driver and SDL read, no more.

/// A HID short item: the tag, and the value in one byte (0 to 127) or two.
pub fn item(out: &mut Vec<u8>, tag: u8, value: u16) {
    match u8::try_from(value) {
        Ok(v) if v < 0x80 => out.extend([tag | 1, v]),
        _ => {
            out.push(tag | 2);
            out.extend(value.to_le_bytes());
        }
    }
}

pub const USAGE_PAGE: u8 = 0x04;
pub const USAGE: u8 = 0x08;
pub const LOGICAL_MIN: u8 = 0x14;
pub const LOGICAL_MAX: u8 = 0x24;
pub const USAGE_MIN: u8 = 0x18;
pub const USAGE_MAX: u8 = 0x28;
pub const REPORT_SIZE: u8 = 0x74;
pub const REPORT_ID: u8 = 0x84;
pub const REPORT_COUNT: u8 = 0x94;
pub const COLLECTION: u8 = 0xa0;
pub const END_COLLECTION: u8 = 0xc0;
pub const IN: u8 = 0x80;
pub const OUT: u8 = 0x90;
pub const FEATURE: u8 = 0xb0;
/// Data, variable, absolute; and the same with a null state (a hat at rest).
pub const VARIABLE: u16 = 0x02;
pub const NULLABLE: u16 = 0x42;

pub fn fields(out: &mut Vec<u8>, kind: u8, size: u16, count: u16, flags: u16) {
    item(out, REPORT_SIZE, size);
    item(out, REPORT_COUNT, count);
    item(out, kind, flags);
}

/// `count` fields of a vendor page (0xff00) that no generic driver gives a meaning.
pub fn vendor(out: &mut Vec<u8>, kind: u8, usage: u16, size: u16, count: u16) {
    item(out, USAGE_PAGE, 0xff00);
    item(out, USAGE, usage);
    item(out, LOGICAL_MIN, 0);
    item(out, LOGICAL_MAX, 255);
    fields(out, kind, size, count, VARIABLE);
}
