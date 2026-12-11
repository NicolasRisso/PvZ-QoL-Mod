package pvzspeed

import "core:fmt"
import "core:strings"
import "core:strconv"
import win "core:sys/windows"
import "core:time"
import rl "vendor:raylib"

SPEED_KEYS :: [4]i32{'Q', 'W', 'E', 'R'}


State :: struct {
	steps:        [4]f64,
	speed_text:   [4][16]u8,
	editing:      int,
	invalid_speed: bool,
	index:        int,
	game:         Game,
	status:       string,
	connected:    bool,
	measured:     f64,
	last_count:   u32,
	last_tick:    time.Tick,
	window:       Window_Info,
	have_window:  bool,
	last_slot:    int,
	last_slot_ok: bool,
	slot_flash:   f32, // fades out after a plant key is pressed
	zen_garden:   bool,
	plant_count:  i32, // read from the live SeedBank; locates the shovel
	have_seed_count: bool,
	shovel_flash: f32,
	auto_collect: bool,
	collect_flash: f32,
	next_collect: time.Tick,
	hidden:       bool,
	want_hide:    bool,
}

WIN_W :: 360
WIN_H :: 566

// Packet selection is posted asynchronously. Give PvZ time to consume that
// click and update CursorObject before auto-collect trusts the memory gate.
COLLECT_INPUT_GRACE :: 350 * time.Millisecond

// Palette - loosely PvZ-ish without imitating any game art.
COL_BG :: rl.Color{24, 28, 24, 255}
COL_PANEL :: rl.Color{34, 40, 34, 255}
COL_ACCENT :: rl.Color{124, 194, 66, 255}
COL_ACCENT_DIM :: rl.Color{70, 110, 40, 255}
COL_TEXT :: rl.Color{226, 232, 222, 255}
COL_MUTED :: rl.Color{130, 142, 128, 255}
COL_WARN :: rl.Color{226, 178, 64, 255}
COL_BAD :: rl.Color{214, 96, 84, 255}

PROJECT_URL :: "https://github.com/NicolasRisso/PvZ-QoL-Mod"

// Roboto is embedded into the executable so the UI has consistent typography
// without shipping a sidecar font file. See assets/OFL-Roboto.txt.
ROBOTO_DATA :: #load("../assets/Roboto.ttf")
ui_font: rl.Font

draw_text :: proc(text: cstring, x, y, font_size: i32, color: rl.Color) {
	rl.DrawTextEx(ui_font, text, rl.Vector2{f32(x), f32(y)}, f32(font_size), 0.25, color)
}

measure_text :: proc(text: cstring, font_size: i32) -> i32 {
	size := rl.MeasureTextEx(ui_font, text, f32(font_size), 0.25)
	return i32(size.x + 0.5)
}

reset_speed_text :: proc(s: ^State, index: int) {
	s.speed_text[index] = {}
	fmt.bprintf(s.speed_text[index][:15], "%.6g", s.steps[index])
}

finish_speed_edit :: proc(s: ^State) {
	i := s.editing
	if i < 0 || i >= len(s.steps) {
		s.editing = -1
		return
	}
	raw := strings.trim_space(string(cstring(&s.speed_text[i][0])))
	value, ok := strconv.parse_f64(raw)
	s.invalid_speed = !(ok && value >= 0.01 && value <= 100)
	if !s.invalid_speed {
		s.steps[i] = value
		if i == s.index {
			apply_current(s)
		}
	}
	reset_speed_text(s, i)
	s.editing = -1
}

apply_current :: proc(s: ^State) {
	if !s.connected {
		return
	}
	set_speed(&s.game, s.steps[s.index])
}

// Read the game's own update counter so the readout reflects what the game is
// actually doing, not merely what we asked for.
update_measurement :: proc(s: ^State) {
	if !s.connected {
		s.measured = 0
		s.last_count = 0
		return
	}
	count, ok := get_update_count(&s.game)
	if !ok {
		return
	}
	now := time.tick_now()
	if s.last_count != 0 {
		elapsed := time.duration_seconds(time.tick_diff(s.last_tick, now))
		if elapsed >= 0.4 {
			s.measured = f64(count - s.last_count) / elapsed
			s.last_count = count
			s.last_tick = now
		}
	} else {
		s.last_count = count
		s.last_tick = now
	}
}

