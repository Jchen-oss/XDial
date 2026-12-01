//go:build linux && !android

package main

/*
#cgo LDFLAGS: -ldl
#include <dlfcn.h>
#include <stdlib.h>

typedef struct xdial_list {
	void *data;
	struct xdial_list *next;
	struct xdial_list *prev;
} xdial_list;

static void *libgtk;
static void *libindicator;
static int (*p_gtk_init_check)(int *, char ***);
static void *(*p_window_new)(int);
static void (*p_window_set_title)(void *, const char *);
static void (*p_window_set_default_size)(void *, int, int);
static void (*p_window_present)(void *);
static void (*p_widget_show)(void *);
static void (*p_widget_show_all)(void *);
static void (*p_widget_hide)(void *);
static void (*p_widget_destroy)(void *);
static void (*p_widget_set_name)(void *, const char *);
static const char *(*p_widget_get_name)(void *);
static void (*p_widget_set_size_request)(void *, int, int);
static void (*p_container_add)(void *, void *);
static void (*p_container_set_border_width)(void *, unsigned);
static void *(*p_container_get_children)(void *);
static void *(*p_box_new)(int, int);
static void (*p_box_pack_start)(void *, void *, int, int, unsigned);
static void *(*p_button_new_with_label)(const char *);
static void (*p_button_set_label)(void *, const char *);
static void *(*p_label_new)(const char *);
static void (*p_label_set_text)(void *, const char *);
static void (*p_label_set_line_wrap)(void *, int);
static void *(*p_scrolled_window_new)(void *, void *);
static void *(*p_list_box_new)(void);
static void (*p_list_box_insert)(void *, void *, int);
static void *(*p_list_box_row_new)(void);
static void (*p_list_box_select_row)(void *, void *);
static void *(*p_dialog_new)(void);
static void *(*p_dialog_add_button)(void *, const char *, int);
static void *(*p_dialog_get_content_area)(void *);
static int (*p_dialog_run)(void *);
static void *(*p_file_chooser_widget_new)(int);
static char *(*p_file_chooser_get_filename)(void *);
static void (*p_g_free)(void *);
static void (*p_g_list_free)(void *);
static unsigned long (*p_signal_connect)(void *, const char *, void *, void *, void *, int);
static unsigned (*p_timeout_add)(unsigned, int (*)(void *), void *);
static int (*p_threads_add_idle)(int (*)(void *), void *);
static void (*p_gtk_main)(void);
static void (*p_gtk_main_quit)(void);
static void *(*p_menu_new)(void);
static void *(*p_menu_item_new)(const char *);
static void (*p_menu_item_set_label)(void *, const char *);
static void *(*p_separator_new)(void);
static void *(*p_radio_new)(void *, const char *);
static void *(*p_radio_group)(void *);
static void (*p_check_set_active)(void *, int);
static void (*p_menu_shell_append)(void *, void *);
static void *(*p_indicator_new)(const char *, const char *, int);
static void (*p_indicator_set_status)(void *, int);
static void (*p_indicator_set_menu)(void *, void *);
static void (*p_indicator_set_icon)(void *, const char *);
static void (*p_indicator_set_title)(void *, const char *);

extern void xdialActivate(void *widget, void *data);
extern int xdialDelete(void *widget, void *event, void *data);
extern void xdialRowSelected(void *box, void *row, void *data);
extern int xdialTick(void *data);
extern int xdialIdle(void *data);

static int load_sym(void *handle, const char *name, void **dest) {
	*dest = dlsym(handle, name);
	return *dest == 0;
}

static const char *load_ui(void) {
	libgtk = dlopen("libgtk-3.so.0", RTLD_NOW | RTLD_GLOBAL);
	if (!libgtk) return dlerror();
	if (load_sym(libgtk, "gtk_init_check", (void **)&p_gtk_init_check) ||
		load_sym(libgtk, "gtk_window_new", (void **)&p_window_new) ||
		load_sym(libgtk, "gtk_window_set_title", (void **)&p_window_set_title) ||
		load_sym(libgtk, "gtk_window_set_default_size", (void **)&p_window_set_default_size) ||
		load_sym(libgtk, "gtk_window_present", (void **)&p_window_present) ||
		load_sym(libgtk, "gtk_widget_show", (void **)&p_widget_show) ||
		load_sym(libgtk, "gtk_widget_show_all", (void **)&p_widget_show_all) ||
		load_sym(libgtk, "gtk_widget_hide", (void **)&p_widget_hide) ||
		load_sym(libgtk, "gtk_widget_destroy", (void **)&p_widget_destroy) ||
		load_sym(libgtk, "gtk_widget_set_name", (void **)&p_widget_set_name) ||
		load_sym(libgtk, "gtk_widget_get_name", (void **)&p_widget_get_name) ||
		load_sym(libgtk, "gtk_widget_set_size_request", (void **)&p_widget_set_size_request) ||
		load_sym(libgtk, "gtk_container_add", (void **)&p_container_add) ||
		load_sym(libgtk, "gtk_container_set_border_width", (void **)&p_container_set_border_width) ||
		load_sym(libgtk, "gtk_container_get_children", (void **)&p_container_get_children) ||
		load_sym(libgtk, "gtk_box_new", (void **)&p_box_new) ||
		load_sym(libgtk, "gtk_box_pack_start", (void **)&p_box_pack_start) ||
		load_sym(libgtk, "gtk_button_new_with_label", (void **)&p_button_new_with_label) ||
		load_sym(libgtk, "gtk_button_set_label", (void **)&p_button_set_label) ||
		load_sym(libgtk, "gtk_label_new", (void **)&p_label_new) ||
		load_sym(libgtk, "gtk_label_set_text", (void **)&p_label_set_text) ||
		load_sym(libgtk, "gtk_label_set_line_wrap", (void **)&p_label_set_line_wrap) ||
		load_sym(libgtk, "gtk_scrolled_window_new", (void **)&p_scrolled_window_new) ||
		load_sym(libgtk, "gtk_list_box_new", (void **)&p_list_box_new) ||
		load_sym(libgtk, "gtk_list_box_insert", (void **)&p_list_box_insert) ||
		load_sym(libgtk, "gtk_list_box_row_new", (void **)&p_list_box_row_new) ||
		load_sym(libgtk, "gtk_list_box_select_row", (void **)&p_list_box_select_row) ||
		load_sym(libgtk, "gtk_dialog_new", (void **)&p_dialog_new) ||
		load_sym(libgtk, "gtk_dialog_add_button", (void **)&p_dialog_add_button) ||
		load_sym(libgtk, "gtk_dialog_get_content_area", (void **)&p_dialog_get_content_area) ||
		load_sym(libgtk, "gtk_dialog_run", (void **)&p_dialog_run) ||
		load_sym(libgtk, "gtk_file_chooser_widget_new", (void **)&p_file_chooser_widget_new) ||
		load_sym(libgtk, "gtk_file_chooser_get_filename", (void **)&p_file_chooser_get_filename) ||
		load_sym(libgtk, "g_free", (void **)&p_g_free) ||
		load_sym(libgtk, "g_list_free", (void **)&p_g_list_free) ||
		load_sym(libgtk, "g_signal_connect_data", (void **)&p_signal_connect) ||
		load_sym(libgtk, "g_timeout_add", (void **)&p_timeout_add) ||
		load_sym(libgtk, "gdk_threads_add_idle", (void **)&p_threads_add_idle) ||
		load_sym(libgtk, "gtk_main", (void **)&p_gtk_main) ||
		load_sym(libgtk, "gtk_main_quit", (void **)&p_gtk_main_quit) ||
		load_sym(libgtk, "gtk_menu_new", (void **)&p_menu_new) ||
		load_sym(libgtk, "gtk_menu_item_new_with_label", (void **)&p_menu_item_new) ||
		load_sym(libgtk, "gtk_menu_item_set_label", (void **)&p_menu_item_set_label) ||
		load_sym(libgtk, "gtk_separator_menu_item_new", (void **)&p_separator_new) ||
		load_sym(libgtk, "gtk_radio_menu_item_new_with_label", (void **)&p_radio_new) ||
		load_sym(libgtk, "gtk_radio_menu_item_get_group", (void **)&p_radio_group) ||
		load_sym(libgtk, "gtk_check_menu_item_set_active", (void **)&p_check_set_active) ||
		load_sym(libgtk, "gtk_menu_shell_append", (void **)&p_menu_shell_append)) {
		return dlerror();
	}
	libindicator = dlopen("libayatana-appindicator3.so.1", RTLD_NOW | RTLD_GLOBAL);
	if (!libindicator) return dlerror();
	if (load_sym(libindicator, "app_indicator_new", (void **)&p_indicator_new) ||
		load_sym(libindicator, "app_indicator_set_status", (void **)&p_indicator_set_status) ||
		load_sym(libindicator, "app_indicator_set_menu", (void **)&p_indicator_set_menu) ||
		load_sym(libindicator, "app_indicator_set_icon", (void **)&p_indicator_set_icon) ||
		load_sym(libindicator, "app_indicator_set_title", (void **)&p_indicator_set_title)) {
		return dlerror();
	}
	return 0;
}

static int init_check(void) {
	return p_gtk_init_check(0, 0);
}
static void bind_activate(void *widget) { p_signal_connect(widget, "activate", (void *)xdialActivate, 0, 0, 0); }
static void bind_clicked(void *widget) { p_signal_connect(widget, "clicked", (void *)xdialActivate, 0, 0, 0); }
static void bind_delete(void *widget) { p_signal_connect(widget, "delete-event", (void *)xdialDelete, 0, 0, 0); }
static void bind_row(void *widget) { p_signal_connect(widget, "row-selected", (void *)xdialRowSelected, 0, 0, 0); }
static void *new_window(void) { return p_window_new(0); }
static void set_window_title(void *w, const char *t) { p_window_set_title(w, t); }
static void set_window_size(void *w, int width, int height) { p_window_set_default_size(w, width, height); }
static void *new_box(int orient, int spacing) { return p_box_new(orient, spacing); }
static void set_border(void *w, unsigned width) { p_container_set_border_width(w, width); }
static void add_child(void *parent, void *child) { p_container_add(parent, child); }
static void *new_label(void) { return p_label_new(""); }
static void set_text(void *w, const char *t) { p_label_set_text(w, t); }
static void set_wrap(void *w) { p_label_set_line_wrap(w, 1); }
static void *new_scroll(void) { return p_scrolled_window_new(0, 0); }
static void set_size(void *w, int width, int height) { p_widget_set_size_request(w, width, height); }
static void *new_list(void) { return p_list_box_new(); }
static void *new_button(void) { return p_button_new_with_label(""); }
static void set_button_label(void *w, const char *t) { p_button_set_label(w, t); }
static void set_widget_name(void *w, const char *t) { p_widget_set_name(w, t); }
static const char *widget_name(void *w) { return w ? p_widget_get_name(w) : ""; }
static void pack(void *box, void *child, int expand) { p_box_pack_start(box, child, expand, expand, 0); }
static void *new_indicator(const char *id, const char *icon) { return p_indicator_new(id, icon, 0); }
static void set_indicator_title(void *w, const char *t) { p_indicator_set_title(w, t); }
// ACTIVE is 1. PASSIVE 0 hides the icon.
static void set_indicator_status(void *w) { p_indicator_set_status(w, 1); }
static void set_indicator_icon(void *w, const char *icon) { p_indicator_set_icon(w, icon); }
static void set_indicator_menu(void *w, void *menu) { p_indicator_set_menu(w, menu); }
static void clear_box(void *box) {
	xdial_list *list = (xdial_list *)p_container_get_children(box);
	for (xdial_list *item = list; item; item = item->next) p_widget_destroy(item->data);
	p_g_list_free(list);
}
static void *new_row(void) { return p_list_box_row_new(); }
static void show_all(void *w) { p_widget_show_all(w); }
static void show_widget(void *w) { p_widget_show(w); }
static void insert_row(void *list, void *row) { p_list_box_insert(list, row, -1); }
static void select_row(void *list, void *row) { p_list_box_select_row(list, row); }
static void *new_menu(void) { return p_menu_new(); }
static void *new_separator(void) { return p_separator_new(); }
static void append_menu(void *menu, void *item) { p_menu_shell_append(menu, item); }
static void *new_radio(void *group) { return p_radio_new(group, ""); }
static void *radio_group(void *item) { return p_radio_group(item); }
static void set_check_active(void *item) { p_check_set_active(item, 1); }
static void *new_menu_item(void) { return p_menu_item_new(""); }
static void set_menu_label(void *item, const char *t) { p_menu_item_set_label(item, t); }
static void destroy_widget(void *w) { p_widget_destroy(w); }
static void free_path(char *p) { p_g_free(p); }
static void present_window(void *w) { p_window_present(w); }
static void hide_window(void *w) { p_widget_hide(w); }
static void quit_ui(void) { p_gtk_main_quit(); }
static void run_main(void) { p_gtk_main(); }
static void add_timeout(void) { p_timeout_add(1000, xdialTick, 0); }
static void add_idle_quit(void) { p_threads_add_idle(xdialIdle, 0); }

static int confirm_dialog(void *parent, const char *text) {
	(void)parent;
	void *dialog = p_dialog_new();
	p_window_set_title(dialog, "确认");
	p_dialog_add_button(dialog, "取消", -6);
	p_dialog_add_button(dialog, "确定", -5);
	void *label = p_label_new(text);
	p_label_set_line_wrap(label, 1);
	p_container_add(p_dialog_get_content_area(dialog), label);
	p_widget_show(label);
	int response = p_dialog_run(dialog);
	p_widget_destroy(dialog);
	return response == -5;
}
static char *choose_file(void) {
	void *dialog = p_dialog_new();
	p_window_set_title(dialog, "导入配置");
	p_dialog_add_button(dialog, "取消", -6);
	p_dialog_add_button(dialog, "打开", -5);
	void *chooser = p_file_chooser_widget_new(0);
	p_widget_set_size_request(chooser, 480, 320);
	p_container_add(p_dialog_get_content_area(dialog), chooser);
	p_widget_show(chooser);
	int response = p_dialog_run(dialog);
	char *path = 0;
	if (response == -5) path = p_file_chooser_get_filename(chooser);
	p_widget_destroy(dialog);
	return path;
}
*/
import "C"
import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"github.com/kafeifei/xdial/core/linuxdesktop"
)

