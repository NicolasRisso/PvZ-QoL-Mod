package pvzspeed

import win "core:sys/windows"

WM_TRAYICON :: win.WM_APP + 1
ID_TRAY_SHOW :: 1001
ID_TRAY_EXIT :: 1002
HOTKEY_TOGGLE_ID :: 1
MOD_ALT :: 0x0001
MOD_NOREPEAT :: 0x4000

Tray :: struct {
	hwnd:              win.HWND,
	hinst:             win.HINSTANCE,
	icon:              win.HICON,
	nid:               win.NOTIFYICONDATAW,
	icon_added:        bool,
	hotkey_registered: bool,
	want_toggle:       bool,
	want_restore:      bool,
	want_exit:         bool,
}

@(private = "file")
tray_wnd_proc :: proc "system" (
	hwnd: win.HWND,
	msg: win.UINT,
	wparam: win.WPARAM,
	lparam: win.LPARAM,
) -> win.LRESULT {
	t := (^Tray)(uintptr(win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)))
	if t != nil {
		switch msg {
		case win.WM_HOTKEY:
			if wparam == HOTKEY_TOGGLE_ID {
				t.want_toggle = true
				return 0
			}
		case WM_TRAYICON:
			switch win.UINT(lparam & 0xFFFF) {
			case win.WM_LBUTTONUP, win.WM_LBUTTONDBLCLK:
				t.want_restore = true
				return 0
			case win.WM_RBUTTONUP:
				pt: win.POINT
				win.GetCursorPos(&pt)
				menu := win.CreatePopupMenu()
				if menu != nil {
					win.AppendMenuW(menu, win.MF_STRING, ID_TRAY_SHOW, win.L("Show"))
					win.AppendMenuW(menu, win.MF_SEPARATOR, 0, nil)
					win.AppendMenuW(menu, win.MF_STRING, ID_TRAY_EXIT, win.L("Exit"))
					win.SetForegroundWindow(hwnd)
					cmd := win.TrackPopupMenu(
						menu,
						win.TPM_RETURNCMD | win.TPM_RIGHTBUTTON,
						pt.x,
						pt.y,
						0,
						hwnd,
						nil,
					)
					win.PostMessageW(hwnd, win.WM_NULL, 0, 0)
					win.DestroyMenu(menu)
					if cmd == ID_TRAY_SHOW {
						t.want_restore = true
					} else if cmd == ID_TRAY_EXIT {
						t.want_exit = true
					}
				}
				return 0
			}
		}
	}
	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

tray_init :: proc(t: ^Tray) -> bool {
	t.hinst = win.HINSTANCE(win.GetModuleHandleW(nil))

	wc := win.WNDCLASSEXW {
		cbSize        = size_of(win.WNDCLASSEXW),
		lpfnWndProc   = tray_wnd_proc,
		hInstance     = t.hinst,
		lpszClassName = win.L("PvZQoLModTrayWindow"),
	}
	if win.RegisterClassExW(&wc) == 0 {
		return false
	}

	t.hwnd = win.CreateWindowExW(
		0,
		win.L("PvZQoLModTrayWindow"),
		win.L("PvZ QoL Mod"),
		0,
		0,
		0,
		0,
		0,
		win.HWND_MESSAGE,
		nil,
		t.hinst,
		nil,
	)
	if t.hwnd == nil {
		win.UnregisterClassW(win.L("PvZQoLModTrayWindow"), t.hinst)
		return false
	}

	win.SetWindowLongPtrW(t.hwnd, win.GWLP_USERDATA, win.LONG_PTR(uintptr(t)))

	// Try executable icon resource #1 first; fall back to standard app icon.
	t.icon = win.LoadIconW(t.hinst, transmute(win.LPCWSTR)uintptr(1))
	if t.icon == nil {
		t.icon = win.LoadIconW(nil, win.LPCWSTR(win._IDI_APPLICATION))
	}

	t.nid = win.NOTIFYICONDATAW {
		cbSize           = size_of(win.NOTIFYICONDATAW),
		hWnd             = t.hwnd,
		uID              = 1,
		uFlags           = win.NIF_MESSAGE | win.NIF_ICON | win.NIF_TIP,
		uCallbackMessage = WM_TRAYICON,
		hIcon            = t.icon,
	}
	_ = win.utf8_to_utf16_buf(t.nid.szTip[:len(t.nid.szTip) - 1], "PvZ QoL Mod (Alt+H)")

	t.hotkey_registered = bool(
		win.RegisterHotKey(t.hwnd, HOTKEY_TOGGLE_ID, MOD_ALT | MOD_NOREPEAT, 'H'),
	)
	return true
}

tray_add_icon :: proc(t: ^Tray) {
	if t.hwnd == nil || t.icon_added {
		return
	}
	if win.Shell_NotifyIconW(win.NIM_ADD, &t.nid) {
		t.icon_added = true
	}
}

tray_remove_icon :: proc(t: ^Tray) {
	if t.hwnd == nil || !t.icon_added {
		return
	}
	win.Shell_NotifyIconW(win.NIM_DELETE, &t.nid)
	t.icon_added = false
}

tray_poll :: proc(t: ^Tray) {
	if t.hwnd == nil {
		return
	}
	msg: win.MSG
	for win.PeekMessageW(&msg, t.hwnd, 0, 0, win.PM_REMOVE) {
		win.TranslateMessage(&msg)
		win.DispatchMessageW(&msg)
	}
}

tray_destroy :: proc(t: ^Tray) {
	if t.hwnd == nil {
		return
	}
	tray_remove_icon(t)
	if t.hotkey_registered {
		win.UnregisterHotKey(t.hwnd, HOTKEY_TOGGLE_ID)
		t.hotkey_registered = false
	}
	win.DestroyWindow(t.hwnd)
	t.hwnd = nil
	win.UnregisterClassW(win.L("PvZQoLModTrayWindow"), t.hinst)
}
