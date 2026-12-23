//! Remote control: moves the mouse and presses keys on this computer, for a
//! person in a call who was allowed to control the screen that is shown.
//!
//! This crate only does what it is told. Who may tell it, and until when, is
//! decided by the app (see `remote_control.dart`).

mod keys;
#[cfg(target_os = "macos")]
#[path = "mac.rs"]
mod os;
#[cfg(target_os = "windows")]
#[path = "win.rs"]
mod os;
#[cfg(not(any(target_os = "macos", target_os = "windows")))]
#[path = "none.rs"]
mod os;

use std::collections::BTreeSet;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Button {
    Left,
    Right,
    Middle,
}

/// Why it does not work, in plain words.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Problem(pub String);

impl std::fmt::Display for Problem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Problem {}

/// Whether this system can be controlled at all.
pub fn supported() -> bool {
    os::SUPPORTED
}

/// Whether the system lets this app move the mouse and type. On a Mac that is
/// "Accessibility" in System Settings; with `ask` the Mac shows its question.
pub fn allowed(ask: bool) -> bool {
    os::allowed(ask)
}

/// A place on the desktop, in the units the system uses for the mouse.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(crate) struct Area {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Area {
    /// 0..1 across the screen to a point on it. Never outside of it, so the
    /// other screens of this computer, which are not shown, stay out of reach.
    fn at(&self, x: f64, y: f64) -> (f64, f64) {
        let inside = |v: f64, size: f64| (v.clamp(0.0, 1.0) * size).min(size - 1.0).max(0.0);
        (self.x + inside(x, self.w), self.y + inside(y, self.h))
    }
}

const DOUBLE_CLICK: Duration = Duration::from_millis(450);

/// Controls one screen. Dropping it lets go of every key and button.
pub struct Hands {
    area: Area,
    at: (f64, f64),
    buttons: BTreeSet<Button>,
    keys: BTreeSet<u16>,
    last_click: Option<(Button, Instant, (f64, f64), i64)>,
}

impl Hands {
    /// `screen` is the id the screen has in the list of screens to share.
    pub fn open(screen: &str) -> Result<Hands, Problem> {
        if !supported() {
            return Err(Problem("This computer cannot be controlled from Wren yet.".into()));
        }
        if !allowed(false) {
            return Err(Problem("Wren may not control this computer yet.".into()));
        }
        let area = screen
            .parse()
            .ok()
            .and_then(os::area_of)
            .ok_or_else(|| Problem("That screen is not there any more.".into()))?;
        Ok(Hands { area, at: area.at(0.5, 0.5), buttons: BTreeSet::new(), keys: BTreeSet::new(), last_click: None })
    }

    /// Moves the mouse. `x` and `y` go from 0 to 1 across the shown screen.
    pub fn move_to(&mut self, x: f64, y: f64) {
        if !x.is_finite() || !y.is_finite() {
            return;
        }
        self.at = self.area.at(x, y);
        os::mouse_move(self.at, self.buttons.first().copied());
    }

    pub fn button(&mut self, button: Button, down: bool) {
        if down {
            if !self.buttons.insert(button) {
                return;
            }
            let now = Instant::now();
            let count = match self.last_click {
                Some((b, when, at, n)) if b == button && now - when < DOUBLE_CLICK && near(at, self.at) => n + 1,
                _ => 1,
            };
            self.last_click = Some((button, now, self.at, count));
            os::mouse_button(self.at, button, true, count);
        } else if self.buttons.remove(&button) {
            let count = self.last_click.map_or(1, |c| c.3);
            os::mouse_button(self.at, button, false, count);
        }
    }

    /// Scrolls by points: right and down are positive.
    pub fn scroll(&mut self, dx: f64, dy: f64) {
        let limit = |v: f64| if v.is_finite() { v.clamp(-2000.0, 2000.0) } else { 0.0 };
        os::scroll(limit(dx), limit(dy));
    }

    /// Presses or lets go of a key. `usage` is its USB HID number (page 7), so
    /// the key is the same one on every kind of keyboard. Unknown keys do
    /// nothing.
    pub fn key(&mut self, usage: u16, down: bool) {
        if keys::code(usage).is_none() || (!down && !self.keys.contains(&usage)) {
            return;
        }
        if down {
            self.keys.insert(usage);
        } else {
            self.keys.remove(&usage);
        }
        os::key(usage, down, &self.keys);
    }

    /// Lets go of everything that is held down.
    pub fn release(&mut self) {
        for button in std::mem::take(&mut self.buttons) {
            os::mouse_button(self.at, button, false, 1);
        }
        while let Some(usage) = self.keys.pop_last() {
            os::key(usage, false, &self.keys);
        }
    }
}

impl Drop for Hands {
    fn drop(&mut self) {
        self.release();
    }
}

fn near(a: (f64, f64), b: (f64, f64)) -> bool {
    (a.0 - b.0).abs() < 5.0 && (a.1 - b.1).abs() < 5.0
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_point_never_leaves_the_shown_screen() {
        let second = Area { x: 1512.0, y: -200.0, w: 1920.0, h: 1080.0 };
        assert_eq!(second.at(0.0, 0.0), (1512.0, -200.0));
        assert_eq!(second.at(0.5, 0.5), (2472.0, 340.0));
        assert_eq!(second.at(7.0, 1.0), (1512.0 + 1919.0, -200.0 + 1079.0));
        assert_eq!(second.at(-3.0, -0.1), (1512.0, -200.0));
    }

    #[test]
    fn an_unknown_screen_is_a_problem_not_a_guess() {
        assert!(Hands::open("not a number").is_err());
    }
}
