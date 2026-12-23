import 'package:flutter/widgets.dart';

/// Every icon in the app. They are Phosphor icons (MIT, see
/// assets/fonts/Phosphor/LICENSE), and they are filled.
///
/// To add one, look for it on https://phosphoricons.com in the "Fill" style.
/// Its code is the same in every style. The comment behind each line is its
/// name there.
abstract final class WIcons {
  static const _fill = 'PhosphorFill', _bold = 'PhosphorBold';

  static const bell = IconData(0xe0ce, fontFamily: _fill); // bell
  static const bird = IconData(0xe72c, fontFamily: _fill); // bird
  static const calendar = IconData(0xe7b4, fontFamily: _fill); // calendar-dots
  static const captions = IconData(0xe1a4, fontFamily: _fill); // closed-captioning
  static const circleAlert = IconData(0xe4e2, fontFamily: _fill); // warning-circle
  static const circleArrowUp = IconData(0xe030, fontFamily: _fill); // arrow-circle-up
  static const circleCheck = IconData(0xe184, fontFamily: _fill); // check-circle
  static const clock = IconData(0xe19a, fontFamily: _fill); // clock
  static const cloud = IconData(0xe1aa, fontFamily: _fill); // cloud
  static const columns = IconData(0xe546, fontFamily: _fill); // columns
  static const copy = IconData(0xe1ca, fontFamily: _fill); // copy
  static const ellipsis = IconData(0xe204, fontFamily: _fill); // dots-three-outline
  static const file = IconData(0xe230, fontFamily: _fill); // file
  static const fileDown = IconData(0xe232, fontFamily: _fill); // file-arrow-down
  static const fileText = IconData(0xe23a, fontFamily: _fill); // file-text
  static const flag = IconData(0xe244, fontFamily: _fill); // flag
  static const folder = IconData(0xe24a, fontFamily: _fill); // folder
  static const folderOpen = IconData(0xe256, fontFamily: _fill); // folder-open
  static const folderPlus = IconData(0xe258, fontFamily: _fill); // folder-plus
  static const globe = IconData(0xe288, fontFamily: _fill); // globe
  static const hand = IconData(0xe57e, fontFamily: _fill); // hand-palm
  static const key = IconData(0xe2d6, fontFamily: _fill); // key
  static const keyboard = IconData(0xe2d8, fontFamily: _fill); // keyboard
  static const languages = IconData(0xe4a2, fontFamily: _fill); // translate
  static const laptop = IconData(0xe586, fontFamily: _fill); // laptop
  static const layers = IconData(0xe466, fontFamily: _fill); // stack
  static const lock = IconData(0xe308, fontFamily: _fill); // lock-simple
  static const lockOpen = IconData(0xe30a, fontFamily: _fill); // lock-simple-open
  static const mail = IconData(0xe218, fontFamily: _fill); // envelope-simple
  static const mapPin = IconData(0xe316, fontFamily: _fill); // map-pin
  static const messageCircle = IconData(0xe168, fontFamily: _fill); // chat-circle
  static const messageSquare = IconData(0xe15c, fontFamily: _fill); // chat
  static const mic = IconData(0xe326, fontFamily: _fill); // microphone
  static const micOff = IconData(0xe328, fontFamily: _fill); // microphone-slash
  static const panelRight = IconData(0xe462, fontFamily: _fill); // square-half
  static const pause = IconData(0xe39e, fontFamily: _fill); // pause
  static const pencil = IconData(0xe3b4, fontFamily: _fill); // pencil-simple
  static const phone = IconData(0xe3b8, fontFamily: _fill); // phone
  static const pin = IconData(0xe3e2, fontFamily: _fill); // push-pin
  static const pinOff = IconData(0xe3e4, fontFamily: _fill); // push-pin-slash
  static const play = IconData(0xe3d0, fontFamily: _fill); // play
  static const record = IconData(0xe3ee, fontFamily: _fill); // record
  static const rows = IconData(0xe5a2, fontFamily: _fill); // rows
  static const screenShare = IconData(0xe58a, fontFamily: _fill); // monitor-arrow-up
  static const send = IconData(0xe398, fontFamily: _fill); // paper-plane-tilt
  static const settings = IconData(0xe272, fontFamily: _fill); // gear-six
  static const share = IconData(0xeaf0, fontFamily: _fill); // export
  static const shield = IconData(0xe40a, fontFamily: _fill); // shield
  static const shieldCheck = IconData(0xe40c, fontFamily: _fill); // shield-check
  static const smartphone = IconData(0xe1e0, fontFamily: _fill); // device-mobile
  static const sparkle = IconData(0xe6a4, fontFamily: _fill); // star-four
  static const speaker = IconData(0xe44a, fontFamily: _fill); // speaker-high
  static const squarePen = IconData(0xe34c, fontFamily: _fill); // note-pencil
  static const star = IconData(0xe46a, fontFamily: _fill); // star
  static const stop = IconData(0xe46c, fontFamily: _fill); // stop
  static const table = IconData(0xe476, fontFamily: _fill); // table
  static const textQuote = IconData(0xe660, fontFamily: _fill); // quotes
  static const thumbsUp = IconData(0xe48e, fontFamily: _fill); // thumbs-up
  static const trash = IconData(0xe4a6, fontFamily: _fill); // trash
  static const triangleAlert = IconData(0xe4e0, fontFamily: _fill); // warning
  static const user = IconData(0xe4c2, fontFamily: _fill); // user
  static const userMinus = IconData(0xe4ce, fontFamily: _fill); // user-minus
  static const userPlus = IconData(0xe4d0, fontFamily: _fill); // user-plus
  static const users = IconData(0xe4d6, fontFamily: _fill); // users
  static const video = IconData(0xe4da, fontFamily: _fill); // video-camera
  static const videoOff = IconData(0xe4dc, fontFamily: _fill); // video-camera-slash

