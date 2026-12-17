// Usage: vet <outdir> slot=path ...   (slots: icon logo hero cover shot<N>)
use ruya_play_art::{vet, Outcome, Slot};
use std::path::PathBuf;
fn main() {
    let mut a = std::env::args().skip(1);
    let out = PathBuf::from(a.next().unwrap());
    let mut inputs = Vec::new();
    for arg in a {
        let (k, p) = arg.split_once('=').unwrap();
        let slot = match k {
            "icon" => Slot::Icon,
            "logo" => Slot::Logo,
            "hero" => Slot::Hero,
            "cover" => Slot::Cover,
            s if s.starts_with("shot") => Slot::Screenshot(s[4..].parse().unwrap()),
            _ => panic!("slot {k}"),
        };
        inputs.push((slot, PathBuf::from(p)));
    }
    let mut bad = 0;
    for (r, (_, p)) in vet(&inputs, &out).iter().zip(&inputs) {
        match &r.outcome {
            Outcome::Ok { files } => println!("OK      {:?} {} -> {} files", r.slot, p.display(), files.len()),
            Outcome::Missing => { bad += 1; println!("MISSING {:?} {}", r.slot, p.display()) }
            Outcome::Invalid { code, message } => { bad += 1; println!("REFUSED {:?} {} {} {}", r.slot, p.display(), code, message) }
        }
    }
    std::process::exit(if bad > 0 { 1 } else { 0 });
}