Key_Watch :: struct {
	was_down: map[i32]bool,
	primed:   bool, // first poll only records state, it must not fire
}

// ALT needs more care than a plain edge trigger, for two reasons:
//
//  1. GLFW synthesises an ALT keypress when it focuses its own window - that is
//     the documented Windows trick for getting around SetForegroundWindow
//     restrictions. A naive global poll sees it as a real tap, so merely
//     clicking this panel would cycle the game speed.
//  2. Alt+Tab would otherwise cycle the speed on the way out of the game.
//
// So: fire on ALT *release*, only if no other key was pressed during the hold,
// and only while the game itself is the foreground window. The synthetic press
// happens while our window is taking focus, so the game is not foreground and
// it is ignored.
Alt_Watch :: struct {
	down:           bool,
	dirty:          bool, // another key went down during this hold
	reverse:        bool, // Shift was held at any point during this Alt tap
	primed:         bool,
	was_focused:  bool,
	settle_frames: int, // frames left to ignore ALT entirely
}

// GLFW synthesises an ALT press whenever it focuses its own window (the Windows
// SetForegroundWindow workaround). It lands a frame or two after the loop
// starts, so priming alone does not catch it. Whenever our panel gains focus,
// blank out ALT briefly - a real user tap that close to a focus change is not
// something worth honouring anyway.
alt_note_focus :: proc(aw: ^Alt_Watch, focused_now: bool) {
	if focused_now && !aw.was_focused {
		aw.settle_frames = max(aw.settle_frames, 48)
	}
	aw.was_focused = focused_now
}

alt_cycle_direction :: proc(aw: ^Alt_Watch, game_focused: bool) -> int {
	down := (u16(win.GetAsyncKeyState(win.VK_MENU)) & 0x8000) != 0
	shift_down := (u16(win.GetAsyncKeyState(win.VK_SHIFT)) & 0x8000) != 0
	defer aw.down = down

	if !aw.primed {
		aw.primed = true
		// A hold already in progress at startup is by definition not the user's.
		aw.dirty = true
		return 0
	}
	if aw.settle_frames > 0 {
		aw.settle_frames -= 1
		aw.dirty = true // whatever happens during the blackout is not a tap
		return 0
	}
	if down && !aw.down {
		aw.dirty = false // start of a fresh hold
		aw.reverse = shift_down
		return 0
	}
	if down {
		aw.reverse = aw.reverse || shift_down
		// Any companion key (Tab, or H for Alt+H tray toggle) disqualifies it.
		if (u16(win.GetAsyncKeyState(win.VK_TAB)) & 0x8000) != 0 ||
		   (u16(win.GetAsyncKeyState('H')) & 0x8000) != 0 {
			aw.dirty = true
		}
		return 0
	}
	if !down && aw.down {
		if !aw.dirty && game_focused {
			return aw.reverse ? -1 : 1
		}
	}
	return 0
}

// Edge-triggered, polled globally so the hotkeys work while the game has focus.
//
// `primed` matters more than it looks: without it the very first poll sees an
// empty map, so prev is false, and any key already held down at launch fires
// instantly. Launching the tool with Alt+Tab would cycle the speed before the
// user touched anything.
pressed :: proc(kw: ^Key_Watch, vk: i32) -> bool {
	down := (u16(win.GetAsyncKeyState(vk)) & 0x8000) != 0
	prev, seen := kw.was_down[vk]
	kw.was_down[vk] = down
	if !seen || !kw.primed {
		return false
	}
	return down && !prev
}

// Hotkeys must not fire while the user is typing into our own custom-speed box,
// otherwise ALT/digits would act on the game instead of the text field.
typing_in_gui :: proc(edit_mode: bool) -> bool {
	return edit_mode && rl.IsWindowFocused()
}