type desktopUI struct {
	controller *linuxdesktop.Controller
	window     unsafe.Pointer
	status     unsafe.Pointer
	action     unsafe.Pointer
	detail     unsafe.Pointer
	list       unsafe.Pointer
	indicator  unsafe.Pointer
	suppress   bool
	signature  string
	notice     string
	last       linuxdesktop.View
}

var desktop desktopUI

func runProbe() error {
	runtime.LockOSThread()
	if err := loadUI(); err != nil {
		return err
	}
	window, _, _, _, _, err := buildWindow()
	if err != nil {
		return err
	}
	C.destroy_widget(window)
	return nil
}

func runUI(dir, socket string) error {
	runtime.LockOSThread()
	lock, err := lockDesktop(dir)
	if err != nil {
		return err
	}
	defer lock.Close()
	store, err := linuxdesktop.LoadOrCreate(dir, linuxdesktop.Keyring{})
	if err != nil {
		return err
	}
	desktop.controller = linuxdesktop.New(store, linuxdesktop.ServiceClient{Socket: socket, ServerUID: 0})
	if err = loadUI(); err != nil {
		return err
	}
	window, status, action, detail, list, err := buildWindow()
	if err != nil {
		return err
	}
	desktop.window = window
	desktop.status = status
	desktop.action = action
	desktop.detail = detail
	desktop.list = list
	indicator, err := buildIndicator()
	if err != nil {
		return err
	}
	desktop.indicator = indicator
	refreshUI()
	C.add_timeout()
	C.show_all(window)
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-signals
		C.add_idle_quit()
	}()
	C.run_main()
	return nil
}

