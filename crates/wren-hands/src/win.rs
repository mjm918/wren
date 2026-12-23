//! Windows: SendInput. No permission is needed, but windows of programs that
//! run as administrator do not listen to it.
use std::collections::BTreeSet;
use std::mem::{size_of, zeroed};

use windows_sys::Win32::Graphics::Gdi::{EnumDisplayDevicesW, EnumDisplaySettingsExW, DEVMODEW, DISPLAY_DEVICEW, DISPLAY_DEVICE_ACTIVE, ENUM_CURRENT_SETTINGS};
use windows_sys::Win32::UI::Input::KeyboardAndMouse::*;
use windows_sys::Win32::UI::WindowsAndMessaging::{GetSystemMetrics, SM_CXVIRTUALSCREEN, SM_CYVIRTUALSCREEN, SM_XVIRTUALSCREEN, SM_YVIRTUALSCREEN};

use crate::{keys, Area, Button};

pub const SUPPORTED: bool = true;

pub fn allowed(_ask: bool) -> bool {
    true
}

/// The call library numbers screens like `EnumDisplayDevices` does.
pub fn area_of(screen: i64) -> Option<Area> {
    let index = u32::try_from(screen).ok()?;
    // Safe: the structs are plain data, sized as the calls ask for.
    unsafe {
        let mut device: DISPLAY_DEVICEW = zeroed();
        device.cb = size_of::<DISPLAY_DEVICEW>() as u32;
        if EnumDisplayDevicesW(std::ptr::null(), index, &mut device, 0) == 0 || device.StateFlags & DISPLAY_DEVICE_ACTIVE == 0 {
            return None;
        }
        let mut mode: DEVMODEW = zeroed();
        mode.dmSize = size_of::<DEVMODEW>() as u16;
        if EnumDisplaySettingsExW(device.DeviceName.as_ptr(), ENUM_CURRENT_SETTINGS, &mut mode, 0) == 0 {
            return None;
        }
        let at = mode.Anonymous1.Anonymous2.dmPosition;
        Some(Area { x: at.x.into(), y: at.y.into(), w: mode.dmPelsWidth.into(), h: mode.dmPelsHeight.into() })
    }
}

fn send(input: INPUT) {
    // Safe: one complete INPUT, with its size.
    unsafe {
        SendInput(1, &input, size_of::<INPUT>() as i32);
    }
}

fn mouse(dx: i32, dy: i32, data: i32, flags: u32) {
    send(INPUT { r#type: INPUT_MOUSE, Anonymous: INPUT_0 { mi: MOUSEINPUT { dx, dy, mouseData: data as u32, dwFlags: flags, time: 0, dwExtraInfo: 0 } } });
}

pub fn mouse_move(at: (f64, f64), _held: Option<Button>) {
    // Safe: reads four numbers.
    let (x, y, w, h) = unsafe { (GetSystemMetrics(SM_XVIRTUALSCREEN), GetSystemMetrics(SM_YVIRTUALSCREEN), GetSystemMetrics(SM_CXVIRTUALSCREEN), GetSystemMetrics(SM_CYVIRTUALSCREEN)) };
    let across = |v: f64, from: i32, size: i32| ((v - f64::from(from)) * 65535.0 / f64::from((size - 1).max(1))).round() as i32;
    mouse(across(at.0, x, w), across(at.1, y, h), 0, MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK);
}

pub fn mouse_button(at: (f64, f64), button: Button, down: bool, _count: i64) {
    mouse_move(at, None);
    mouse(
        0,
        0,
        0,
        match (button, down) {
            (Button::Left, true) => MOUSEEVENTF_LEFTDOWN,
            (Button::Left, false) => MOUSEEVENTF_LEFTUP,
            (Button::Right, true) => MOUSEEVENTF_RIGHTDOWN,
            (Button::Right, false) => MOUSEEVENTF_RIGHTUP,
            (Button::Middle, true) => MOUSEEVENTF_MIDDLEDOWN,
            (Button::Middle, false) => MOUSEEVENTF_MIDDLEUP,
        },
    );
}

pub fn scroll(dx: f64, dy: f64) {
    if dy as i32 != 0 {
        mouse(0, 0, -dy as i32, MOUSEEVENTF_WHEEL);
    }
    if dx as i32 != 0 {
        mouse(0, 0, dx as i32, MOUSEEVENTF_HWHEEL);
    }
}

pub fn key(usage: u16, down: bool, _held: &BTreeSet<u16>) {
    let Some(code) = keys::code(usage) else { return };
    let mut flags = KEYEVENTF_SCANCODE;
    if code & 0xe000 == 0xe000 {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    if !down {
        flags |= KEYEVENTF_KEYUP;
    }
    send(INPUT { r#type: INPUT_KEYBOARD, Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: 0, wScan: code & 0xff, dwFlags: flags, time: 0, dwExtraInfo: 0 } } });
}
