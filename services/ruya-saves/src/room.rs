//! The room for older versions, shared equally between a profile's apps (08 §3.3, ADR-067 point 8): what an
//! app does not use goes to the others, and what one app keeps never takes another's part. Pure.

use std::collections::BTreeSet;

/// What one app's versions take.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Use<'a> {
    pub app: &'a str,
    /// All of them, at their full size.
    pub bytes: u64,
    /// Those the console never clears.
    pub stays: u64,
}

/// The room of one app beside the uses of all `others`: the level L for which L and the sum of min(use, L) over
/// the others is `limit`, rounded down. Never less than `limit` divided by the apps, this one included.
pub fn room(limit: u64, others: impl IntoIterator<Item = u64>) -> u64 {
    let mut others: Vec<u64> = others.into_iter().collect();
    others.sort_unstable();
    let (mut left, mut apps) = (limit, others.len() as u64 + 1);
    for used in others {
        if used > left / apps {
            break;
        }
        left -= used;
        apps -= 1;
    }
    left / apps
}

/// The next app to trim when all together are above `limit`, and the room it is trimmed to: the biggest one
/// above its room that has anything the console may clear and is not in `trimmed` yet.
pub fn over<'a>(
    limit: u64,
    uses: &[Use<'a>],
    trimmed: &BTreeSet<String>,
) -> Option<(&'a str, u64)> {
    let total = uses
        .iter()
        .fold(0, |sum: u64, u| sum.saturating_add(u.bytes));
    if total <= limit {
        return None;
    }
    let mut above: Vec<_> = uses
        .iter()
        .filter(|u| u.bytes > u.stays && !trimmed.contains(u.app))
        .collect();
    above.sort_by_key(|u| (std::cmp::Reverse(u.bytes), u.app));
    // The biggest has the same room as any other above the level, so when it fits all do.
    let biggest = above.first()?;
    let room = room_of(limit, uses, biggest.app);
    (biggest.bytes > room).then_some((biggest.app, room))
}

/// The room of `app` beside the other `uses`.
pub fn room_of(limit: u64, uses: &[Use], app: &str) -> u64 {
    let others = uses.iter().filter(|u| u.app != app);
    room(limit, others.map(|u| u.bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    const GIB: u64 = 1 << 30;
    const T: u64 = 10 * GIB;

    #[test]
    fn the_cases_of_the_design() {
        assert_eq!(room(T, []), T, "one app gets all of it");
        assert_eq!(room(T, [12 * GIB]), 5 * GIB, "one that keeps 12 GiB");
        assert_eq!(room(T, [GIB]), 9 * GIB, "what is not used is the other's");
        let small = std::iter::repeat_n(5 << 20, 55);
        let five = small.chain(std::iter::repeat_n(T, 4));
        assert_eq!(room(T, five) >> 20, (10_240 - 55 * 5) / 5);
        assert_eq!(room(T, std::iter::repeat_n(T, 59)), T / 60);
        assert_eq!(room(0, [1, 2]), 0);
        assert_eq!(room(T, [u64::MAX, u64::MAX]), T / 3);
    }

    /// Numbers that look random and are the same at every run (splitmix64).
    struct Numbers(u64);

    impl Numbers {
        fn below(&mut self, end: u64) -> u64 {
            self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
            let mut z = self.0;
            z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
            (z ^ (z >> 31)) % end
        }
    }

    /// Sizes of 0, a few bytes, around the limit's parts and far above it.
    fn size(numbers: &mut Numbers, limit: u64) -> u64 {
        match numbers.below(4) {
            0 => numbers.below(3),
            1 => numbers.below(limit / 8 + 2),
            2 => numbers.below(limit + 2),
            _ => limit * (1 + numbers.below(5)),
        }
    }

    #[test]
    fn the_level_holds_for_any_apps() {
        let mut numbers = Numbers(7);
        for case in 0..20_000 {
            let limit = match numbers.below(3) {
                0 => numbers.below(50),
                _ => numbers.below(T),
            };
            let apps = 1 + numbers.below(60) as usize;
            let uses: Vec<u64> = (0..apps).map(|_| size(&mut numbers, limit)).collect();
            let rooms: Vec<u64> = (0..apps)
                .map(|i| {
                    let others = uses.iter().enumerate().filter(|(at, _)| *at != i);
                    room(limit, others.map(|(_, used)| *used))
                })
                .collect();
            for room in &rooms {
                assert!(*room >= limit / apps as u64, "{case}: below an equal part");
                assert!(*room <= limit, "{case}: above the limit");
            }
            // The apps above their room are the ones above the level: one number for all of them.
            let above = uses.iter().zip(&rooms).filter(|(used, room)| used > room);
            let levels: BTreeSet<_> = above.map(|(_, room)| room).collect();
            assert!(levels.len() <= 1, "{case}: {levels:?}");
            // When every app fills its room and no more, the limit holds.
            let filled = uses.iter().zip(&rooms).map(|(used, room)| used.min(room));
            assert!(filled.sum::<u64>() <= limit, "{case}: {uses:?} {limit}");
        }
    }

    #[test]
    fn each_app_is_trimmed_at_most_once_the_biggest_first() {
        let mut numbers = Numbers(11);
        for case in 0..5_000 {
            let limit = 1 + numbers.below(1_000);
            let names: Vec<String> = (0..1 + numbers.below(20))
                .map(|n| format!("a{n}"))
                .collect();
            let mut uses: Vec<Use> = names
                .iter()
                .map(|app| {
                    let bytes = size(&mut numbers, limit);
                    let stays = numbers.below(bytes + 1);
                    Use { app, bytes, stays }
                })
                .collect();
            let mut trimmed = BTreeSet::new();
            let mut last = u64::MAX;
            while let Some((app, room)) = over(limit, &uses, &trimmed) {
                assert!(trimmed.insert(app.to_owned()), "{case}: {app} twice");
                assert!(room >= limit / uses.len() as u64, "{case}");
                let one = uses.iter_mut().find(|u| u.app == app).expect("it is there");
                assert!(one.bytes <= last && one.bytes > room, "{case}: the order");
                last = one.bytes;
                // The agent clears whole versions: at most one below the room.
                let under = numbers.below(room + 1);
                one.bytes = one.stays.max(room - under.min(room));
            }
            // Then all fit, or what is above stays by the player's word.
            let total: u64 = uses.iter().map(|u| u.bytes).sum();
            let above = |u: &&Use| u.bytes > room_of(limit, &uses, u.app);
            let stuck = uses.iter().filter(above).all(|u| u.bytes == u.stays);
            assert!(total <= limit || stuck, "{case}: {uses:?} of {limit}");
        }
        let use_of = |app, bytes, stays| Use { app, bytes, stays };
        let uses = [use_of("a", 10 * GIB, GIB), use_of("b", GIB, GIB)];
        assert_eq!(over(T, &uses, &BTreeSet::new()), Some(("a", 9 * GIB)));
        let kept = [use_of("a", 12 * GIB, 12 * GIB), use_of("b", GIB, 0)];
        assert_eq!(over(T, &kept, &BTreeSet::new()), None, "b is in its part");
    }
}
