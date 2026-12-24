//! The strict JSON of a `slot.json` (08 §2.2): one object of bounded depth and size, no key twice,
//! whole numbers from 0 to 2^53 only. serde_json reads the text (UTF-8, no byte order mark, nothing
//! after the object); what it would let pass is refused here.

use std::fmt;

use serde::de::{self, DeserializeSeed, Deserializer, MapAccess, SeqAccess, Visitor};

use crate::limits::{MAX_KEYS, MAX_KEY_BYTES, MAX_NUMBER};

/// One value. The members of an array are checked and dropped: the format has no array of its own.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum Value {
    Null,
    Bool(bool),
    Number(u64),
    Text(String),
    Array,
    Object(Vec<(String, Value)>),
}

impl Value {
    /// The value of `key` of an object.
    pub(crate) fn get(&self, key: &str) -> Option<&Value> {
        match self {
            Value::Object(members) => members.iter().find(|(k, _)| k == key).map(|(_, v)| v),
            _ => None,
        }
    }
}

/// The outer object in `bytes`; `None` for anything the format does not allow.
pub(crate) fn object(bytes: &[u8]) -> Option<Value> {
    let mut text = serde_json::Deserializer::from_slice(bytes);
    // The outer object, and objects and arrays one level below it.
    let value = Strict { levels: 2 }.deserialize(&mut text).ok()?;
    text.end().ok()?;
    matches!(value, Value::Object(_)).then_some(value)
}

/// Reads one value that may hold `levels` objects or arrays, one in the other.
#[derive(Clone, Copy)]
struct Strict {
    levels: usize,
}

impl Strict {
    fn below<E: de::Error>(self) -> Result<Strict, E> {
        let levels = self.levels.checked_sub(1);
        levels
            .map(|levels| Strict { levels })
            .ok_or_else(|| E::custom("too deep"))
    }
}

impl<'de> DeserializeSeed<'de> for Strict {
    type Value = Value;

    fn deserialize<D: Deserializer<'de>>(self, from: D) -> Result<Value, D::Error> {
        from.deserialize_any(self)
    }
}

/// A sign, a point, an exponent and a number above 2^53 come as a type that has no method here, or
/// are refused in `visit_u64`.
impl<'de> Visitor<'de> for Strict {
    type Value = Value;

    fn expecting(&self, f: &mut fmt::Formatter) -> fmt::Result {
        f.write_str("a value of slot.json")
    }

    fn visit_unit<E>(self) -> Result<Value, E> {
        Ok(Value::Null)
    }

    fn visit_bool<E>(self, v: bool) -> Result<Value, E> {
        Ok(Value::Bool(v))
    }

    fn visit_u64<E: de::Error>(self, v: u64) -> Result<Value, E> {
        if v > MAX_NUMBER {
            return Err(E::custom("the number is above 2^53"));
        }
        Ok(Value::Number(v))
    }

    fn visit_str<E>(self, v: &str) -> Result<Value, E> {
        Ok(Value::Text(v.to_owned()))
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Value, A::Error> {
        let below = self.below()?;
        while seq.next_element_seed(below)?.is_some() {}
        Ok(Value::Array)
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Value, A::Error> {
        let below = self.below()?;
        let mut members: Vec<(String, Value)> = Vec::new();
        while let Some(key) = map.next_key::<String>()? {
            if key.len() > MAX_KEY_BYTES || members.len() == MAX_KEYS {
                return Err(de::Error::custom("too many keys, or one too long"));
            }
            if members.iter().any(|(k, _)| *k == key) {
                return Err(de::Error::custom("a key twice"));
            }
            members.push((key, map.next_value_seed(below)?));
        }
        Ok(Value::Object(members))
    }
}
