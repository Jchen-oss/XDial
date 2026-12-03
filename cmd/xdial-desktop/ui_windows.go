//go:build windows

package main

import (
	"context"
	"errors"
	"runtime"
	"sync"
	"time"
	"unsafe"

	"github.com/kafeifei/xdial/core/windowsdesktop"
	"golang.org/x/sys/windows"
)

const (
	wmDestroy = 0x0002
	wmClose   = 0x0010
	wmCommand = 0x0111
	wmTimer   = 0x0113
	wmApp     = 0x8000
	wmResult  = wmApp + 2

	idConnect    = 1
	idDisconnect = 2
	idRefresh    = 3

	wsOverlapped = 0x00CF0000
	wsVisible    = 0x10000000
	wsChild      = 0x40000000

	nimAdd     = 0
	nimModify  = 1
	nimDelete  = 2
	nifMessage = 1
	nifIcon    = 2
	nifTip     = 4
)

var (
	user32  = windows.NewLazySystemDLL("user32.dll")
	shell32 = windows.NewLazySystemDLL("shell32.dll")

	procRegisterClass = user32.NewProc("RegisterClassExW")
	procCreateWindow  = user32.NewProc("CreateWindowExW")
	procDefWindowProc = user32.NewProc("DefWindowProcW")
	procGetMessage    = user32.NewProc("GetMessageW")
	procTranslate     = user32.NewProc("TranslateMessage")
	procDispatch      = user32.NewProc("DispatchMessageW")
	procShowWindow    = user32.NewProc("ShowWindow")
	procSetText       = user32.NewProc("SetWindowTextW")
	procPostQuit      = user32.NewProc("PostQuitMessage")
	procPostMessage   = user32.NewProc("PostMessageW")
	procLoadIcon      = user32.NewProc("LoadIconW")
	procLoadCursor    = user32.NewProc("LoadCursorW")
	procSetTimer      = user32.NewProc("SetTimer")
	procDestroy       = user32.NewProc("DestroyWindow")
	procNotify        = shell32.NewProc("Shell_NotifyIconW")

	wndProc = windows.NewCallback(windowProc)
	desktop desktopState
	uiMu    sync.Mutex
	uiBusy  bool
	uiView  windowsdesktop.View
	uiNote  string
)

type desktopState struct {
	ctrl   *windowsdesktop.Controller
	hwnd   windows.Handle
	status windows.Handle
	detail windows.Handle
	scene  windows.Handle
}

type wndClassEx struct {
	Size       uint32
	Style      uint32
	WndProc    uintptr
	ClsExtra   int32
	WndExtra   int32
	Instance   windows.Handle
	Icon       windows.Handle
	Cursor     windows.Handle
	Background windows.Handle
	MenuName   *uint16
	ClassName  *uint16
	IconSm     windows.Handle
}

type point struct{ X, Y int32 }

type msg struct {
	HWND    windows.Handle
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Point   point
}

type notifyIcon struct {
	Size     uint32
	Wnd      windows.Handle
	ID       uint32
	Flags    uint32
	Callback uint32
	Icon     windows.Handle
	Tip      [128]uint16
}

func runUI(dir string, endpoint windowsdesktop.Endpoint) error {
	runtime.LockOSThread()
	controller, err := openController(dir, endpoint)
	if err != nil {
		return err
	}
	desktop.ctrl = controller
	class, _ := windows.UTF16PtrFromString("XDialDesktop")
	icon, _, _ := procLoadIcon.Call(0, 32512)
	cursor, _, _ := procLoadCursor.Call(0, 32512)
	wc := wndClassEx{
		Size: uint32(unsafe.Sizeof(wndClassEx{})), WndProc: wndProc, Icon: windows.Handle(icon),
		Cursor: windows.Handle(cursor), Background: 6, ClassName: class,
	}
	if atom, _, err := procRegisterClass.Call(uintptr(unsafe.Pointer(&wc))); atom == 0 {
		return err
	}
	title, _ := windows.UTF16PtrFromString("XDial")
	hwnd, _, err := procCreateWindow.Call(0, uintptr(unsafe.Pointer(class)), uintptr(unsafe.Pointer(title)),
		wsOverlapped|wsVisible, 80, 80, 520, 280, 0, 0, 0, 0)
	if hwnd == 0 {
		return err
	}
	desktop.hwnd = windows.Handle(hwnd)
	createChild(hwnd, "STATIC", "", 16, 16, 480, 48, 0)
	desktop.status = lastChild
	createChild(hwnd, "STATIC", "", 16, 72, 480, 72, 0)
	desktop.detail = lastChild
	createChild(hwnd, "STATIC", "", 16, 150, 480, 24, 0)
	desktop.scene = lastChild
	createChild(hwnd, "BUTTON", "连接", 16, 190, 100, 32, idConnect)
	createChild(hwnd, "BUTTON", "断开", 128, 190, 100, 32, idDisconnect)
	createChild(hwnd, "BUTTON", "刷新", 240, 190, 100, 32, idRefresh)
	addTray()
	procSetTimer.Call(hwnd, 1, 2000, 0)
	refreshWindow()
	var message msg
	for {
		ret, _, _ := procGetMessage.Call(uintptr(unsafe.Pointer(&message)), 0, 0, 0)
		if int32(ret) <= 0 {
			break
		}
		procTranslate.Call(uintptr(unsafe.Pointer(&message)))
		procDispatch.Call(uintptr(unsafe.Pointer(&message)))
	}
	return nil
}