func loadUI() error {
	if msg := C.load_ui(); msg != nil {
		return fmt.Errorf("界面库不可用：%s", C.GoString(msg))
	}
	if C.init_check() == 0 {
		return fmt.Errorf("无法连接桌面会话")
	}
	return nil
}

func buildWindow() (window, status, action, detail, list unsafe.Pointer, err error) {
	window = unsafe.Pointer(C.new_window())
	if window == nil {
		return nil, nil, nil, nil, nil, fmt.Errorf("无法创建窗口")
	}
	setWindowTitle(window, "XDial")
	C.set_window_size(window, 440, 560)
	C.bind_delete(window)
	box := C.new_box(1, 8)
	C.set_border(box, 16)
	C.add_child(window, box)
	title := C.new_label()
	setText(unsafe.Pointer(title), "XDial")
	statusP := C.new_label()
	detailP := C.new_label()
	C.set_wrap(detailP)
	scroll := C.new_scroll()
	C.set_size(scroll, 400, 280)
	listP := C.new_list()
	C.add_child(scroll, listP)
	C.bind_row(listP)
	buttons := C.new_box(0, 8)
	actionP := C.new_button()
	setWidgetName(unsafe.Pointer(actionP), "action:connect")
	C.bind_clicked(actionP)
	importButton := C.new_button()
	setWidgetName(unsafe.Pointer(importButton), "action:import")
	setButtonLabel(unsafe.Pointer(importButton), "导入配置")
	C.bind_clicked(importButton)
	C.pack(box, title, 0)
	C.pack(box, statusP, 0)
	C.pack(box, detailP, 0)
	C.pack(box, scroll, 1)
	C.pack(box, buttons, 0)
	C.pack(buttons, actionP, 1)
	C.pack(buttons, importButton, 0)
	return window, unsafe.Pointer(statusP), unsafe.Pointer(actionP), unsafe.Pointer(detailP), unsafe.Pointer(listP), nil
}

