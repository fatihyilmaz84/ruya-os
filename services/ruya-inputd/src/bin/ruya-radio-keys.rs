//! ruya-radio-keys: turns the kernel's handling of radio keys off on the `/dev/rfkill` that systemd
//! opened (standard input, `ruya-radio-keys.socket`) and ends. systemd keeps the file open, and the
//! setting lasts as long as that (RUY-2328, 01-platform.md section 3).

fn main() {
    #[cfg(target_os = "linux")]
    {
        use std::os::fd::AsFd;
        let rfkill = std::io::stdin();
        if let Err(err) = ruya_inputd::linux::rfkill::turn_radio_keys_off(rfkill.as_fd()) {
            eprintln!("ruya-radio-keys: standard input is not a usable /dev/rfkill: {err}");
            std::process::exit(1);
        }
    }
    #[cfg(not(target_os = "linux"))]
    {
        eprintln!("ruya-radio-keys only runs on Linux");
        std::process::exit(1);
    }
}
