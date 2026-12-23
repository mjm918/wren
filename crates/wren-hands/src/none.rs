//! Systems that cannot be controlled yet.
use std::collections::BTreeSet;

use crate::{Area, Button};

pub const SUPPORTED: bool = false;

pub fn allowed(_ask: bool) -> bool {
    false
}
pub fn area_of(_screen: i64) -> Option<Area> {
    None
}
pub fn mouse_move(_at: (f64, f64), _held: Option<Button>) {}
pub fn mouse_button(_at: (f64, f64), _button: Button, _down: bool, _count: i64) {}
pub fn scroll(_dx: f64, _dy: f64) {}
pub fn key(_usage: u16, _down: bool, _held: &BTreeSet<u16>) {}