  // The mind map board.
  static const arrowUpRight = IconData(0xe092, fontFamily: _fill); // arrow-up-right
  static const cursor = IconData(0xe1dc, fontFamily: _fill); // cursor
  static const fitScreen = IconData(0xe1d0, fontFamily: _fill); // corners-out
  static const mindMap = IconData(0xe67c, fontFamily: _fill); // tree-structure
  static const penNib = IconData(0xe3ac, fontFamily: _fill); // pen-nib
  static const redo = IconData(0xe08c, fontFamily: _fill); // arrow-u-up-right
  static const shapeBox = IconData(0xe45e, fontFamily: _fill); // square
  static const shapeCircle = IconData(0xe18a, fontFamily: _fill); // circle
  static const stickyNote = IconData(0xe34a, fontFamily: _fill); // note-blank
  static const undo = IconData(0xe08a, fontFamily: _fill); // arrow-u-up-left

  // Only lines, so there is nothing to fill: these come from the thick style.
  // The empty circle has to stay empty, because a full one means "chosen".
  static const arrowRight = IconData(0xe06c, fontFamily: _bold); // arrow-right
  static const arrowUp = IconData(0xe08e, fontFamily: _bold); // arrow-up
  static const audioLines = IconData(0xe802, fontFamily: _bold); // waveform
  static const check = IconData(0xe182, fontFamily: _bold); // check
  static const chevronLeft = IconData(0xe138, fontFamily: _bold); // caret-left
  static const chevronRight = IconData(0xe13a, fontFamily: _bold); // caret-right
  static const chevronsUpDown = IconData(0xe140, fontFamily: _bold); // caret-up-down
  static const circle = IconData(0xe18a, fontFamily: _bold); // circle
  static const code = IconData(0xe1bc, fontFamily: _bold); // code
  static const download = IconData(0xe20c, fontFamily: _bold); // download-simple
  static const externalLink = IconData(0xe5de, fontFamily: _bold); // arrow-square-out
  static const fingerprint = IconData(0xe23e, fontFamily: _bold); // fingerprint
  static const hash = IconData(0xe2a2, fontFamily: _bold); // hash
  static const heading1 = IconData(0xe6bc, fontFamily: _bold); // text-h-one
  static const heading2 = IconData(0xe6be, fontFamily: _bold); // text-h-two
  static const heading3 = IconData(0xe6c0, fontFamily: _bold); // text-h-three
  static const link = IconData(0xe2e2, fontFamily: _bold); // link
  static const list = IconData(0xe2f2, fontFamily: _bold); // list-bullets
  static const listFilter = IconData(0xe268, fontFamily: _bold); // funnel-simple
  static const listOrdered = IconData(0xe2f6, fontFamily: _bold); // list-numbers
  static const listTodo = IconData(0xeadc, fontFamily: _bold); // list-checks
  static const maximize = IconData(0xe0a6, fontFamily: _bold); // arrows-out-simple
  static const minimize = IconData(0xe09e, fontFamily: _bold); // arrows-in-simple
  static const minus = IconData(0xe32a, fontFamily: _bold); // minus
  static const plus = IconData(0xe3d4, fontFamily: _bold); // plus
  static const repeat = IconData(0xe3f6, fontFamily: _bold); // repeat
  static const search = IconData(0xe30c, fontFamily: _bold); // magnifying-glass
  static const textAlignStart = IconData(0xe484, fontFamily: _bold); // text-align-left
  static const textInitial = IconData(0xe6ee, fontFamily: _bold); // text-aa
  static const type = IconData(0xe48a, fontFamily: _bold); // text-t
  static const unlink = IconData(0xe2e4, fontFamily: _bold); // link-break
  static const x = IconData(0xe4f6, fontFamily: _bold); // x
}
