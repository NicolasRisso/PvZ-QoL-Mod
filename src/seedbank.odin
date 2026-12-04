package pvzspeed

import win "core:sys/windows"

// ---------------------------------------------------------------------------
// Number-key plant selection.
//
// Pressing 1-9 / 0 picks the corresponding seed packet.
//
// The physical cursor is never moved. We post WM_MOUSEMOVE + WM_LBUTTONDOWN +
// WM_LBUTTONUP straight to the game's window handle, then post a final move
// back to wherever the real cursor is, so the game's own idea of the mouse
// (which it keeps at app+0x1608) ends up exactly where it started.
//
// Posting to a specific HWND is also what makes this safe: the messages are
// addressed to the game window, so nothing else on the desktop can receive
// them regardless of which window happens to be on top or focused.
//
// This was verified against a live game: posting a click at a computed packet
// centre changes that packet and no other (measured by pixel diff per slot).
// ---------------------------------------------------------------------------

// Logical client dimensions used by the game.
DESIGN_W :: 800.0
DESIGN_H :: 600.0

// PvZ tops out at 10 seed slots (with Imitater), and the shovel sits one pitch
// past the last packet - so index 10 is reachable when all 10 are in use.
MAX_SEED_SLOTS :: 10
MAX_SLOT_INDEX :: 10

// Read the active level's packet count directly from SeedBank. Between levels
// there is no Board/SeedBank, so callers retain an explicit validity flag.
get_seed_slot_count :: proc(g: ^Game) -> (count: i32, ok: bool) {
	board, board_ok := resolve_board(g)
	if !board_ok {
		return 0, false
	}
	seed_bank_ptr, ptr_ok := read_u32(g, board + OFF_BOARD_SEED_BANK)
	if !ptr_ok || seed_bank_ptr == 0 {
		return 0, false
	}
	n, count_ok := read_i32(g, uintptr(seed_bank_ptr) + OFF_SEED_BANK_NUM_PACKETS)
	if !count_ok || n < 1 || n > MAX_SEED_SLOTS {
		return 0, false
	}
	return n, true
}

// The shovel panel starts at 456 plus the extra bank width. Banks with
// eight or more packets compress their spacing (Board::GetSeedBankExtraWidth).
select_shovel :: proc(info: ^Window_Info, plant_count: int) -> bool {
	if plant_count < 1 || plant_count > MAX_SEED_SLOTS {
		return false
	}
	extra_width := [5]int{0, 60, 76, 112, 153}
	center_x := 492 + extra_width[max(plant_count - 6, 0)]
	return click_board_point(info, f32(center_x), 42)
}

// Read the packet's actual GameObject rectangle. Packet spacing changes as the
// bank grows, so extrapolating from a six-slot bank misses later slots.
seed_packet_point :: proc(g: ^Game, index: int) -> (x, y: f32, ok: bool) {
	board, board_ok := resolve_board(g)
	if !board_ok {
		return 0, 0, false
	}
	seed_bank_ptr, ptr_ok := read_u32(g, board + OFF_BOARD_SEED_BANK)
	if !ptr_ok || seed_bank_ptr == 0 {
		return 0, 0, false
	}
	count, count_ok := read_i32(g, uintptr(seed_bank_ptr) + OFF_SEED_BANK_NUM_PACKETS)
	if !count_ok || index < 0 || index >= int(count) || count > MAX_SEED_SLOTS {
		return 0, 0, false
	}

	bank := uintptr(seed_bank_ptr)
	bank_x, bank_x_ok := read_i32(g, bank + OFF_OBJECT_X)
	bank_y, bank_y_ok := read_i32(g, bank + OFF_OBJECT_Y)
	packet := bank + OFF_SEED_BANK_PACKETS + uintptr(index) * SEED_PACKET_STRIDE
	px, x_ok := read_i32(g, packet + OFF_OBJECT_X)
	py, y_ok := read_i32(g, packet + OFF_OBJECT_Y)
	width, w_ok := read_i32(g, packet + OFF_OBJECT_WIDTH)
	height, h_ok := read_i32(g, packet + OFF_OBJECT_HEIGHT)
	// The game subtracts the bank origin before testing packet-local bounds.
	packet_offset_x, offset_ok := read_i32(g, packet + 0x30)
	if !bank_x_ok || !bank_y_ok || !offset_ok || !x_ok || !y_ok || !w_ok || !h_ok ||
	   px < 0 || py < 0 || width <= 0 || width > 100 || height <= 0 || height > 100 {
		return 0, 0, false
	}
	cx := f32(bank_x) + f32(px) + f32(packet_offset_x) + f32(width) * 0.5
	cy := f32(bank_y) + f32(py) + f32(height) * 0.5
	return cx, cy, cx >= 0 && cx < DESIGN_W && cy >= 0 && cy < DESIGN_H
}

Window_Info :: struct {
	hwnd:     win.HWND,
	client_w: i32,
	client_h: i32,
}

@(private = "file")
Find_Ctx :: struct {
	pid:  u32,
	hwnd: win.HWND,
}

@(private = "file")
enum_proc :: proc "system" (hwnd: win.HWND, lparam: win.LPARAM) -> win.BOOL {
	ctx := (^Find_Ctx)(uintptr(lparam))
	pid: u32
	win.GetWindowThreadProcessId(hwnd, &pid)
	if pid == ctx.pid && win.IsWindowVisible(hwnd) {
		ctx.hwnd = hwnd
		return false
	}
	return true
}