func buildIndicator() (unsafe.Pointer, error) {
	var indicator unsafe.Pointer
	withCString("xdial-desktop", func(id *C.char) {
		withCString("network-offline", func(icon *C.char) {
			indicator = unsafe.Pointer(C.new_indicator(id, icon))
		})
	})
	if indicator == nil {
		return nil, fmt.Errorf("无法创建托盘")
	}
	withCString("XDial", func(title *C.char) { C.set_indicator_title(indicator, title) })
	C.set_indicator_status(indicator)
	return indicator, nil
}

func refreshUI() {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	view := desktop.controller.Snapshot(ctx)
	desktop.last = view
	setText(desktop.status, view.StatusText())
	setButtonLabel(desktop.action, view.ActionText())
	detail := desktop.notice
	if detail == "" {
		detail = linuxdesktop.Explain(view.Code)
		if view.Code != "" && view.Code != "ok" {
			if detail != "" {
				detail = view.Code + "\n" + detail
			} else {
				detail = view.Code
			}
		}
	}
	setText(desktop.detail, detail)
	signature := view.Phase + "\n" + view.ActionText()
	for _, scene := range view.Scenarios {
		mark := "0"
		if scene.Active {
			mark = "1"
		}
		signature += "\n" + mark + scene.ID + scene.Name
	}
	if signature != desktop.signature {
		desktop.signature = signature
		rebuildList(view)
		rebuildMenu(view)
	}
	icon := "network-offline"
	switch view.Phase {
	case "connected":
		icon = "network-vpn"
	case "connecting", "waiting_network", "backoff":
		icon = "network-idle"
	case "failed":
		icon = "network-error"
	}
	withCString(icon, func(value *C.char) { C.set_indicator_icon(desktop.indicator, value) })
}

