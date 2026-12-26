//! The capability and property bitmaps of an input device as sysfs writes them
//! (`/sys/class/input/inputN/capabilities/key`, `properties`): hexadecimal words, the most
//! significant first, each the size of the kernel's `long` (64 bits on x86_64).

/// One bitmap.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Bits(Vec<u64>);

impl Bits {
    /// A word that is not hexadecimal reads as 0.
    pub fn parse(text: &str) -> Bits {
        Bits(
            text.split_whitespace()
                .map(|w| u64::from_str_radix(w, 16).unwrap_or(0))
                .collect(),
        )
    }

    pub fn has(&self, n: usize) -> bool {
        self.0
            .iter()
            .rev()
            .nth(n / 64)
            .is_some_and(|w| w >> (n % 64) & 1 == 1)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_bitmap_with_fewer_words_than_the_bit_is_not_set() {
        assert!(!Bits::parse("").has(0));
        assert!(!Bits::parse("1").has(64));
        assert!(Bits::parse("1").has(0));
        assert!(Bits::parse("1 0").has(64));
        assert!(!Bits::parse("1 0").has(0));
        assert!(!Bits::parse("zz").has(0));
    }
}