find_game_window :: proc(pid: u32) -> (info: Window_Info, ok: bool) {
	ctx := Find_Ctx {
		pid = pid,
	}
	win.EnumWindows(enum_proc, win.LPARAM(uintptr(&ctx)))
	if ctx.hwnd == nil {
		return {}, false
	}
	return refresh_window(ctx.hwnd)
}

// Client size is re-read every time we click, so resizing or going fullscreen
// mid-session is picked up without reattaching.
refresh_window :: proc(hwnd: win.HWND) -> (info: Window_Info, ok: bool) {
	rect: win.RECT
	if !win.GetClientRect(hwnd, &rect) || rect.right <= 0 || rect.bottom <= 0 {
		return {}, false
	}
	return Window_Info{hwnd = hwnd, client_w = rect.right, client_h = rect.bottom}, true
}

// Only act when the game is the window the user is actually looking at.
//
// Posting to the HWND cannot disturb another application, but this still
// matters: without it, typing "3" into a browser would silently swap the plant
// selection in the background game.
game_is_focused :: proc(info: Window_Info) -> bool {
	return win.GetForegroundWindow() == info.hwnd
}

@(private = "file")
make_lparam :: proc(x, y: i32) -> win.LPARAM {
	return win.LPARAM((u32(y) << 16) | (u32(x) & 0xFFFF))
}

@(private = "file")
post_at :: proc(hwnd: win.HWND, msg: u32, wparam: win.WPARAM, x, y: i32) {
	win.PostMessageW(hwnd, msg, wparam, make_lparam(x, y))
}

// Where the real cursor is, in the game's client coordinates. Used to restore
// the game's internal mouse position after the synthetic click.
@(private = "file")
cursor_in_client :: proc(hwnd: win.HWND) -> (p: win.POINT, ok: bool) {
	pt: win.POINT
	if !win.GetCursorPos(&pt) {
		return {}, false
	}
	if !win.ScreenToClient(hwnd, &pt) {
		return {}, false
	}
	return pt, true
}

MK_LBUTTON :: 0x0001

// Select seed packet `index` (0-based) without moving the physical cursor.
select_plant :: proc(g: ^Game, info: ^Window_Info, index: int) -> bool {
	if index < 0 || index > MAX_SLOT_INDEX {
		return false
	}
	if !game_is_focused(info^) {
		return false
	}

	cx, cy, point_ok := seed_packet_point(g, index)
	if !point_ok {
		return false
	}
	return click_board_point(info, cx, cy)
}

click_board_point :: proc(info: ^Window_Info, cx, cy: f32) -> bool {
	// On a wide fullscreen surface PvZ centers the 4:3 board. Scaling
	// packet X across the entire client shifts the leftmost clicks furthest.
	updated, ok := refresh_window(info.hwnd)
	if !ok {
		return false
	}
	info^ = updated
	client_w := f64(updated.client_w)
	client_h := f64(updated.client_h)
	board_w := min(client_w, client_h * DESIGN_W / DESIGN_H)
	x := (client_w - board_w) * 0.5 + f64(cx) * board_w / DESIGN_W
	y := f64(cy) * client_h / DESIGN_H
	return click_client_point(info, i32(x + 0.5), i32(y + 0.5))
}

// Click a point in the game's current client coordinate system without moving
// the physical cursor. Shared by packet selection and collectible pickup.
click_client_point :: proc(info: ^Window_Info, cx, cy: i32) -> bool {
	if !game_is_focused(info^) {
		return false
	}

	if updated, ok := refresh_window(info.hwnd); ok {
		info^ = updated
	}
	if cx < 0 || cy < 0 || cx >= info.client_w || cy >= info.client_h {
		return false
	}

	restore, have_restore := cursor_in_client(info.hwnd)

	post_at(info.hwnd, win.WM_MOUSEMOVE, 0, cx, cy)
	post_at(info.hwnd, win.WM_LBUTTONDOWN, MK_LBUTTON, cx, cy)
	post_at(info.hwnd, win.WM_LBUTTONUP, 0, cx, cy)

	// Put the game's notion of the mouse back where the user's cursor really is,
	// so the selected plant follows their actual pointer rather than sticking to
	// the seed bank.
	if have_restore {
		post_at(info.hwnd, win.WM_MOUSEMOVE, 0, restore.x, restore.y)
	}
	return true
}

// Click an 800x600 design-space point, scaled to the live client size.
click_design_point :: proc(info: ^Window_Info, x, y: f32) -> bool {
	if updated, ok := refresh_window(info.hwnd); ok {
		info^ = updated
	}
	cx := i32(f64(x) * f64(info.client_w) / DESIGN_W + 0.5)
	cy := i32(f64(y) * f64(info.client_h) / DESIGN_H + 0.5)
	return click_client_point(info, cx, cy)
}

// Map a virtual-key code to a seed slot index. 1-9 -> 0-8, 0 -> 9.
vk_to_slot :: proc(vk: i32) -> (slot: int, ok: bool) {
	switch vk {
	case '1' ..= '9':
		return int(vk - '1'), true
	case '0':
		return 9, true
	}
	return 0, false
}