draw_ui :: proc(s: ^State) {
	rl.ClearBackground(COL_BG)

	// --- header ---
	rl.DrawRectangle(0, 0, WIN_W, 42, COL_PANEL)
	draw_text("PvZ QoL Mod", 14, 13, 20, COL_ACCENT)
	author: cstring = "by: Nicolas Risso"
	author_w := measure_text(author, 12)
	author_x := WIN_W - 14 - author_w
	author_rect := rl.Rectangle{f32(author_x - 3), 10, f32(author_w + 6), 22}
	author_hover := rl.CheckCollisionPointRec(rl.GetMousePosition(), author_rect)
	draw_text(author, author_x, 16, 12, author_hover ? COL_TEXT : COL_MUTED)
	if author_hover && rl.IsMouseButtonPressed(.LEFT) {
		rl.OpenURL(PROJECT_URL)
	}

	// --- connection status ---
	y: i32 = 52
	if s.connected {
		rl.DrawCircle(22, y + 8, 5, COL_ACCENT)
		txt := fmt.ctprintf("connected  -  pid %d", s.game.pid)
		draw_text(txt, 36, y, 14, COL_TEXT)
	} else {
		rl.DrawCircle(22, y + 8, 5, COL_WARN)
		draw_text(strings.clone_to_cstring(s.status, context.temp_allocator), 36, y, 14, COL_WARN)
	}

	// --- speed presets ---
	y = 84
	draw_text("SPEED", 14, y, 12, COL_MUTED)
	y += 20

	bw: f32 = (WIN_W - 28 - 3 * 6) / 4
	keys := SPEED_KEYS
	for st, i in s.steps {
		x := f32(14) + f32(i) * (bw + 6)
		rect := rl.Rectangle{x, f32(y), bw, 38}
		active := i == s.index

		rl.DrawRectangleRec(rect, active ? COL_ACCENT : COL_PANEL)
		rl.DrawRectangleLinesEx(rect, 1, active ? COL_ACCENT : COL_ACCENT_DIM)

		label := fmt.ctprintf("%c %.4gx", rune(keys[i]), st)
		tw := measure_text(label, 16)
		draw_text(
			label,
			i32(x + (bw - f32(tw)) / 2),
			y + 11,
			16,
			active ? COL_BG : COL_TEXT,
		)

		// Clicking a preset selects it too - the panel is not just a readout.
		if rl.CheckCollisionPointRec(rl.GetMousePosition(), rect) &&
		   rl.IsMouseButtonPressed(.LEFT) {
			s.index = i
			apply_current(s)
		}
	}

	// Each editable field belongs to the button directly above it.
	y += 42
	mouse := rl.GetMousePosition()
	commit_failed_this_frame := false
	for _, i in s.steps {
		box := rl.Rectangle{14 + f32(i) * (bw + 6), f32(y), bw, 28}
		inside := rl.CheckCollisionPointRec(mouse, box)
		if inside && rl.IsMouseButtonPressed(.LEFT) && s.editing != i {
			if s.editing >= 0 {
				finish_speed_edit(s)
				if s.invalid_speed {
					commit_failed_this_frame = true
				}
			}
			s.editing = i
			if !commit_failed_this_frame {
				s.invalid_speed = false
			}
		}
		if s.editing == i {
			if rl.IsKeyPressed(.ESCAPE) {
				reset_speed_text(s, i)
				s.editing = -1
				s.invalid_speed = false
			} else {
				done := rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.KP_ENTER) ||
				        (!inside && rl.IsMouseButtonPressed(.LEFT)) || !rl.IsWindowFocused()
				if done {
					finish_speed_edit(s)
					if s.invalid_speed {
						commit_failed_this_frame = true
					}
				} else {
					size_property := i32(rl.GuiDefaultProperty.TEXT_SIZE)
					previous_size := rl.GuiGetStyle(.DEFAULT, size_property)
					rl.GuiSetStyle(.DEFAULT, size_property, 16)
					rl.BeginScissorMode(i32(box.x), i32(box.y), i32(box.width), i32(box.height))
					submitted := rl.GuiTextBox(box, cstring(&s.speed_text[i][0]), 16, true)
					rl.EndScissorMode()
					rl.GuiSetStyle(.DEFAULT, size_property, previous_size)
					if !submitted {
						continue
					}
					finish_speed_edit(s)
					if s.invalid_speed {
						commit_failed_this_frame = true
					}
				}
			}
		}
		rl.DrawRectangleRec(box, COL_PANEL)
		rl.DrawRectangleLinesEx(box, 1, COL_ACCENT_DIM)
		rl.BeginScissorMode(i32(box.x) + 2, i32(box.y) + 1, i32(box.width) - 4, i32(box.height) - 2)
		draw_text(cstring(&s.speed_text[i][0]), i32(box.x) + 5, y + 6, 16, COL_TEXT)
		rl.EndScissorMode()
	}
	draw_text(s.invalid_speed ? "Use 0.01 to 100. Previous speed restored." : "Edit speeds below each button (0.01 to 100).", 14, y + 32, 12, s.invalid_speed ? COL_WARN : COL_MUTED)

	// --- measured rate ---
	y += 54
	draw_text("MEASURED", 14, y, 12, COL_MUTED)
	y += 20
	if s.connected && s.measured > 0 {
		ratio := s.measured / BASE_UPDATE_RATE
		draw_text(fmt.ctprintf("%.2fx", ratio), 14, y, 28, COL_ACCENT)
		draw_text(fmt.ctprintf("%.0f updates/sec", s.measured), 108, y + 10, 14, COL_MUTED)

		// Bar scaled so 1x sits at a quarter width; caps at 4x.
		bar := rl.Rectangle{14, f32(y + 40), WIN_W - 28, 8}
		rl.DrawRectangleRec(bar, COL_PANEL)
		frac := clamp(f32(ratio) / 4.0, 0, 1)
		rl.DrawRectangleRec(
			rl.Rectangle{bar.x, bar.y, bar.width * frac, bar.height},
			COL_ACCENT,
		)
	} else {
		draw_text("--", 14, y, 28, COL_MUTED)
	}

	// --- plant selection ---
	y += 60
	rl.DrawLine(14, y, WIN_W - 14, y, COL_PANEL)
	y += 12
	draw_text(s.zen_garden ? "ZEN GARDEN" : "PLANTS", 14, y, 12, COL_MUTED)
	y += 20

	if !s.have_window {
		draw_text("no game window", 14, y, 14, COL_WARN)
	} else if s.zen_garden {
		draw_text("1-9 select garden tools from left to right", 14, y, 14, COL_ACCENT)
	} else if !s.have_seed_count {
		draw_text("reading seed slots...", 14, y, 14, COL_MUTED)
	} else {
		draw_text(fmt.ctprintf("level has %d plants", s.plant_count), 14, y + 5, 13, COL_MUTED)

		draw_text("shovel = X", 190, y + 5, 13, COL_ACCENT)

		y += 32
		// One pip per packet, plus a shovel pip in the slot just past them.
		n := int(s.plant_count)
		for i in 0 ..< n {
			px := f32(14 + i * 31)
			r := rl.Rectangle{px, f32(y), 26, 22}
			hot := s.last_slot_ok && s.last_slot == i && s.slot_flash > 0
			rl.DrawRectangleRec(r, hot ? COL_ACCENT : COL_PANEL)
			label := fmt.ctprintf("%d", i == 9 ? 0 : i + 1)
			tw := measure_text(label, 13)
			draw_text(label, i32(px + (26 - f32(tw)) / 2), y + 5, 13, hot ? COL_BG : COL_MUTED)
		}
		sx := f32(14 + n * 31)
		if sx + 26 <= WIN_W - 14 {
			sr := rl.Rectangle{sx, f32(y), 26, 22}
			shot := s.shovel_flash > 0
			rl.DrawRectangleRec(sr, shot ? COL_ACCENT : COL_PANEL)
			rl.DrawRectangleLinesEx(sr, 1, COL_ACCENT_DIM)
			tw := measure_text("X", 13)
			draw_text("X", i32(sx + (26 - f32(tw)) / 2), y + 5, 13, shot ? COL_BG : COL_ACCENT)
		}
	}

	// --- auto collect ---
	y = 390
	rl.DrawLine(14, y, WIN_W - 14, y, COL_PANEL)
	y += 12
	draw_text("AUTO COLLECT", 14, y, 12, COL_MUTED)
	y += 20
	auto_rect := rl.Rectangle{14, f32(y), WIN_W - 28, 38}
	active_col := s.collect_flash > 0 ? COL_TEXT : COL_BG
	rl.DrawRectangleRec(auto_rect, s.auto_collect ? COL_ACCENT : COL_PANEL)
	rl.DrawRectangleLinesEx(auto_rect, 1, s.auto_collect ? COL_ACCENT : COL_ACCENT_DIM)
	label: cstring = s.auto_collect ? "ON  -  A to disable" : "OFF  -  A to enable"
	tw := measure_text(label, 15)
	draw_text(label, i32((WIN_W - f32(tw)) / 2), y + 11, 15, s.auto_collect ? active_col : COL_TEXT)
	if rl.CheckCollisionPointRec(rl.GetMousePosition(), auto_rect) &&
	   rl.IsMouseButtonPressed(.LEFT) {
		s.auto_collect = !s.auto_collect
	}

	// --- hide to tray ---
	tray_rect := rl.Rectangle{14, 468, WIN_W - 28, 30}
	tray_hover := rl.CheckCollisionPointRec(rl.GetMousePosition(), tray_rect)
	rl.DrawRectangleRec(tray_rect, COL_PANEL)
	rl.DrawRectangleLinesEx(tray_rect, 1, tray_hover ? COL_ACCENT : COL_ACCENT_DIM)
	tray_label: cstring = "Hide to Tray  -  Alt+H"
	tray_tw := measure_text(tray_label, 14)
	draw_text(
		tray_label,
		i32((WIN_W - f32(tray_tw)) / 2),
		476,
		14,
		tray_hover ? COL_TEXT : COL_MUTED,
	)
	if tray_hover && rl.IsMouseButtonPressed(.LEFT) {
		s.want_hide = true
	}

	// --- footer ---
	fy: i32 = WIN_H - 46
	rl.DrawLine(14, fy - 10, WIN_W - 14, fy - 10, COL_PANEL)
	draw_text("ALT forward   SHIFT+ALT back   ALT+H tray", 14, fy, 12, COL_MUTED)
	draw_text("A collect   1-9,0 plant   X shovel", 14, fy + 16, 12, COL_MUTED)
}

