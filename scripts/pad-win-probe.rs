//! What a Windows program sees of the controllers (RUY-449): XInput, HID, Raw Input, DirectInput.
//! Runs in a console, makes no device and changes nothing. Build it on the Windows host:
//!
//!   rustc -O --edition 2021 -C target-feature=+crt-static scripts/pad-win-probe.rs -o pad-win-probe.exe
//!
//! and run it in a runner's sandbox: `wine pad-win-probe.exe [seconds] [rumble]`. It lists each
//! API's controllers once, then prints every change of the XInput state until the time is up.
#![allow(non_snake_case, non_camel_case_types, clippy::upper_case_acronyms)]
use std::ffi::c_void;
use std::io::Write;
use std::ptr::{null, null_mut};
use std::time::{Duration, Instant};

type HANDLE = *mut c_void;
#[repr(C)]
#[derive(Clone, Copy, Default, PartialEq, Debug)]
struct GUID(u32, u16, u16, [u8; 8]);
#[repr(C)]
#[derive(Clone, Copy, Default, PartialEq, Debug)]
struct XPad {
    buttons: u16,
    lt: u8,
    rt: u8,
    lx: i16,
    ly: i16,
    rx: i16,
    ry: i16,
}
#[repr(C)]
#[derive(Clone, Copy, Default)]
struct XState {
    packet: u32,
    pad: XPad,
}
#[repr(C)]
struct DevIface {
    size: u32,
    class: GUID,
    flags: u32,
    reserved: usize,
}
#[repr(C)]
struct HidAttr {
    size: u32,
    vid: u16,
    pid: u16,
    version: u16,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct RawDev {
    handle: HANDLE,
    kind: u32,
}
#[repr(C)]
struct DiDevice {
    size: u32,
    instance: GUID,
    product: GUID,
    dev_type: u32,
    instance_name: [u16; 260],
    product_name: [u16; 260],
    ff_driver: GUID,
    usage_page: u16,
    usage: u16,
}

#[link(name = "kernel32")]
extern "system" {
    fn LoadLibraryA(name: *const u8) -> HANDLE;
    fn GetProcAddress(lib: HANDLE, name: *const u8) -> *const c_void;
    fn GetModuleHandleW(name: *const u16) -> HANDLE;
    fn CreateFileW(n: *const u16, a: u32, s: u32, sec: *const c_void, d: u32, f: u32, t: HANDLE) -> HANDLE;
    fn CloseHandle(h: HANDLE) -> i32;
}
#[link(name = "setupapi")]
extern "system" {
    fn SetupDiGetClassDevsW(c: *const GUID, e: *const u16, w: HANDLE, f: u32) -> HANDLE;
    fn SetupDiEnumDeviceInterfaces(s: HANDLE, d: *const c_void, c: *const GUID, i: u32, o: *mut DevIface) -> i32;
    fn SetupDiGetDeviceInterfaceDetailW(
        s: HANDLE, i: *const DevIface, o: *mut u8, n: u32, req: *mut u32, d: *mut c_void,
    ) -> i32;
}
#[link(name = "hid")]
extern "system" {
    fn HidD_GetHidGuid(g: *mut GUID);
    fn HidD_GetAttributes(h: HANDLE, a: *mut HidAttr) -> u8;
    fn HidD_GetProductString(h: HANDLE, b: *mut c_void, n: u32) -> u8;
    fn HidD_GetFeature(h: HANDLE, b: *mut c_void, n: u32) -> u8;
}
#[link(name = "user32")]
extern "system" {
    fn GetRawInputDeviceList(l: *mut RawDev, n: *mut u32, size: u32) -> u32;
    fn GetRawInputDeviceInfoW(h: HANDLE, cmd: u32, d: *mut c_void, n: *mut u32) -> u32;
}

fn wide(b: &[u16]) -> String {
    String::from_utf16_lossy(&b[..b.iter().position(|c| *c == 0).unwrap_or(b.len())])
}

/// GUID_DEVINTERFACE_HID devices: path, ids, product name; a DualSense's calibration if it has one.
unsafe fn hid() {
    let mut g = GUID::default();
    HidD_GetHidGuid(&mut g);
    let set = SetupDiGetClassDevsW(&g, null(), null_mut(), 0x12);
    let mut i = 0;
    loop {
        let mut d = DevIface { size: std::mem::size_of::<DevIface>() as u32, class: g, flags: 0, reserved: 0 };
        if SetupDiEnumDeviceInterfaces(set, null(), &g, i, &mut d) == 0 {
            break;
        }
        i += 1;
        let mut buf = vec![0u32; 512];
        buf[0] = 8;
        if SetupDiGetDeviceInterfaceDetailW(set, &d, buf.as_mut_ptr().cast(), 2048, null_mut(), null_mut()) == 0 {
            continue;
        }
        let path = buf.as_ptr().cast::<u8>().add(4).cast::<u16>();
        let name = wide(std::slice::from_raw_parts(path, 1000));
        let h = CreateFileW(path, 0xC000_0000, 3, null(), 3, 0, null_mut());
        if h as isize == -1 {
            println!("hid      {name} (does not open)");
            continue;
        }
        let mut a = HidAttr { size: 12, vid: 0, pid: 0, version: 0 };
        HidD_GetAttributes(h, &mut a);
        let mut p = [0u16; 128];
        HidD_GetProductString(h, p.as_mut_ptr().cast(), 256);
        let mut f = [0u8; 64];
        f[0] = 5;
        let calibration = HidD_GetFeature(h, f.as_mut_ptr().cast(), 64) != 0;
        println!(
            "hid      {:04x}:{:04x} v{:04x} '{}' feature5={calibration} {name}",
            a.vid, a.pid, a.version, wide(&p)
        );
        CloseHandle(h);
    }
}

unsafe fn raw_input() {
    let mut n = 0;
    GetRawInputDeviceList(null_mut(), &mut n, 16);
    let mut l = vec![RawDev { handle: null_mut(), kind: 0 }; n as usize];
    GetRawInputDeviceList(l.as_mut_ptr(), &mut n, 16);
    for d in l.iter().filter(|d| d.kind == 2) {
        let mut b = [0u16; 512];
        let mut n = 512;
        GetRawInputDeviceInfoW(d.handle, 0x2000_0007, b.as_mut_ptr().cast(), &mut n);
        println!("rawinput {}", wide(&b));
    }
}

unsafe extern "system" fn di_found(d: *const DiDevice, _: *mut c_void) -> i32 {
    let d = &*d;
    println!(
        "dinput   {:04x}:{:04x} type={:#x} '{}'",
        d.product.0 & 0xFFFF, d.product.0 >> 16, d.dev_type, wide(&d.product_name)
    );
    1
}

unsafe fn dinput() {
    let lib = LoadLibraryA(c"dinput8.dll".as_ptr().cast());
    let create = GetProcAddress(lib, c"DirectInput8Create".as_ptr().cast());
    if create.is_null() {
        println!("dinput   no dinput8.dll");
        return;
    }
    type Create = unsafe extern "system" fn(HANDLE, u32, *const GUID, *mut *mut *const usize, *const c_void) -> i32;
    let create: Create = std::mem::transmute(create);
    let iid = GUID(0xBF79_8031, 0x483A, 0x4DA2, [0xAA, 0x99, 0x5D, 0x64, 0xED, 0x36, 0x97, 0x00]);
    let mut di: *mut *const usize = null_mut();
    let hr = create(GetModuleHandleW(null()), 0x0800, &iid, &mut di, null());
    if hr < 0 {
        println!("dinput   DirectInput8Create {hr:#x}");
        return;
    }
    type Enum = unsafe extern "system" fn(
        *mut *const usize, u32, unsafe extern "system" fn(*const DiDevice, *mut c_void) -> i32, *mut c_void, u32,
    ) -> i32;
    let enum_devices: Enum = std::mem::transmute(*(*di).add(4));
    enum_devices(di, 4, di_found, null_mut(), 1);
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let seconds = args.get(1).and_then(|s| s.parse().ok()).unwrap_or(6);
    let rumble = args.iter().any(|a| a == "rumble");
    // SAFETY: plain Win32 calls with buffers of the sizes passed.
    unsafe {
        let x = LoadLibraryA(c"xinput1_4.dll".as_ptr().cast());
        type Get = unsafe extern "system" fn(u32, *mut XState) -> u32;
        type Set = unsafe extern "system" fn(u32, *const [u16; 2]) -> u32;
        let get: Get = std::mem::transmute(GetProcAddress(x, c"XInputGetState".as_ptr().cast()));
        let set: Set = std::mem::transmute(GetProcAddress(x, c"XInputSetState".as_ptr().cast()));
        let start = Instant::now();
        let mut last: [Option<XPad>; 4] = [None; 4];
        let mut listed = false;
        while start.elapsed() < Duration::from_secs(seconds) {
            for i in 0..4u32 {
                let mut s = XState::default();
                let now = (get(i, &mut s) == 0).then_some(s.pad);
                if now != last[i as usize] {
                    println!("{:6.2} xinput {i} {now:?}", start.elapsed().as_secs_f32());
                    if rumble && last[i as usize].is_none() {
                        println!("       xinput {i} rumble -> {}", set(i, &[0x8000, 0x4000]));
                        std::thread::sleep(Duration::from_millis(400));
                        set(i, &[0, 0]);
                    }
                    last[i as usize] = now;
                }
            }
            if !listed && start.elapsed() > Duration::from_secs(2) {
                listed = true;
                hid();
                raw_input();
                dinput();
                println!("xinput pads: {}", last.iter().flatten().count());
            }
            std::io::stdout().flush().ok();
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}
