//! Keys by their USB HID number (keyboard page), which is the same on every
//! system, to the number this system uses.

/// (USB HID usage, macOS key code, Windows scan code; 0xe0.. is "extended").
#[rustfmt::skip]
const KEYS: [(u16, u16, u16); 102] = [
    (0x04, 0, 0x1e), // a
    (0x05, 11, 0x30), // b
    (0x06, 8, 0x2e), // c
    (0x07, 2, 0x20), // d
    (0x08, 14, 0x12), // e
    (0x09, 3, 0x21), // f
    (0x0a, 5, 0x22), // g
    (0x0b, 4, 0x23), // h
    (0x0c, 34, 0x17), // i
    (0x0d, 38, 0x24), // j
    (0x0e, 40, 0x25), // k
    (0x0f, 37, 0x26), // l
    (0x10, 46, 0x32), // m
    (0x11, 45, 0x31), // n
    (0x12, 31, 0x18), // o
    (0x13, 35, 0x19), // p
    (0x14, 12, 0x10), // q
    (0x15, 15, 0x13), // r
    (0x16, 1, 0x1f), // s
    (0x17, 17, 0x14), // t
    (0x18, 32, 0x16), // u
    (0x19, 9, 0x2f), // v
    (0x1a, 13, 0x11), // w
    (0x1b, 7, 0x2d), // x
    (0x1c, 16, 0x15), // y
    (0x1d, 6, 0x2c), // z
    (0x1e, 18, 0x02), // 1
    (0x1f, 19, 0x03), // 2
    (0x20, 20, 0x04), // 3
    (0x21, 21, 0x05), // 4
    (0x22, 23, 0x06), // 5
    (0x23, 22, 0x07), // 6
    (0x24, 26, 0x08), // 7
    (0x25, 28, 0x09), // 8
    (0x26, 25, 0x0a), // 9
    (0x27, 29, 0x0b), // 0
    (0x28, 36, 0x1c), // enter
    (0x29, 53, 0x01), // escape
    (0x2a, 51, 0x0e), // backspace
    (0x2b, 48, 0x0f), // tab
    (0x2c, 49, 0x39), // space
    (0x2d, 27, 0x0c), // -
    (0x2e, 24, 0x0d), // =
    (0x2f, 33, 0x1a), // [
    (0x30, 30, 0x1b), // ]
    (0x31, 42, 0x2b), // backslash
    (0x32, 42, 0x2b), // #
    (0x33, 41, 0x27), // ;
    (0x34, 39, 0x28), // '
    (0x35, 50, 0x29), // `
    (0x36, 43, 0x33), // ,
    (0x37, 47, 0x34), // .
    (0x38, 44, 0x35), // /
    (0x39, 57, 0x3a), // caps lock
    (0x3a, 122, 0x3b), // F1
    (0x3b, 120, 0x3c), // F2
    (0x3c, 99, 0x3d), // F3
    (0x3d, 118, 0x3e), // F4
    (0x3e, 96, 0x3f), // F5
    (0x3f, 97, 0x40), // F6
    (0x40, 98, 0x41), // F7
    (0x41, 100, 0x42), // F8
    (0x42, 101, 0x43), // F9
    (0x43, 109, 0x44), // F10
    (0x44, 103, 0x57), // F11
    (0x45, 111, 0x58), // F12
    (0x49, 114, 0xe052), // insert
    (0x4a, 115, 0xe047), // home
    (0x4b, 116, 0xe049), // page up
    (0x4c, 117, 0xe053), // delete
    (0x4d, 119, 0xe04f), // end
    (0x4e, 121, 0xe051), // page down
    (0x4f, 124, 0xe04d), // right
    (0x50, 123, 0xe04b), // left
    (0x51, 125, 0xe050), // down
    (0x52, 126, 0xe048), // up
    (0x53, 71, 0x45), // num lock
    (0x54, 75, 0xe035), // pad /
    (0x55, 67, 0x37), // pad *
    (0x56, 78, 0x4a), // pad -
    (0x57, 69, 0x4e), // pad +
    (0x58, 76, 0xe01c), // pad enter
    (0x59, 83, 0x4f), // pad 1
    (0x5a, 84, 0x50), // pad 2
    (0x5b, 85, 0x51), // pad 3
    (0x5c, 86, 0x4b), // pad 4
    (0x5d, 87, 0x4c), // pad 5
    (0x5e, 88, 0x4d), // pad 6
    (0x5f, 89, 0x47), // pad 7
    (0x60, 91, 0x48), // pad 8
    (0x61, 92, 0x49), // pad 9
    (0x62, 82, 0x52), // pad 0
    (0x63, 65, 0x53), // pad .
    (0x64, 10, 0x56), // the key next to left shift
    (0xe0, 59, 0x1d), // control
    (0xe1, 56, 0x2a), // shift
    (0xe2, 58, 0x38), // alt, option
    (0xe3, 55, 0xe05b), // command, windows
    (0xe4, 62, 0xe01d), // right control
    (0xe5, 60, 0x36), // right shift
    (0xe6, 61, 0xe038), // right alt
    (0xe7, 54, 0xe05c), // right command
];

pub fn code(usage: u16) -> Option<u16> {
    let i = KEYS.binary_search_by_key(&usage, |k| k.0).ok()?;
    Some(if cfg!(target_os = "windows") { KEYS[i].2 } else { KEYS[i].1 })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_table_is_in_order_and_no_two_keys_are_the_same() {
        assert!(KEYS.windows(2).all(|k| k[0].0 < k[1].0));
        // Two names of one key: "backslash" and the "#" beside Enter.
        let others: Vec<_> = KEYS.iter().filter(|k| k.0 != 0x32).collect();
        for (i, a) in others.iter().enumerate() {
            for b in &others[i + 1..] {
                assert!(a.1 != b.1, "mac {:x} {:x}", a.0, b.0);
                assert!(a.2 != b.2, "win {:x} {:x}", a.0, b.0);
            }
        }
    }

    #[test]
    fn unknown_keys_have_no_code() {
        assert_eq!(code(0), None);
        assert_eq!(code(0xff), None);
    }
}