hide_to_tray :: proc(s: ^State, tray: ^Tray, rl_hwnd: win.HWND) {
	if s.hidden {
		return
	}
	if s.editing >= 0 {
		finish_speed_edit(s)
	}
	win.ShowWindow(rl_hwnd, win.SW_HIDE)
	tray_add_icon(tray)
	s.hidden = true
}

restore_from_tray :: proc(s: ^State, tray: ^Tray, aw: ^Alt_Watch, rl_hwnd: win.HWND) {
	if !s.hidden {
		return
	}
	tray_remove_icon(tray)
	win.ShowWindow(rl_hwnd, win.SW_SHOW)
	if win.IsIconic(rl_hwnd) {
		win.ShowWindow(rl_hwnd, win.SW_RESTORE)
	}
	win.SetForegroundWindow(rl_hwnd)
	s.hidden = false
	aw.settle_frames = max(aw.settle_frames, 48)
}

main :: proc() {
	rl.SetConfigFlags({.WINDOW_TOPMOST, .VSYNC_HINT})
	rl.InitWindow(WIN_W, WIN_H, "PvZ QoL Mod")
	rl_hwnd := win.HWND(rl.GetWindowHandle())
	// NOTE: deliberately no rl.CloseWindow().
	//
	// raylib and user32 both export a symbol named CloseWindow. We link with
	// /FORCE:MULTIPLE (raylib + Win32 in one binary is otherwise a duplicate
	// symbol error), and the linker keeps user32's version - so calling
	// rl.CloseWindow() here would invoke the Win32 CloseWindow(HWND) with no
	// argument. The OS reclaims the window on exit anyway.
	rl.SetTargetFPS(60)
	rl.SetExitKey(.KEY_NULL) // Esc must not close the window; it is a game key

	rl.GuiLoadStyleDefault()
	ui_font = rl.LoadFontFromMemory(".ttf", raw_data(ROBOTO_DATA), i32(len(ROBOTO_DATA)), 32, nil, 0)
	custom_font_loaded := rl.IsFontValid(ui_font)
	if custom_font_loaded {
		rl.SetTextureFilter(ui_font.texture, .BILINEAR)
	} else {
		ui_font = rl.GetFontDefault()
	}
	rl.GuiSetFont(ui_font)

	s: State
	s.steps = {1, 2, 3, 5}
	s.editing = -1
	for _, i in s.steps {
		reset_speed_text(&s, i)
	}
	s.status = "waiting for Plants vs. Zombies..."
	s.next_collect = time.tick_now()


	kw: Key_Watch
	kw.was_down = make(map[i32]bool)
	defer delete(kw.was_down)

	aw: Alt_Watch
	// Blank out ALT for the first couple of seconds. GLFW emits its synthetic
	// ALT a frame or two into the run, and if the game already holds foreground
	// GLFW's focus attempt fails - so IsWindowFocused() never flips and a
	// focus-triggered suppression never arms. A flat settle window is the only
	// thing that reliably covers it.
	aw.settle_frames = 240 // ~4s at 60fps

	tray: Tray
	tray_init(&tray)
	defer tray_destroy(&tray)

	reattach_at := time.tick_now()
	window_check_at := reattach_at

	for !rl.WindowShouldClose() && !tray.want_exit {
		tray_poll(&tray)
		if !tray.hotkey_registered {
			h_pressed := pressed(&kw, 'H')
			alt_down := (u16(win.GetAsyncKeyState(win.VK_MENU)) & 0x8000) != 0
			ctrl_down := (u16(win.GetAsyncKeyState(win.VK_CONTROL)) & 0x8000) != 0
			shift_down := (u16(win.GetAsyncKeyState(win.VK_SHIFT)) & 0x8000) != 0
			if h_pressed && alt_down && !ctrl_down && !shift_down {
				tray.want_toggle = true
			}
		}
		if tray.want_toggle {
			tray.want_toggle = false
			aw.dirty = true
			if s.hidden {
				restore_from_tray(&s, &tray, &aw, rl_hwnd)
			} else {
				hide_to_tray(&s, &tray, rl_hwnd)
			}
		}
		if tray.want_restore {
			tray.want_restore = false
			restore_from_tray(&s, &tray, &aw, rl_hwnd)
		}
		if s.want_hide {
			s.want_hide = false
			hide_to_tray(&s, &tray, rl_hwnd)
		}
		// (Re)attach on a timer so the tool survives the game restarting.
		if !s.connected &&
			time.duration_seconds(time.tick_diff(reattach_at, time.tick_now())) >= 0 {
			err := attach(&s.game)
			s.status = attach_error_message(err)
			s.connected = err == .None
			if s.connected {
				s.last_count = 0
				apply_current(&s)
				window_check_at = time.tick_now()
			}
			reattach_at = time.tick_add(time.tick_now(), 1 * time.Second)
		}

		if s.connected {
			// Fullscreen transitions can replace the HWND while the process stays alive.
			// Prefer the foreground window of this game immediately when it changes, and
			// fall back to EnumWindows if the cached or foreground handle is invalid.
			fg := win.GetForegroundWindow()
			fg_owner: u32
			if fg != nil {
				win.GetWindowThreadProcessId(fg, &fg_owner)
			}
			fg_is_game := fg != nil && fg_owner == s.game.pid
			if (fg_is_game && (!s.have_window || fg != s.window.hwnd)) ||
			   time.duration_seconds(time.tick_diff(window_check_at, time.tick_now())) >= 0 {
				if fg_is_game {
					if info, ok := refresh_window(fg); ok {
						s.window = info
						s.have_window = true
					} else {
						s.window, s.have_window = find_game_window(s.game.pid)
					}
				} else if s.have_window {
					if info, ok := refresh_window(s.window.hwnd); ok {
						s.window = info
					} else {
						s.window, s.have_window = find_game_window(s.game.pid)
					}
				} else {
					s.window, s.have_window = find_game_window(s.game.pid)
				}
				window_check_at = time.tick_add(time.tick_now(), 250 * time.Millisecond)
			}
			mode, mode_ok := read_i32(&s.game, s.game.object + OFF_GAME_MODE)
			scene, scene_ok := read_i32(&s.game, s.game.object + OFF_GAME_SCENE)
			_, board_ok := resolve_board(&s.game)
			s.zen_garden = mode_ok && mode == GAME_MODE_ZEN_GARDEN &&
			               scene_ok && scene == GAME_SCENE_PLAYING && board_ok
			if count, ok := get_seed_slot_count(&s.game); ok {
				s.plant_count = count
				s.have_seed_count = true
			} else {
				s.have_seed_count = false
			}
		}

		if !typing_in_gui(s.editing >= 0) {
			// ALT, not SPACE: space pauses Plants vs. Zombies.
			// Game focus only. Accepting our own panel's focus as well was tried
			// and reverted: GLFW's synthetic ALT fires precisely while the panel
			// is taking focus, so that reopened the spurious-cycle bug.
			alt_note_focus(&aw, !s.hidden && bool(rl.IsWindowFocused()))
			focused := s.have_window && game_is_focused(s.window)
			if direction := alt_cycle_direction(&aw, focused); direction != 0 {
				s.index = (s.index + direction + len(s.steps)) % len(s.steps)
				apply_current(&s)
			}
			if s.have_window {
				for key, i in SPEED_KEYS {
					if pressed(&kw, key) && focused {
						s.index = i
						apply_current(&s)
						aw.dirty = true
					}
				}
				if pressed(&kw, 'A') && focused {
					s.auto_collect = !s.auto_collect
				}
				for vk in i32('0') ..= i32('9') {
					if pressed(&kw, vk) {
						s.next_collect = time.tick_add(time.tick_now(), COLLECT_INPUT_GRACE)
						if slot, ok := vk_to_slot(vk); ok {
							if s.zen_garden {
								// Nine garden positions. Both toolbar layouts contain
								// x=45 within the first button, then advance by 70.
								scene, scene_ok := read_i32(&s.game, s.game.object + OFF_GAME_SCENE)
								board, board_ok := resolve_board(&s.game)
								if focused && scene_ok && scene == GAME_SCENE_PLAYING && board_ok && slot < 9 {
									paused, paused_ok := read_u8(&s.game, board + OFF_BOARD_PAUSED)
									if paused_ok && paused == 0 {
										click_board_point(&s.window, f32(45 + 70 * slot), 42)
									}
								}
								continue
							}
							s.last_slot_ok = select_plant(&s.game, &s.window, slot)
							s.last_slot = slot
							if s.last_slot_ok {
								s.slot_flash = 0.35
							}
						}
					}
				}
				if pressed(&kw, 'X') && s.have_seed_count && !s.zen_garden {
					s.next_collect = time.tick_add(time.tick_now(), COLLECT_INPUT_GRACE)
					if select_shovel(&s.window, int(s.plant_count)) {
						s.shovel_flash = 0.35
					}
				}
			}
		}

		kw.primed = true

		// Poll at 20 Hz. Coin::mIsBeingCollected suppresses repeat clicks after
		// the game consumes the posted mouse messages.
		now := time.tick_now()
		if s.auto_collect && s.connected && s.have_window &&
		   time.duration_seconds(time.tick_diff(s.next_collect, now)) >= 0 {
			if auto_collect_tick(&s.game, &s.window) > 0 {
				s.collect_flash = 0.16
			}
			s.next_collect = time.tick_add(now, 50 * time.Millisecond)
		}

		// Detect the game going away.
		if s.connected {
			if _, ok := get_speed(&s.game); !ok {
				detach(&s.game)
				s.connected = false
				s.zen_garden = false
				s.have_window = false
				s.have_seed_count = false
				s.status = "lost connection, waiting..."
			}
		}

		if s.hidden {
			time.sleep(16 * time.Millisecond)
		} else {
			if s.slot_flash > 0 {
				s.slot_flash -= rl.GetFrameTime()
			}
			if s.shovel_flash > 0 {
				s.shovel_flash -= rl.GetFrameTime()
			}
			if s.collect_flash > 0 {
				s.collect_flash -= rl.GetFrameTime()
			}

			update_measurement(&s)

			rl.BeginDrawing()
			draw_ui(&s)
			rl.EndDrawing()
		}

		free_all(context.temp_allocator)
	}

	// Leave the game at normal speed on the way out.
	if s.connected {
		set_speed(&s.game, 1.0)
	}
	detach(&s.game)
	if custom_font_loaded {
		rl.UnloadFont(ui_font)
	}
}