var lastChild windows.Handle

func createChild(parent uintptr, className, label string, x, y, w, h int32, id uintptr) {
	class, _ := windows.UTF16PtrFromString(className)
	text, _ := windows.UTF16PtrFromString(label)
	child, _, _ := procCreateWindow.Call(0, uintptr(unsafe.Pointer(class)), uintptr(unsafe.Pointer(text)),
		wsChild|wsVisible, uintptr(x), uintptr(y), uintptr(w), uintptr(h), parent, id, 0, 0)
	lastChild = windows.Handle(child)
}

func windowProc(hwnd, message, wparam, lparam uintptr) uintptr {
	switch uint32(message) {
	case wmCommand:
		switch wparam & 0xffff {
		case idConnect:
			runAction("connect")
		case idDisconnect:
			runAction("disconnect")
		case idRefresh:
			refreshWindow()
		}
		return 0
	case wmTimer:
		startRefresh()
		return 0
	case wmApp:
		procShowWindow.Call(uintptr(desktop.hwnd), 5)
		startRefresh()
		return 0
	case wmResult:
		applyView()
		return 0
	case wmClose:
		removeTray()
		procDestroy.Call(hwnd)
		return 0
	case wmDestroy:
		removeTray()
		procPostQuit.Call(0)
		return 0
	}
	ret, _, _ := procDefWindowProc.Call(hwnd, message, wparam, lparam)
	return ret
}

func runAction(command string) {
	if desktop.ctrl == nil {
		return
	}
	startWork(func() (windowsdesktop.View, error) {
		ctx, cancel := context.WithTimeout(context.Background(), windowsdesktop.CallBudget())
		defer cancel()
		switch command {
		case "connect":
			return desktop.ctrl.Connect(ctx)
		case "disconnect":
			return desktop.ctrl.Disconnect(ctx)
		default:
			return desktop.ctrl.Snapshot(ctx), nil
		}
	})
}

func startRefresh() {
	startWork(func() (windowsdesktop.View, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		return desktop.ctrl.Snapshot(ctx), nil
	})
}

func startWork(fn func() (windowsdesktop.View, error)) {
	uiMu.Lock()
	if uiBusy || desktop.hwnd == 0 || desktop.ctrl == nil {
		uiMu.Unlock()
		return
	}
	uiBusy = true
	uiMu.Unlock()
	go func() {
		view, err := fn()
		uiMu.Lock()
		uiBusy = false
		uiView = view
		if err != nil {
			var op *windowsdesktop.OpError
			if errors.As(err, &op) && op.Code != "" {
				uiNote = op.Code
			} else {
				uiNote = err.Error()
			}
		} else if view.Code != "" && view.Code != "ok" {
			uiNote = view.Code
		}
		uiMu.Unlock()
		procPostMessage.Call(uintptr(desktop.hwnd), wmResult, 0, 0)
	}()
}

func refreshWindow() { startRefresh() }

func applyView() {
	uiMu.Lock()
	view := uiView
	note := uiNote
	uiMu.Unlock()
	setText(desktop.status, view.StatusText())
	detail := view.IngressText()
	if note != "" && note != view.Code {
		if text := windowsdesktop.Explain(note); text != "" {
			detail = note + "\n" + text + "\n" + detail
		} else {
			detail = note + "\n" + detail
		}
	}
	if view.Code != "" && view.Code != "ok" {
		if text := windowsdesktop.Explain(view.Code); text != "" && text != detail {
			detail = view.Code + "\n" + text
		}
	}
	setText(desktop.detail, detail)
	active := ""
	for _, scene := range view.Scenarios {
		if scene.Active {
			active = scene.Name
		}
	}
	if active == "" {
		active = "没有已选场景"
	}
	setText(desktop.scene, "场景："+active)
	updateTray(view.StatusText())
}

func setText(hwnd windows.Handle, text string) {
	if hwnd == 0 {
		return
	}
	ptr, _ := windows.UTF16PtrFromString(text)
	procSetText.Call(uintptr(hwnd), uintptr(unsafe.Pointer(ptr)))
}

func addTray() {
	icon, _, _ := procLoadIcon.Call(0, 32512)
	n := notifyIcon{Size: uint32(unsafe.Sizeof(notifyIcon{})), Wnd: desktop.hwnd, ID: 1, Flags: nifMessage | nifIcon | nifTip, Callback: wmApp, Icon: windows.Handle(icon)}
	copyTip(&n, "XDial")
	procNotify.Call(nimAdd, uintptr(unsafe.Pointer(&n)))
}

func updateTray(text string) {
	n := notifyIcon{Size: uint32(unsafe.Sizeof(notifyIcon{})), Wnd: desktop.hwnd, ID: 1, Flags: nifTip}
	copyTip(&n, text)
	procNotify.Call(nimModify, uintptr(unsafe.Pointer(&n)))
}

func removeTray() {
	n := notifyIcon{Size: uint32(unsafe.Sizeof(notifyIcon{})), Wnd: desktop.hwnd, ID: 1}
	procNotify.Call(nimDelete, uintptr(unsafe.Pointer(&n)))
}

func copyTip(n *notifyIcon, text string) {
	encoded, _ := windows.UTF16FromString(text)
	if len(encoded) > len(n.Tip) {
		encoded = encoded[:len(n.Tip)-1]
		encoded = append(encoded, 0)
	}
	copy(n.Tip[:], encoded)
}