func rebuildList(view linuxdesktop.View) {
	desktop.suppress = true
	defer func() { desktop.suppress = false }()
	C.clear_box(desktop.list)
	var selected unsafe.Pointer
	for _, scene := range view.Scenarios {
		row := C.new_row()
		setWidgetName(unsafe.Pointer(row), "scenario:"+scene.ID)
		label := C.new_label()
		setText(unsafe.Pointer(label), scene.Name)
		C.add_child(row, label)
		C.show_all(row)
		C.insert_row(desktop.list, row)
		if scene.Active {
			selected = unsafe.Pointer(row)
		}
	}
	if selected != nil {
		C.select_row(desktop.list, selected)
	}
}

func rebuildMenu(view linuxdesktop.View) {
	menu := C.new_menu()
	appendAction(menu, "打开", "action:open")
	appendAction(menu, view.ActionText(), "action:connect")
	C.append_menu(menu, C.new_separator())
	var group unsafe.Pointer
	for _, scene := range view.Scenarios {
		item := C.new_radio(group)
		withCString(scene.Name, func(value *C.char) { C.set_menu_label(item, value) })
		setWidgetName(unsafe.Pointer(item), "scenario:"+scene.ID)
		if group == nil {
			group = unsafe.Pointer(C.radio_group(item))
		}
		if scene.Active {
			C.set_check_active(item)
		}
		C.bind_activate(item)
		C.show_widget(item)
		C.append_menu(menu, item)
	}
	C.append_menu(menu, C.new_separator())
	appendAction(menu, "退出界面", "action:quit")
	C.show_all(menu)
	C.set_indicator_menu(desktop.indicator, menu)
}

func appendAction(menu unsafe.Pointer, label, name string) {
	item := C.new_menu_item()
	withCString(label, func(value *C.char) { C.set_menu_label(item, value) })
	setWidgetName(unsafe.Pointer(item), name)
	C.bind_activate(item)
	C.show_widget(item)
	C.append_menu(menu, item)
}

