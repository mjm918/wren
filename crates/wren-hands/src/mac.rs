//! macOS: Quartz events. Needs "Accessibility" in System Settings.
use std::collections::BTreeSet;

use core_foundation::base::TCFType;
use core_foundation::boolean::CFBoolean;
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef};
use core_foundation::string::{CFString, CFStringRef};
use core_graphics::display::CGDisplay;
use core_graphics::event::{CGEvent, CGEventFlags, CGEventTapLocation, CGEventType, CGMouseButton, EventField, ScrollEventUnit};
use core_graphics::event_source::{CGEventSource, CGEventSourceStateID};
use core_graphics::geometry::CGPoint;

use crate::{keys, Area, Button};

pub const SUPPORTED: bool = true;

#[link(name = "ApplicationServices", kind = "framework")]
extern "C" {
    static kAXTrustedCheckOptionPrompt: CFStringRef;
    fn AXIsProcessTrustedWithOptions(options: CFDictionaryRef) -> bool;
}

pub fn allowed(ask: bool) -> bool {
    // Safe: both are plain system calls with a dictionary that lives long enough.
    unsafe {
        let prompt = CFString::wrap_under_get_rule(kAXTrustedCheckOptionPrompt);
        let options = CFDictionary::from_CFType_pairs(&[(prompt.as_CFType(), CFBoolean::from(ask).as_CFType())]);
        AXIsProcessTrustedWithOptions(options.as_concrete_TypeRef())
    }
}

pub fn area_of(screen: i64) -> Option<Area> {
    let id = u32::try_from(screen).ok()?;
    if !CGDisplay::active_displays().ok()?.contains(&id) {
        return None;
    }
    let b = CGDisplay::new(id).bounds();
    Some(Area { x: b.origin.x, y: b.origin.y, w: b.size.width, h: b.size.height })
}

fn source() -> Option<CGEventSource> {
    // Its own state, so keys held on this computer's own keyboard do not mix in.
    CGEventSource::new(CGEventSourceStateID::Private).ok()
}

fn point(at: (f64, f64)) -> CGPoint {
    CGPoint::new(at.0, at.1)
}

fn mouse(at: (f64, f64), kind: CGEventType, button: CGMouseButton, count: i64) {
    let Some(event) = source().and_then(|s| CGEvent::new_mouse_event(s, kind, point(at), button).ok()) else { return };
    event.set_integer_value_field(EventField::MOUSE_EVENT_CLICK_STATE, count);
    event.post(CGEventTapLocation::HID);
}

pub fn mouse_move(at: (f64, f64), held: Option<Button>) {
    let (kind, button) = match held {
        None => (CGEventType::MouseMoved, CGMouseButton::Left),
        Some(Button::Left) => (CGEventType::LeftMouseDragged, CGMouseButton::Left),
        Some(Button::Right) => (CGEventType::RightMouseDragged, CGMouseButton::Right),
        Some(Button::Middle) => (CGEventType::OtherMouseDragged, CGMouseButton::Center),
    };
    mouse(at, kind, button, i64::from(held.is_some()));
}

pub fn mouse_button(at: (f64, f64), button: Button, down: bool, count: i64) {
    let (kind, button) = match (button, down) {
        (Button::Left, true) => (CGEventType::LeftMouseDown, CGMouseButton::Left),
        (Button::Left, false) => (CGEventType::LeftMouseUp, CGMouseButton::Left),
        (Button::Right, true) => (CGEventType::RightMouseDown, CGMouseButton::Right),
        (Button::Right, false) => (CGEventType::RightMouseUp, CGMouseButton::Right),
        (Button::Middle, true) => (CGEventType::OtherMouseDown, CGMouseButton::Center),
        (Button::Middle, false) => (CGEventType::OtherMouseUp, CGMouseButton::Center),
    };
    mouse(at, kind, button, count);
}

pub fn scroll(dx: f64, dy: f64) {
    // Quartz counts up and left as positive.
    if let Some(event) = source().and_then(|s| CGEvent::new_scroll_event(s, ScrollEventUnit::PIXEL, 2, -dy as i32, -dx as i32, 0).ok()) {
        event.post(CGEventTapLocation::HID);
    }
}

fn flags(held: &BTreeSet<u16>) -> CGEventFlags {
    let mut f = CGEventFlags::empty();
    for usage in held {
        f |= match usage {
            0xe0 | 0xe4 => CGEventFlags::CGEventFlagControl,
            0xe1 | 0xe5 => CGEventFlags::CGEventFlagShift,
            0xe2 | 0xe6 => CGEventFlags::CGEventFlagAlternate,
            0xe3 | 0xe7 => CGEventFlags::CGEventFlagCommand,
            _ => CGEventFlags::empty(),
        };
    }
    f
}

pub fn key(usage: u16, down: bool, held: &BTreeSet<u16>) {
    let Some(code) = keys::code(usage) else { return };
    if let Some(event) = source().and_then(|s| CGEvent::new_keyboard_event(s, code, down).ok()) {
        event.set_flags(flags(held));
        event.post(CGEventTapLocation::HID);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_main_screen_has_a_size_and_a_wrong_id_has_none() {
        let main = CGDisplay::main();
        if let Some(area) = area_of(i64::from(main.id)) {
            assert!(area.w > 100.0 && area.h > 100.0);
        }
        assert_eq!(area_of(-1), None);
        assert_eq!(area_of(4_000_000_000), None);
    }

    #[test]
    fn held_keys_become_flags() {
        let held = BTreeSet::from([0xe3, 0xe1, 0x04]);
        assert_eq!(flags(&held), CGEventFlags::CGEventFlagCommand | CGEventFlags::CGEventFlagShift);
    }
}
