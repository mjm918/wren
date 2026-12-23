//! Remote control of this computer, for a person in a call who was allowed
//! to. A thin layer over `wren-hands`; `remote_control.dart` decides who may.

use flutter_rust_bridge::frb;
use wren_hands::Button;

use super::core::Failure;

type Res<T> = Result<T, Failure>;

/// Whether this kind of computer can be controlled at all.
#[frb(sync)]
pub fn hands_supported() -> bool {
    wren_hands::supported()
}

/// Whether the system lets Wren move the mouse and type. With `ask` a Mac
/// shows its own question and opens the way to System Settings.
#[frb(sync)]
pub fn hands_allowed(ask: bool) -> bool {
    wren_hands::allowed(ask)
}

/// Controls one screen. Dropping it lets go of every key and button.
#[frb(opaque)]
pub struct Hands {
    inner: wren_hands::Hands,
}

impl Hands {
    #[frb(sync)]
    pub fn open(screen_id: String) -> Res<Hands> {
        let inner = wren_hands::Hands::open(&screen_id).map_err(|e| Failure { kind: "Hands".into(), message: e.to_string() })?;
        Ok(Hands { inner })
    }

    /// `x` and `y` go from 0 to 1 across the shown screen.
    #[frb(sync)]
    pub fn move_to(&mut self, x: f64, y: f64) {
        self.inner.move_to(x, y);
    }

    /// `button`: 0 left, 1 right, 2 middle.
    #[frb(sync)]
    pub fn button(&mut self, button: u8, down: bool) {
        let button = match button {
            0 => Button::Left,
            1 => Button::Right,
            2 => Button::Middle,
            _ => return,
        };
        self.inner.button(button, down);
    }

    #[frb(sync)]
    pub fn scroll(&mut self, dx: f64, dy: f64) {
        self.inner.scroll(dx, dy);
    }

    /// `usage`: the USB HID number of the key (keyboard page).
    #[frb(sync)]
    pub fn key(&mut self, usage: u16, down: bool) {
        self.inner.key(usage, down);
    }

    /// Lets go of everything that is held down.
    #[frb(sync)]
    pub fn release(&mut self) {
        self.inner.release();
    }
}