func handleAction(name string) {
	switch {
	case name == "action:open":
		C.present_window(desktop.window)
	case name == "action:quit":
		C.quit_ui()
	case name == "action:import":
		importSelected()
	case name == "action:connect":
		toggleConnection()
	case strings.HasPrefix(name, "scenario:"):
		selectScenario(strings.TrimPrefix(name, "scenario:"))
	}
}

func finishAction(err error) {
	if err != nil {
		fmt.Fprintf(os.Stderr, "%v\n", err)
		desktop.notice = noticeText(err)
	} else {
		desktop.notice = ""
	}
	desktop.signature = ""
	refreshUI()
}

func noticeText(err error) string {
	var op *linuxdesktop.OpError
	if errors.As(err, &op) {
		explained := linuxdesktop.Explain(op.Code)
		if explained != "" {
			return op.Code + "\n" + explained
		}
		return op.Code
	}
	return err.Error()
}

func toggleConnection() {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	var err error
	if desktop.last.Desired {
		_, err = desktop.controller.Disconnect(ctx)
	} else {
		_, err = desktop.controller.Connect(ctx)
	}
	finishAction(err)
}

func selectScenario(id string) {
	if desktop.suppress || id == "" {
		return
	}
	for _, scene := range desktop.last.Scenarios {
		if scene.ID == id && scene.Active {
			return
		}
	}
	if desktop.last.Desired {
		confirmed := false
		withCString("改为这个场景？当前连接会在准备好后切换。", func(value *C.char) { confirmed = C.confirm_dialog(desktop.window, value) != 0 })
		if !confirmed {
			finishAction(nil)
			return
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, err := desktop.controller.SelectScenario(ctx, id)
	finishAction(err)
}

func importSelected() {
	path := C.choose_file()
	if path == nil {
		return
	}
	defer C.free_path(path)
	chosen := C.GoString(path)
	name := strings.TrimSuffix(filepath.Base(chosen), filepath.Ext(chosen))
	raw, err := linuxdesktop.ReadUserFile(chosen)
	if err != nil {
		finishAction(err)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, err = desktop.controller.Import(ctx, string(raw), name)
	finishAction(err)
}

func withCString(text string, fn func(*C.char)) {
	value := C.CString(text)
	defer C.free(unsafe.Pointer(value))
	fn(value)
}
func setText(widget unsafe.Pointer, text string) {
	if widget == nil {
		return
	}
	withCString(text, func(value *C.char) { C.set_text(widget, value) })
}
func setWindowTitle(widget unsafe.Pointer, text string) {
	withCString(text, func(value *C.char) { C.set_window_title(widget, value) })
}
func setWidgetName(widget unsafe.Pointer, text string) {
	withCString(text, func(value *C.char) { C.set_widget_name(widget, value) })
}
func setButtonLabel(widget unsafe.Pointer, text string) {
	if widget == nil {
		return
	}
	withCString(text, func(value *C.char) { C.set_button_label(widget, value) })
}
func widgetName(widget unsafe.Pointer) string {
	if widget == nil {
		return ""
	}
	return C.GoString(C.widget_name(widget))
}
func lockDesktop(dir string) (*os.File, error) {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	file, err := os.OpenFile(filepath.Join(dir, "desktop.lock"), os.O_RDWR|os.O_CREATE|syscall.O_NOFOLLOW, 0o600)
	if err != nil {
		return nil, err
	}
	if err = syscall.Flock(int(file.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		file.Close()
		return nil, fmt.Errorf("XDial 桌面界面已在运行")
	}
	return file, nil
}

//export xdialActivate
func xdialActivate(widget, data unsafe.Pointer) { _ = data; handleAction(widgetName(widget)) }

//export xdialDelete
func xdialDelete(widget, event, data unsafe.Pointer) C.int {
	_, _ = event, data
	C.hide_window(widget)
	return 1
}

//export xdialRowSelected
func xdialRowSelected(box, row, data unsafe.Pointer) {
	_, _ = box, data
	if desktop.suppress || row == nil {
		return
	}
	handleAction(widgetName(row))
}

//export xdialTick
func xdialTick(data unsafe.Pointer) C.int {
	_ = data
	refreshUI()
	return 1
}

//export xdialIdle
func xdialIdle(data unsafe.Pointer) C.int {
	_ = data
	C.quit_ui()
	return 0
}
